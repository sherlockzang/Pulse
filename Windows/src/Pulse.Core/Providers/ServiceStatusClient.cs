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
                var (status, detail) = DeepSeekHealth(text);
                return new ProviderServiceStatus("deepseek", "DeepSeek", status, detail, page, now);
            }
        }
        catch { }
        return new ProviderServiceStatus("deepseek", "DeepSeek", "unknown", "无法检测状态", page, now);
    }

    /// <summary>
    /// Parses DeepSeek status page's embedded Next.js flight payload (`active_changes` array).
    /// Substring checks elsewhere produce false positives because page labels and past incidents always contain "degraded".
    /// </summary>
    public static (string Status, string Detail) DeepSeekHealth(string page)
    {
        const string open = "self.__next_f.push([1,\"";
        const string close = "\"])</script>";
        var combined = new System.Text.StringBuilder();
        var pos = 0;
        while (pos < page.Length)
        {
            var start = page.IndexOf(open, pos, StringComparison.Ordinal);
            if (start < 0) break;
            start += open.Length;
            var end = page.IndexOf(close, start, StringComparison.Ordinal);
            if (end < 0) break;
            var slice = page[start..end];
            try
            {
                var decoded = JsonSerializer.Deserialize<string>("\"" + slice + "\"");
                if (decoded is not null) combined.Append(decoded);
            }
            catch { }
            pos = end + close.Length;
        }

        var data = combined.ToString();
        const string marker = "\"active_changes\":[";
        var keyIdx = data.IndexOf(marker, StringComparison.Ordinal);
        if (keyIdx < 0) return ("unknown", "无法检测状态");
        var arrayStart = keyIdx + marker.Length - 1;
        var jsonSlice = ExtractBalancedArray(data, arrayStart);
        if (jsonSlice is null) return ("unknown", "无法检测状态");

        try
        {
            using var doc = JsonDocument.Parse(jsonSlice);
            if (doc.RootElement.ValueKind != JsonValueKind.Array) return ("unknown", "无法检测状态");

            string? maintTitle = null;
            foreach (var item in doc.RootElement.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object) continue;
                var st = CodexQuotaMapper.GetString(item, "status") ?? "";
                if (st is "resolved" or "completed" or "cancelled" or "scheduled") continue;
                var type = CodexQuotaMapper.GetString(item, "type") ?? "";
                var title = CodexQuotaMapper.GetString(item, "title") ?? "";
                if (type != "maintenance")
                {
                    var isOutage = false;
                    if (item.TryGetProperty("affected_components", out var comps) && comps.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var comp in comps.EnumerateArray())
                        {
                            if (string.Equals(CodexQuotaMapper.GetString(comp, "status"), "full_outage", StringComparison.OrdinalIgnoreCase))
                            {
                                isOutage = true;
                                break;
                            }
                        }
                    }
                    return (isOutage ? "outage" : "degraded", string.IsNullOrWhiteSpace(title) ? (isOutage ? "服务中断" : "部分服务降级") : title);
                }
                maintTitle ??= title;
            }
            return maintTitle is not null
                ? ("maintenance", string.IsNullOrWhiteSpace(maintTitle) ? "维护中" : maintTitle)
                : ("operational", "运行正常");
        }
        catch { return ("unknown", "无法检测状态"); }
    }

    private static string? ExtractBalancedArray(string text, int startIndex)
    {
        var depth = 0;
        var inString = false;
        var escaped = false;
        for (var i = startIndex; i < text.Length; i++)
        {
            var c = text[i];
            if (inString)
            {
                if (escaped) escaped = false;
                else if (c == '\\') escaped = true;
                else if (c == '"') inString = false;
                continue;
            }
            switch (c)
            {
                case '"': inString = true; break;
                case '[':
                case '{': depth++; break;
                case ']':
                case '}':
                    depth--;
                    if (depth == 0) return text[startIndex..(i + 1)];
                    break;
            }
        }
        return null;
    }
}
