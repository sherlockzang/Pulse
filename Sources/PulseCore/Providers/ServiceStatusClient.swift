import Foundation

public actor ServiceStatusClient {
    private let http: any HTTPClientProtocol
    private var cached: [ProviderServiceStatus] = []
    private var lastFetchedAt: Date?
    private let cacheTTL: TimeInterval = 300

    public init(http: any HTTPClientProtocol) {
        self.http = http
    }

    public func fetchStatuses(force: Bool = false, now: Date = Date()) async -> [ProviderServiceStatus] {
        if !force, let last = lastFetchedAt, now.timeIntervalSince(last) < cacheTTL, !cached.isEmpty {
            return cached
        }

        async let openai = fetchStatuspage(
            key: "openai",
            displayName: "OpenAI / Codex",
            summaryURL: "https://status.openai.com/api/v2/summary.json",
            pageURL: "https://status.openai.com",
            now: now
        )
        async let claude = fetchStatuspage(
            key: "claude",
            displayName: "Anthropic / Claude",
            summaryURL: "https://status.claude.com/api/v2/summary.json",
            pageURL: "https://status.claude.com",
            now: now
        )
        async let deepseek = fetchDeepSeekStatus(now: now)
        async let gemini = fetchGoogleCloudGeminiStatus(now: now)

        let results = await [openai, claude, deepseek, gemini]
        cached = results
        lastFetchedAt = now
        return results
    }

    private func fetchStatuspage(
        key: String,
        displayName: String,
        summaryURL: String,
        pageURL: String,
        now: Date
    ) async -> ProviderServiceStatus {
        guard let url = URL(string: summaryURL),
              let resp = try? await http.send(PulseHTTPRequest(method: "GET", url: url, headers: ["Accept": "application/json"], timeoutSeconds: 8)),
              (200..<300).contains(resp.statusCode),
              let root = (try? JSONSerialization.jsonObject(with: resp.body)) as? [String: Any] else {
            return ProviderServiceStatus(serviceKey: key, displayName: displayName, status: .unknown, statusPageURL: pageURL, checkedAt: now)
        }
        let statusObj = root["status"] as? [String: Any]
        let indicator = (statusObj?["indicator"] as? String)?.lowercased() ?? "none"
        let incidents = root["incidents"] as? [[String: Any]] ?? []
        let activeIncident = incidents.first { item in
            let st = (item["status"] as? String)?.lowercased() ?? ""
            return st != "resolved" && st != "postmortem"
        }
        let incidentTitle = activeIncident?["name"] as? String
        let health: UpstreamServiceHealth
        switch indicator {
        case "none":
            health = .operational
        case "minor":
            health = .degraded
        case "major", "critical":
            health = .outage
        case "maintenance":
            health = .maintenance
        default:
            health = incidentTitle != nil ? .degraded : .operational
        }
        return ProviderServiceStatus(
            serviceKey: key,
            displayName: displayName,
            status: health,
            incidentTitle: incidentTitle,
            statusPageURL: pageURL,
            checkedAt: now
        )
    }

    private func fetchDeepSeekStatus(now: Date) async -> ProviderServiceStatus {
        let pageURL = "https://status.deepseek.com"
        guard let url = URL(string: pageURL),
              let resp = try? await http.send(PulseHTTPRequest(method: "GET", url: url, headers: ["Accept": "text/html,application/json"], timeoutSeconds: 8)),
              (200..<300).contains(resp.statusCode),
              let text = String(data: resp.body, encoding: .utf8) else {
            return ProviderServiceStatus(serviceKey: "deepseek", displayName: "DeepSeek", status: .unknown, statusPageURL: pageURL, checkedAt: now)
        }
        let (health, incident) = Self.deepSeekHealth(page: text)
        return ProviderServiceStatus(serviceKey: "deepseek", displayName: "DeepSeek", status: health, incidentTitle: incident, statusPageURL: pageURL, checkedAt: now)
    }

    /// DeepSeek's status page has no public API. Its embedded data lists what is going on right now under `active_changes`.
    /// Words elsewhere on the page prove nothing: its own labels and past incidents always contain "degraded".
    static func deepSeekHealth(page: String) -> (UpstreamServiceHealth, String?) {
        let open = #"self.__next_f.push([1,""#, close = #""])</script>"#
        let data = page.components(separatedBy: open).dropFirst().compactMap { piece -> String? in
            guard let end = piece.range(of: close) else { return nil }
            return try? JSONDecoder().decode(String.self, from: Data(("\"" + piece[..<end.lowerBound] + "\"").utf8))
        }.joined()
        guard let key = data.range(of: #""active_changes":["#),
              let list = jsonArray(data[data.index(before: key.upperBound)...]) else { return (.unknown, nil) }
        let current = list.filter { !["resolved", "completed", "cancelled", "scheduled"].contains($0["status"] as? String ?? "") }
        if let incident = current.first(where: { $0["type"] as? String != "maintenance" }) {
            let parts = incident["affected_components"] as? [[String: Any]] ?? []
            return (parts.contains { $0["status"] as? String == "full_outage" } ? .outage : .degraded, incident["title"] as? String)
        }
        return (current.isEmpty ? .operational : .maintenance, current.first?["title"] as? String)
    }

    /// The array that starts the text, up to its matching bracket.
    private static func jsonArray(_ text: Substring) -> [[String: Any]]? {
        var depth = 0, inString = false, escaped = false
        for index in text.indices {
            let c = text[index]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
                continue
            }
            switch c {
            case "\"": inString = true
            case "[", "{": depth += 1
            case "]", "}":
                depth -= 1
                if depth == 0 { return (try? JSONSerialization.jsonObject(with: Data(text[...index].utf8))) as? [[String: Any]] }
            default: break
            }
        }
        return nil
    }

    private func fetchGoogleCloudGeminiStatus(now: Date) async -> ProviderServiceStatus {
        let pageURL = "https://status.cloud.google.com"
        guard let url = URL(string: "https://status.cloud.google.com/incidents.json"),
              let resp = try? await http.send(PulseHTTPRequest(method: "GET", url: url, headers: ["Accept": "application/json"], timeoutSeconds: 8)),
              (200..<300).contains(resp.statusCode),
              let list = (try? JSONSerialization.jsonObject(with: resp.body)) as? [[String: Any]] else {
            return ProviderServiceStatus(serviceKey: "gemini", displayName: "Google / Gemini", status: .unknown, statusPageURL: pageURL, checkedAt: now)
        }
        let active = list.first { item in
            guard item["end"] == nil || item["end"] is NSNull else { return false }
            let name = (item["service_name"] as? String)?.lowercased() ?? ""
            let desc = (item["external_desc"] as? String)?.lowercased() ?? ""
            return name.contains("gemini") || name.contains("vertex") || desc.contains("gemini") || desc.contains("ai studio")
        }
        if let active {
            let sev = (active["severity"] as? String)?.lowercased() ?? "medium"
            let title = active["external_desc"] as? String
            return ProviderServiceStatus(
                serviceKey: "gemini",
                displayName: "Google / Gemini",
                status: sev == "high" ? .outage : .degraded,
                incidentTitle: title,
                statusPageURL: pageURL,
                checkedAt: now
            )
        }
        return ProviderServiceStatus(serviceKey: "gemini", displayName: "Google / Gemini", status: .operational, statusPageURL: pageURL, checkedAt: now)
    }
}
