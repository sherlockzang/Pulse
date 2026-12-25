using System.Runtime.InteropServices;
using System.Text.Json;
using Velopack;
using Velopack.Locators;
using Velopack.Sources;

namespace Pulse.Windows.Services.Updates;

public enum UpdateChannel
{
    Stable,
    Beta
}

public sealed record PulseUpdateStatus(
    bool IsChecking,
    bool IsDownloading,
    int DownloadProgressPercent,
    string CurrentVersion,
    string? AvailableVersion,
    string? ReleaseNotes,
    DateTimeOffset? LastCheckedAt,
    bool SignatureVerified,
    string PublicKeyFingerprint,
    string? ErrorMessage);

/// <summary>
/// Independent Windows auto-update system powered by Velopack 1.2 + mandatory ECDSA P-256
/// signed manifest verification (pulse-win-manifest.json + .sig). Completely isolated from
/// macOS Sparkle / appcast.xml. User data lives in %LOCALAPPDATA%\Pulse and is untouched across updates.
/// </summary>
public sealed class PulseUpdateService : IDisposable
{
    private readonly HttpClient _http;
    private readonly IVelopackLocator? _locator;
    private readonly IFileDownloader? _downloader;
    private UpdateManager? _manager;
    private UpdateInfo? _pendingInfo;
    private SignedUpdateManifest? _verifiedManifest;
    private bool _downloadedVerified;

    public string CurrentVersion { get; }
    public string GitHubRepo { get; }
    public string PublicKeyPem { get; }
    public string CustomFeedUrl { get; set; }
    public UpdateChannel Channel { get; set; } = UpdateChannel.Stable;
    public bool CheckOnLaunch { get; set; } = true;
    public bool AutoCheckEnabled { get; set; } = true;
    public int CheckIntervalHours { get; set; } = 24;
    public bool AutoDownload { get; set; }
    public string? SkippedVersion { get; set; }

    public PulseUpdateStatus Status { get; private set; }
    public event Action<PulseUpdateStatus>? StatusChanged;

    public PulseUpdateService(string currentVersion, string githubRepo, string publicKeyPem, string customFeedUrl = "")
        : this(currentVersion, githubRepo, publicKeyPem, customFeedUrl, null, null, new HttpClientHandler()) { }

    /// <summary>Lets a test stand in for the installation and for GitHub.</summary>
    internal PulseUpdateService(string currentVersion, string githubRepo, string publicKeyPem, string customFeedUrl,
        IVelopackLocator? locator, IFileDownloader? downloader, HttpMessageHandler http)
    {
        _http = new HttpClient(http) { Timeout = TimeSpan.FromSeconds(20) };
        _locator = locator;
        _downloader = downloader;
        CurrentVersion = currentVersion;
        GitHubRepo = githubRepo;
        PublicKeyPem = publicKeyPem;
        CustomFeedUrl = customFeedUrl;
        Status = new PulseUpdateStatus(false, false, 0, currentVersion, null, null, null, false,
            UpdateManifestVerifier.ComputePublicKeyFingerprint(publicKeyPem), null);
    }

    public string GetEffectiveVelopackChannel()
    {
        var arch = RuntimeInformation.ProcessArchitecture == Architecture.Arm64 ? "win-arm64" : "win-x64";
        return Channel == UpdateChannel.Beta ? $"{arch}-beta" : arch;
    }

    private UpdateManager CreateManager()
    {
        var opts = new UpdateOptions
        {
            ExplicitChannel = GetEffectiveVelopackChannel(),
            AllowVersionDowngrade = true
        };
        if (!string.IsNullOrWhiteSpace(CustomFeedUrl))
            return new UpdateManager(new SimpleWebSource(CustomFeedUrl.TrimEnd('/')), opts, _locator);

        var repoUrl = $"https://github.com/{GitHubRepo}";
        return new UpdateManager(new WindowsReleaseSource(repoUrl, Channel == UpdateChannel.Beta, GetEffectiveVelopackChannel(), _downloader), opts, _locator);
    }

