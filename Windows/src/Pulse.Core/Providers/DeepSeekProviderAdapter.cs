using Pulse.Core.Abstractions;
using Pulse.Core.Domain;
using Pulse.Core.Parsing;
using Pulse.Core.Storage;

namespace Pulse.Core.Providers;

/// <summary>
/// DeepSeek adapter: strictly metered local DSH usage & cost only.
/// Never emits quota windows (`ProviderId.DeepSeek.ShowsQuota == false`).
/// </summary>
public sealed class DeepSeekProviderAdapter : IProviderAdapter
{
    private readonly PulseSqliteStore _store;
    private readonly IProviderPathResolver _paths;

    public ProviderId ProviderId => ProviderId.DeepSeek;

    public DeepSeekProviderAdapter(PulseSqliteStore store, IProviderPathResolver paths)
    {
        _store = store;
        _paths = paths;
    }

    public async Task<ProviderSyncResult> SyncLocalSessionsAsync(CancellationToken ct = default)
    {
        var sessions = DeepSeekHarnessParser.DiscoverCanonicalSessions(_paths.GetDeepSeekSessionRoots());
        var parsed = 0;
        var eventsCount = 0;
        var errors = new List<string>();
        Dictionary<string, FileCursor> known;
        try { known = await _store.FetchCursorsAsync(ProviderId.DeepSeek, ct).ConfigureAwait(false); }
        catch (Exception ex) { return new ProviderSyncResult(ProviderId.DeepSeek, sessions.Count, 0, 0, [], ex.Message); }

        foreach (var (sessDir, file) in sessions)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                var sessionId = Path.GetFileName(sessDir);
                var prev = known.GetValueOrDefault(file);
                var result = await DeepSeekHarnessParser.ParseSessionFileAsync(file, sessionId, prev, _store, _paths, ct: ct).ConfigureAwait(false);
                if (result is null) continue;
                await _store.IngestAsync(result.Value.Events, [], result.Value.NewCursor, ct: ct).ConfigureAwait(false);
                parsed++;
                eventsCount += result.Value.Events.Count;
            }
            catch (Exception ex) { errors.Add($"{Path.GetFileName(file)}：{ex.Message}"); }
        }
        return new ProviderSyncResult(ProviderId.DeepSeek, sessions.Count, parsed, eventsCount, [], UsageLogSummary.Issue("DeepSeek", errors));
    }

    public async Task<ProviderFetchResult> FetchQuotaAsync(DateTimeOffset now, CancellationToken ct = default)
    {
        var sync = await SyncLocalSessionsAsync(ct).ConfigureAwait(false);
        var label = sync.FilesDiscovered > 0 ? $"DSH 本地日志（{sync.FilesDiscovered} 会话 · 按量计费）" : "按量计费 · 未检测到 DSH 日志";
        var status = sync.FilesDiscovered > 0 ? ProviderHealthStatus.Normal : ProviderHealthStatus.Disconnected;
        return new ProviderFetchResult(ProviderId.DeepSeek, status, label, [], UsageIssue: sync.ErrorMessage);
    }
}
