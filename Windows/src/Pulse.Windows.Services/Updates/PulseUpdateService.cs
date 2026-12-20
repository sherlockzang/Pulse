using System.Text.Json;
using Velopack;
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
public sealed class PulseUpdateService
{
    private readonly HttpClient _http = new() { Timeout = TimeSpan.FromSeconds(20) };
    private UpdateManager? _manager;
    private UpdateInfo? _pendingInfo;
    private SignedUpdateManifest? _verifiedManifest;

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
    {
        CurrentVersion = currentVersion;
        GitHubRepo = githubRepo;
        PublicKeyPem = publicKeyPem;
        CustomFeedUrl = customFeedUrl;
        Status = new PulseUpdateStatus(false, false, 0, currentVersion, null, null, null, false,
            UpdateManifestVerifier.ComputePublicKeyFingerprint(publicKeyPem), null);
    }

    private UpdateManager CreateManager()
    {
        var opts = new UpdateOptions { ExplicitChannel = Channel == UpdateChannel.Beta ? "win-beta" : "win" };
        if (!string.IsNullOrWhiteSpace(CustomFeedUrl))
            return new UpdateManager(new SimpleWebSource(CustomFeedUrl.TrimEnd('/')), opts);

        var repoUrl = $"https://github.com/{GitHubRepo}";
        return new UpdateManager(new GithubSource(repoUrl, null, Channel == UpdateChannel.Beta), opts);
    }

    public async Task CheckForUpdatesAsync(bool manual = false, CancellationToken ct = default)
    {
        if (Status.IsChecking || Status.IsDownloading) return;
        UpdateStatus(Status with { IsChecking = true, ErrorMessage = null });

        try
        {
            _manager = CreateManager();
            if (!_manager.IsInstalled && !manual)
            {
                UpdateStatus(Status with { IsChecking = false, LastCheckedAt = DateTimeOffset.Now });
                return;
            }

            var info = await _manager.CheckForUpdatesAsync().ConfigureAwait(false);
            if (info is null)
            {
                _pendingInfo = null;
                _verifiedManifest = null;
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
                _pendingInfo = null;
                _verifiedManifest = null;
                UpdateStatus(Status with
                {
                    IsChecking = false,
                    AvailableVersion = null,
                    SignatureVerified = false,
                    LastCheckedAt = DateTimeOffset.Now,
                    ErrorMessage = verify.Reason
                });
                return;
            }

            _pendingInfo = info;
            _verifiedManifest = verify.Manifest;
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

    public async Task DownloadUpdateAsync(CancellationToken ct = default)
    {
        if (_manager is null || _pendingInfo is null || _verifiedManifest is null) return;
        if (Status.IsDownloading) return;

        UpdateStatus(Status with { IsDownloading = true, DownloadProgressPercent = 0, ErrorMessage = null });
        try
        {
            await _manager.DownloadUpdatesAsync(_pendingInfo, pct =>
            {
                UpdateStatus(Status with { DownloadProgressPercent = Math.Clamp(pct, 0, 100) });
            }, cancelToken: ct).ConfigureAwait(false);

            // Verify downloaded package SHA-256 against the ECDSA-signed manifest
            var assetName = _pendingInfo.TargetFullRelease.FileName;
            var expectedAsset = _verifiedManifest.Assets.FirstOrDefault(a =>
                string.Equals(a.FileName, assetName, StringComparison.OrdinalIgnoreCase));
            var appPackagesDir = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "..", "packages"));
            var candidatePath = Directory.Exists(appPackagesDir) ? Path.Combine(appPackagesDir, assetName) : "";

            if (expectedAsset is not null && !string.IsNullOrEmpty(candidatePath) && File.Exists(candidatePath))
            {
                if (!UpdateManifestVerifier.VerifyFileSha256(candidatePath, expectedAsset.Sha256))
                {
                    try { File.Delete(candidatePath); } catch { }
                    _pendingInfo = null;
                    UpdateStatus(Status with { IsDownloading = false, DownloadProgressPercent = 0, SignatureVerified = false, ErrorMessage = "下载包 SHA-256 与签名清单不符，已删除并拒绝安装。" });
                    return;
                }
            }

            UpdateStatus(Status with { IsDownloading = false, DownloadProgressPercent = 100 });
        }
        catch (Exception ex)
        {
            UpdateStatus(Status with { IsDownloading = false, ErrorMessage = $"下载更新失败：{ex.Message}" });
        }
    }

    public void InstallAndRestart()
    {
        if (_manager is null || _pendingInfo is null) return;
        _manager.ApplyUpdatesAndRestart(_pendingInfo);
    }

    public void SkipCurrentAvailable()
    {
        if (!string.IsNullOrEmpty(Status.AvailableVersion))
        {
            SkippedVersion = Status.AvailableVersion;
            _pendingInfo = null;
            UpdateStatus(Status with { AvailableVersion = null });
        }
    }

    public void ResetSkippedVersion() => SkippedVersion = null;

    private async Task<UpdateManifestVerifier.VerificationResult> FetchAndVerifyManifestAsync(string version, CancellationToken ct)
    {
        var baseUrl = !string.IsNullOrWhiteSpace(CustomFeedUrl)
            ? CustomFeedUrl.TrimEnd('/')
            : $"https://github.com/{GitHubRepo}/releases/download/win-v{version}";
        try
        {
            var manifestBytes = await _http.GetByteArrayAsync($"{baseUrl}/pulse-win-manifest.json", ct).ConfigureAwait(false);
            var sigText = await _http.GetStringAsync($"{baseUrl}/pulse-win-manifest.json.sig", ct).ConfigureAwait(false);
            return UpdateManifestVerifier.VerifyManifestSignature(manifestBytes, sigText, PublicKeyPem);
        }
        catch (Exception ex)
        {
            return new UpdateManifestVerifier.VerificationResult(false, $"无法获取签名更新清单：{ex.Message}");
        }
    }

    private void UpdateStatus(PulseUpdateStatus s)
    {
        Status = s;
        StatusChanged?.Invoke(s);
    }
}
