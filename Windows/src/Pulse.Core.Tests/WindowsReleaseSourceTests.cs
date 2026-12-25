using System.Net;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Pulse.Windows.Services.Updates;
using Velopack;
using Velopack.Locators;
using Velopack.Logging;
using Velopack.Sources;
using Xunit;

namespace Pulse.Core.Tests;

/// <summary>macOS and Windows releases share one repository, and macOS releases come more often.</summary>
public sealed class WindowsReleaseSourceTests
{
    private const string Repo = "https://github.com/owner/Pulse";
    private const string Beta = "win-x64-beta";

    /// <summary>Answers like GitHub: releases newest first, in pages, and the files of each Windows release.</summary>
    private sealed class FakeGitHub(params (string Tag, string[] Files)[] releases) : HttpMessageHandler, IFileDownloader
    {
        public List<string> Requests { get; } = [];
        public ECDsa Key { get; } = ECDsa.Create(ECCurve.NamedCurves.nistP256);

        public Task<string> DownloadString(string url, IDictionary<string, string>? headers = null, double timeout = 30)
        {
            Requests.Add(url);
            var query = new Uri(url).Query.TrimStart('?').Split('&').Select(p => p.Split('=')).ToDictionary(p => p[0], p => int.Parse(p[1]));
            var page = releases.Select((r, i) => new
            {
                name = r.Tag,
                prerelease = r.Tag.Contains("beta"),
                published_at = new DateTime(2026, 12, 25, 0, 0, 0, DateTimeKind.Utc).AddHours(-i),
                assets = r.Files.Select(f => new { name = f, browser_download_url = $"{Repo}/releases/download/{r.Tag}/{f}" })
            }).Skip((query["page"] - 1) * query["per_page"]).Take(query["per_page"]);
            return Task.FromResult(JsonSerializer.Serialize(page));
        }

        public Task<byte[]> DownloadBytes(string url, IDictionary<string, string>? headers = null, double timeout = 30)
        {
            Requests.Add(url);
            var version = VersionOf(url);
            return Task.FromResult(JsonSerializer.SerializeToUtf8Bytes(new
            {
                Assets = new[] { "Full", "Delta" }.Select(type =>
                {
                    var name = $"Pulse-{version}-{type.ToLowerInvariant()}.nupkg";
                    var content = Encoding.UTF8.GetBytes(name);
                    return new
                    {
                        PackageId = "Pulse", Version = version, Type = type, FileName = name, Size = content.Length,
                        SHA1 = Convert.ToHexString(SHA1.HashData(content)), SHA256 = Convert.ToHexString(SHA256.HashData(content))
                    };
                })
            }));
        }

        public Task DownloadFile(string url, string targetFile, Action<int> progress, IDictionary<string, string>? headers = null, double timeout = 30, CancellationToken cancelToken = default)
        {
            Requests.Add(url);
            return File.WriteAllBytesAsync(targetFile, Encoding.UTF8.GetBytes(url.Split('/')[^1]), cancelToken);
        }

