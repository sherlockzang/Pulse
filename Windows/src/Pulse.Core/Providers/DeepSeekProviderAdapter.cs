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

        foreach (var (sessDir, file) in sessions)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                var sessionId = Path.GetFileName(sessDir);
                var prev = await _store.FetchCursorAsync(file, ct).ConfigureAwait(false);
                var result = await DeepSeekHarnessParser.ParseSessionFileAsync(file, sessionId, prev, _store, _paths, ct: ct).ConfigureAwait(false);
                if (result is null) continue;
                parsed++;
                if (result.Value.Events.Count > 0)
                {
                    await _store.UpsertUsageEventsAsync(result.Value.Events, ct).ConfigureAwait(false);
                    eventsCount += result.Value.Events.Count;
                }
                await _store.UpsertCursorAsync(result.Value.NewCursor, ct).ConfigureAwait(false);
            }
            catch { }
        }
        return new ProviderSyncResult(ProviderId.DeepSeek, sessions.Count, parsed, eventsCount, []);
    }

    public async Task<ProviderFetchResult> FetchQuotaAsync(DateTimeOffset now, CancellationToken ct = default)
    {
        var sync = await SyncLocalSessionsAsync(ct).ConfigureAwait(false);
        var label = sync.FilesDiscovered > 0 ? $"DSH 本地日志（{sync.FilesDiscovered} 会话 · 按量计费）" : "按量计费 · 未检测到 DSH 日志";
        var status = sync.FilesDiscovered > 0 ? ProviderHealthStatus.Normal : ProviderHealthStatus.Disconnected;
        return new ProviderFetchResult(ProviderId.DeepSeek, status, label, []);
    }
}
