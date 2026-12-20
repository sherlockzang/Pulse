using System.Text.Json;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;
using Pulse.Core.Quota;

namespace Pulse.Core.Providers;

public sealed class ServiceStatusClient
{
    private readonly IPulseHttpClient _http;
    private IReadOnlyList<ProviderServiceStatus> _cached = [];
    private DateTimeOffset? _lastFetchedAt;

    public ServiceStatusClient(IPulseHttpClient http) => _http = http;

    public async Task<IReadOnlyList<ProviderServiceStatus>> FetchStatusesAsync(bool force = false, CancellationToken ct = default)
    {
        if (!force && _lastFetchedAt.HasValue && (DateTimeOffset.UtcNow - _lastFetchedAt.Value).TotalSeconds < 300 && _cached.Count > 0)
            return _cached;

        var now = DateTimeOffset.UtcNow;
        var tasks = new[]
        {
            FetchStatuspageAsync("openai", "OpenAI", "https://status.openai.com/api/v2/summary.json", "https://status.openai.com", now, ct),
            FetchStatuspageAsync("anthropic", "Claude", "https://status.claude.com/api/v2/summary.json", "https://status.claude.com", now, ct),
            FetchGoogleCloudAsync(now, ct),
            FetchDeepSeekStatusAsync(now, ct)
        };
        var results = await Task.WhenAll(tasks).ConfigureAwait(false);
        _cached = results;
        _lastFetchedAt = now;
        return _cached;
    }

    private async Task<ProviderServiceStatus> FetchStatuspageAsync(string id, string name, string api, string page, DateTimeOffset now, CancellationToken ct)
    {
        try
        {
            var resp = await _http.SendAsync(new PulseHttpRequest("GET", new Uri(api), null, null, 8), ct).ConfigureAwait(false);
            if (resp.StatusCode is >= 200 and < 300)
            {
                using var doc = JsonDocument.Parse(resp.Body);
                if (doc.RootElement.TryGetProperty("status", out var st))
                {
                    var ind = CodexQuotaMapper.GetString(st, "indicator") ?? "none";
                    var desc = CodexQuotaMapper.GetString(st, "description") ?? "正常";
                    var mapped = ind switch
                    {
                        "none" => "operational",
                        "minor" => "degraded",
                        "major" or "critical" => "outage",
                        "maintenance" => "maintenance",
                        _ => "unknown"
                    };
                    return new ProviderServiceStatus(id, name, mapped, desc, page, now);
                }
            }
        }
        catch { }
        return new ProviderServiceStatus(id, name, "unknown", "无法检测状态", page, now);
    }

    private async Task<ProviderServiceStatus> FetchGoogleCloudAsync(DateTimeOffset now, CancellationToken ct)
    {
        const string page = "https://status.cloud.google.com";
        try
        {
            var resp = await _http.SendAsync(new PulseHttpRequest("GET", new Uri("https://status.cloud.google.com/incidents.json"), null, null, 8), ct).ConfigureAwait(false);
            if (resp.StatusCode is >= 200 and < 300)
            {
                using var doc = JsonDocument.Parse(resp.Body);
                if (doc.RootElement.ValueKind == JsonValueKind.Array)
                {
                    var active = 0;
                    foreach (var inc in doc.RootElement.EnumerateArray())
                    {
                        if (inc.TryGetProperty("end", out var end) && end.ValueKind != JsonValueKind.Null) continue;
                        var text = inc.GetRawText();
                        if (text.Contains("gemini", StringComparison.OrdinalIgnoreCase)
                            || text.Contains("vertex", StringComparison.OrdinalIgnoreCase)
                            || text.Contains("ai studio", StringComparison.OrdinalIgnoreCase))
                        {
                            active++;
                        }
                    }
                    return active == 0
                        ? new ProviderServiceStatus("google", "Google AI", "operational", "运行正常", page, now)
                        : new ProviderServiceStatus("google", "Google AI", "degraded", $"{active} 个进行中事件", page, now);
                }
            }
        }
        catch { }
        return new ProviderServiceStatus("google", "Google AI", "unknown", "无法检测状态", page, now);
    }

    private async Task<ProviderServiceStatus> FetchDeepSeekStatusAsync(DateTimeOffset now, CancellationToken ct)
    {
        const string page = "https://status.deepseek.com";
        try
        {
            var resp = await _http.SendAsync(new PulseHttpRequest("GET", new Uri(page), null, null, 8), ct).ConfigureAwait(false);
            if (resp.StatusCode is >= 200 and < 300)
            {
                var text = System.Text.Encoding.UTF8.GetString(resp.Body);
                if (text.Contains("Major Outage", StringComparison.OrdinalIgnoreCase))
                    return new ProviderServiceStatus("deepseek", "DeepSeek", "outage", "服务中断", page, now);
                if (text.Contains("Degraded", StringComparison.OrdinalIgnoreCase) || text.Contains("Partial Outage", StringComparison.OrdinalIgnoreCase))
                    return new ProviderServiceStatus("deepseek", "DeepSeek", "degraded", "部分服务降级", page, now);
                return new ProviderServiceStatus("deepseek", "DeepSeek", "operational", "运行正常", page, now);
            }
        }
        catch { }
        return new ProviderServiceStatus("deepseek", "DeepSeek", "unknown", "无法检测状态", page, now);
    }
}