    public async Task CheckForUpdatesAsync(bool manual = false, CancellationToken ct = default)
    {
        if (Status.IsChecking || Status.IsDownloading) return;
        UpdateStatus(Status with { IsChecking = true, ErrorMessage = null });

        try
        {
            _manager = CreateManager();
            if (!_manager.IsInstalled)
            {
                UpdateStatus(Status with
                {
                    IsChecking = false,
                    LastCheckedAt = DateTimeOffset.Now,
                    ErrorMessage = manual ? "当前为便携版（未通过 Setup.exe 安装），不支持原地自动更新。请前往 GitHub Releases 下载新版。" : null
                });
                return;
            }

            var info = await _manager.CheckForUpdatesAsync().ConfigureAwait(false);
            if (info is null)
            {
                _pendingInfo = null;
                _verifiedManifest = null;
                _downloadedVerified = false;
                UpdateStatus(Status with { IsChecking = false, AvailableVersion = null, ReleaseNotes = null, SignatureVerified = false, LastCheckedAt = DateTimeOffset.Now });
                return;
            }

            var targetVer = info.TargetFullRelease.Version.ToString();
            if (!manual && string.Equals(SkippedVersion, targetVer, StringComparison.OrdinalIgnoreCase))
            {
                UpdateStatus(Status with { IsChecking = false, LastCheckedAt = DateTimeOffset.Now });
                return;
            }

            // Mandatory signed manifest check BEFORE offering/downloading update
            var verify = await FetchAndVerifyManifestAsync(targetVer, ct).ConfigureAwait(false);
            if (!verify.IsValid || verify.Manifest is null)
            {
                RejectUpdate(verify.Reason);
                return;
            }

            // Bind signed manifest version & channel to what Velopack offered (prevents cross-release replay)
            var expectedChannel = Channel == UpdateChannel.Beta ? "beta" : "stable";
            if (!string.Equals(verify.Manifest.Version, targetVer, StringComparison.OrdinalIgnoreCase))
            {
                RejectUpdate($"签名清单版本（{verify.Manifest.Version}）与目标版本（{targetVer}）不一致，已拒绝。");
                return;
            }
            if (!string.Equals(verify.Manifest.Channel, expectedChannel, StringComparison.OrdinalIgnoreCase))
            {
                RejectUpdate($"签名清单通道（{verify.Manifest.Channel}）与当前通道（{expectedChannel}）不一致，已拒绝。");
                return;
            }

            // Pre-download verification: the package MUST appear in the signed manifest
            var fullAsset = verify.Manifest.Assets.FirstOrDefault(a =>
                string.Equals(a.FileName, info.TargetFullRelease.FileName, StringComparison.OrdinalIgnoreCase));
            if (fullAsset is null)
            {
                RejectUpdate($"目标安装包 {info.TargetFullRelease.FileName} 未在签名清单中登记，已拒绝。");
                return;
            }
            if (!string.IsNullOrWhiteSpace(info.TargetFullRelease.SHA256)
                && !string.Equals(info.TargetFullRelease.SHA256, fullAsset.Sha256, StringComparison.OrdinalIgnoreCase))
            {
                RejectUpdate("目标安装包 SHA-256 与签名清单不一致，已拒绝。");
                return;
            }

            // Always the full package. Velopack zips the package it builds from deltas anew, so it never has the signed
            // SHA-256, and the manifest of this version does not list the deltas of versions the user skipped.
            _pendingInfo = new UpdateInfo(info.TargetFullRelease, info.IsDowngrade);
            _verifiedManifest = verify.Manifest;
            _downloadedVerified = false;
            UpdateStatus(Status with
            {
                IsChecking = false,
                AvailableVersion = targetVer,
                ReleaseNotes = verify.Manifest.ReleaseNotes,
                SignatureVerified = true,
                LastCheckedAt = DateTimeOffset.Now,
                ErrorMessage = null
            });

            if (AutoDownload)
                await DownloadUpdateAsync(ct).ConfigureAwait(false);
        }
        catch (Exception ex)
        {
            UpdateStatus(Status with
            {
                IsChecking = false,
                LastCheckedAt = DateTimeOffset.Now,
                ErrorMessage = manual ? $"检查更新失败：{ex.Message}" : null
            });
        }
    }

    private void RejectUpdate(string reason)
    {
        _pendingInfo = null;
        _verifiedManifest = null;
        _downloadedVerified = false;
        UpdateStatus(Status with
        {
            IsChecking = false,
            AvailableVersion = null,
            SignatureVerified = false,
            LastCheckedAt = DateTimeOffset.Now,
            ErrorMessage = reason
        });
    }

