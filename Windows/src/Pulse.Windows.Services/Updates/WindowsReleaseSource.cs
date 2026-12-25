using System.Text.Json;
using Velopack.Sources;

namespace Pulse.Windows.Services.Updates;

/// <summary>
/// Finds updates among the Windows releases of a repository that also holds the macOS ones. Velopack's own source
/// reads only the 10 newest releases of the repository, so ten macOS releases in a row would hide every Windows update.
/// </summary>
public sealed class WindowsReleaseSource(string repoUrl, bool prerelease, string channel, IFileDownloader? downloader = null)
    : GithubSource(repoUrl, null, prerelease, downloader)
{
    private const int PerPage = 100; // The most GitHub returns at once
    private const int MaxPages = 10;
    private const int MaxReleases = 3; // The update list of each one is downloaded, and only the newest version counts

    protected override async Task<GithubRelease[]> GetReleases(bool includePrereleases)
    {
        var updateList = $"releases.{channel}.json";
        for (var page = 1; page <= MaxPages; page++)
        {
            var url = new Uri(GetApiBaseUrl(RepoUri), $"repos{RepoUri.AbsolutePath}/releases?per_page={PerPage}&page={page}");
            var json = await Downloader.DownloadString(url.ToString(), GetRequestHeaders("application/vnd.github.v3+json")).ConfigureAwait(false);
            var releases = JsonSerializer.Deserialize<GithubRelease[]>(json) ?? [];
            var found = releases
                .Where(r => (includePrereleases || !r.Prerelease) && r.Assets.Any(a => string.Equals(a.Name, updateList, StringComparison.OrdinalIgnoreCase)))
                .OrderByDescending(r => r.PublishedAt)
                .Take(MaxReleases)
                .ToArray();
            if (found.Length > 0 || releases.Length < PerPage) return found;
        }
        return [];
    }
}