        /// <summary>The signed manifest, which lists only the files of its own version.</summary>
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var url = request.RequestUri!.ToString();
            var version = VersionOf(url);
            var files = new[] { $"Pulse-{version}-full.nupkg", $"Pulse-{version}-delta.nupkg" };
            var manifest = JsonSerializer.SerializeToUtf8Bytes(new SignedUpdateManifest(1, version, 1, "beta", DateTimeOffset.UnixEpoch, "",
                files.Select(f => new SignedUpdateAsset(f, Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(f))), f.Length)).ToList()));
            HttpContent content = url.EndsWith(".sig")
                ? new StringContent(UpdateManifestVerifier.SignManifestBytes(manifest, Key.ExportECPrivateKeyPem()))
                : new ByteArrayContent(manifest);
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = content });
        }

        private static string VersionOf(string url) => url.Split('/')[^2]["win-v".Length..];
    }

    private static IEnumerable<(string, string[])> Mac(int count) =>
        Enumerable.Range(0, count).Select(i => ($"v4.0.{count - i}", new[] { "Pulse.dmg", "Pulse.zip" }));

    private static (string, string[]) Windows(string version, string channel = Beta) =>
        ($"win-v{version}", ["Setup.exe", $"releases.{channel}.json", $"Pulse-{version}-full.nupkg", $"Pulse-{version}-delta.nupkg"]);

    private static async Task<string[]> VersionsAsync(IUpdateSource source, string channel = Beta) =>
        (await source.GetReleaseFeed(NullVelopackLogger.Instance, "Pulse", channel)).Assets.Where(a => a.Type == VelopackAssetType.Full).Select(a => a.Version.ToString()).ToArray();

    [Theory]
    [InlineData(0, 1)]
    [InlineData(12, 1)]
    [InlineData(130, 2)] // on the second page
    public async Task FindsTheWindowsUpdateBehindAnyNumberOfMacReleases(int newerMacReleases, int pages)
    {
        var gitHub = new FakeGitHub([.. Mac(newerMacReleases), Windows("4.0.0-beta.1"), .. Mac(3), Windows("3.2.7-beta.1")]);
        Assert.Equal(new[] { "4.0.0-beta.1", "3.2.7-beta.1" }, await VersionsAsync(new WindowsReleaseSource(Repo, true, Beta, gitHub)));
        Assert.Equal(pages, gitHub.Requests.Count(r => r.StartsWith("https://api.github.com/repos/owner/Pulse/releases?")));
    }

    [Fact]
    public async Task TheSourceOfVelopackMissesTheUpdateBehindTenMacReleases()
    {
        // The reason for WindowsReleaseSource. Once this fails, Velopack looks further and the class can go.
        var gitHub = new FakeGitHub([.. Mac(10), Windows("4.0.0-beta.1")]);
        Assert.Empty(await VersionsAsync(new GithubSource(Repo, null, true, gitHub)));
    }

    [Fact]
    public async Task ReadsOnlyReleasesOfItsOwnChannel()
    {
        var gitHub = new FakeGitHub([.. Mac(2), Windows("4.1.0-beta.1"), Windows("4.0.0", "win-x64"), Windows("4.0.0-arm.beta", "win-arm64-beta")]);
        Assert.Equal(new[] { "4.1.0-beta.1" }, await VersionsAsync(new WindowsReleaseSource(Repo, true, Beta, gitHub)));
        Assert.Equal(new[] { "4.0.0" }, await VersionsAsync(new WindowsReleaseSource(Repo, false, "win-x64", gitHub), "win-x64"));
        // A stable copy is never offered a pre-release, even one that carries its list.
        var beta = new FakeGitHub(Windows("4.1.0-beta.1", "win-x64"));
        Assert.Empty(await VersionsAsync(new WindowsReleaseSource(Repo, false, "win-x64", beta), "win-x64"));
    }

    [Fact]
    public async Task StopsWhenThereIsNoWindowsRelease()
    {
        var gitHub = new FakeGitHub([.. Mac(100)]);
        Assert.Empty(await VersionsAsync(new WindowsReleaseSource(Repo, true, Beta, gitHub)));
        Assert.Equal(2, gitHub.Requests.Count);
    }

    [Fact]
    public async Task DownloadsTheFullSignedPackageAfterSkippingAVersion()
    {
        var packages = Directory.CreateTempSubdirectory("pulse-update-").FullName;
        try
        {
            var channel = RuntimeInformation.ProcessArchitecture == Architecture.Arm64 ? "win-arm64-beta" : Beta;
            using var source = new FakeGitHub([.. Mac(12), Windows("4.1.0-beta.1", channel), .. Mac(2), Windows("4.0.0-beta.1", channel)]);
            // Setup.exe leaves the package of the installed version, from which Velopack would start with the deltas.
            var installed = new VelopackAsset
            {
                PackageId = "Pulse", Version = SemanticVersion.Parse("3.2.7-beta.1"), Type = VelopackAssetType.Full, FileName = "Pulse-3.2.7-beta.1-full.nupkg"
            };
            var locator = new TestVelopackLocator("Pulse", "3.2.7-beta.1", packages, null, null, null, channel, null, installed);
            using var updater = new PulseUpdateService("3.2.7-beta.1", "owner/Pulse", source.Key.ExportSubjectPublicKeyInfoPem(), "", locator, source, source)
            {
                Channel = UpdateChannel.Beta,
                AutoDownload = true
            };

            await updater.CheckForUpdatesAsync(manual: true);

            Assert.Null(updater.Status.ErrorMessage);
            Assert.Equal("4.1.0-beta.1", updater.Status.AvailableVersion);
            Assert.True(updater.Status.SignatureVerified);
            Assert.Equal(100, updater.Status.DownloadProgressPercent);
            Assert.True(File.Exists(Path.Combine(packages, "Pulse-4.1.0-beta.1-full.nupkg")));
            Assert.DoesNotContain(source.Requests, r => r.EndsWith("-delta.nupkg"));
        }
        finally { Directory.Delete(packages, recursive: true); }
    }
}