    public async Task DownloadUpdateAsync(CancellationToken ct = default)
    {
        if (_manager is null || _pendingInfo is null || _verifiedManifest is null) return;
        if (Status.IsDownloading) return;

        _downloadedVerified = false;
        UpdateStatus(Status with { IsDownloading = true, DownloadProgressPercent = 0, ErrorMessage = null });
        try
        {
            await _manager.DownloadUpdatesAsync(_pendingInfo, pct =>
            {
                UpdateStatus(Status with { DownloadProgressPercent = Math.Clamp(pct, 0, 100) });
            }, cancelToken: ct).ConfigureAwait(false);

            // Fail-closed SHA-256 verification against the ECDSA-signed manifest
            var assetName = _pendingInfo.TargetFullRelease.FileName;
            var expectedAsset = _verifiedManifest.Assets.FirstOrDefault(a =>
                string.Equals(a.FileName, assetName, StringComparison.OrdinalIgnoreCase));
            var packagesDir = ResolvePackagesDir();
            var candidatePath = !string.IsNullOrEmpty(packagesDir) ? Path.Combine(packagesDir, assetName) : "";

            if (expectedAsset is null || string.IsNullOrEmpty(candidatePath) || !File.Exists(candidatePath))
            {
                _pendingInfo = null;
                _verifiedManifest = null;
                _downloadedVerified = false;
                UpdateStatus(Status with
                {
                    IsDownloading = false,
                    DownloadProgressPercent = 0,
                    SignatureVerified = false,
                    ErrorMessage = "无法定位已下载的安装包进行 SHA-256 校验，已拒绝安装。"
                });
                return;
            }

            if (!UpdateManifestVerifier.VerifyFileSha256(candidatePath, expectedAsset.Sha256))
            {
                try { File.Delete(candidatePath); } catch { }
                _pendingInfo = null;
                _verifiedManifest = null;
                _downloadedVerified = false;
                UpdateStatus(Status with
                {
                    IsDownloading = false,
                    DownloadProgressPercent = 0,
                    SignatureVerified = false,
                    ErrorMessage = "下载包 SHA-256 与签名清单不符，已删除并拒绝安装。"
                });
                return;
            }

            _downloadedVerified = true;
            UpdateStatus(Status with { IsDownloading = false, DownloadProgressPercent = 100 });
        }
        catch (Exception ex)
        {
            _downloadedVerified = false;
            UpdateStatus(Status with { IsDownloading = false, ErrorMessage = $"下载更新失败：{ex.Message}" });
        }
    }

    private string ResolvePackagesDir()
    {
        try
        {
            var located = (_locator ?? VelopackLocator.Current).PackagesDir;
            if (!string.IsNullOrWhiteSpace(located) && Directory.Exists(located))
                return located;
        }
        catch { }
        return Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "..", "packages"));
    }

    public void InstallAndRestart()
    {
        if (_manager is null || _pendingInfo is null || !_downloadedVerified) return;
        _manager.ApplyUpdatesAndRestart(_pendingInfo);
    }

    public void SkipCurrentAvailable()
    {
        if (!string.IsNullOrEmpty(Status.AvailableVersion))
        {
            SkippedVersion = Status.AvailableVersion;
            _pendingInfo = null;
            _verifiedManifest = null;
            _downloadedVerified = false;
            UpdateStatus(Status with { AvailableVersion = null });
        }
    }

    public void ResetSkippedVersion() => SkippedVersion = null;

    private async Task<UpdateManifestVerifier.VerificationResult> FetchAndVerifyManifestAsync(string version, CancellationToken ct)
    {
        var vpkChannel = GetEffectiveVelopackChannel();
        var manifestName = $"pulse-{vpkChannel}-manifest.json";
        var baseUrl = !string.IsNullOrWhiteSpace(CustomFeedUrl)
            ? CustomFeedUrl.TrimEnd('/')
            : $"https://github.com/{GitHubRepo}/releases/download/win-v{version}";
        try
        {
            var manifestBytes = await _http.GetByteArrayAsync($"{baseUrl}/{manifestName}", ct).ConfigureAwait(false);
            var sigText = await _http.GetStringAsync($"{baseUrl}/{manifestName}.sig", ct).ConfigureAwait(false);
            return UpdateManifestVerifier.VerifyManifestSignature(manifestBytes, sigText, PublicKeyPem);
        }
        catch (Exception ex)
        {
            return new UpdateManifestVerifier.VerificationResult(false, $"无法获取签名更新清单（{manifestName}）：{ex.Message}");
        }
    }

    private void UpdateStatus(PulseUpdateStatus s)
    {
        Status = s;
        StatusChanged?.Invoke(s);
    }

    public void Dispose() => _http.Dispose();
}
