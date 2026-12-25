import Foundation

private struct PricingCatalogFile: Codable {
    let schemaVersion: Int
    let updatedAt: String
    let units: String
    let rules: [PricingRule]
}

public struct PricedTokenResult: Equatable, Sendable {
    public let isPriced: Bool
    public let estimatedUSD: Double
    public let cacheSavingsUSD: Double
    public let source: String?
    public let effectiveDate: String?
    public let usedLongContextTier: Bool
    public let usedOffPeakDiscount: Bool

    public init(
        isPriced: Bool,
        estimatedUSD: Double,
        cacheSavingsUSD: Double = 0,
        source: String?,
        effectiveDate: String?,
        usedLongContextTier: Bool,
        usedOffPeakDiscount: Bool
    ) {
        self.isPriced = isPriced
        self.estimatedUSD = estimatedUSD
        self.cacheSavingsUSD = cacheSavingsUSD
        self.source = source
        self.effectiveDate = effectiveDate
        self.usedLongContextTier = usedLongContextTier
        self.usedOffPeakDiscount = usedOffPeakDiscount
    }

    public static let unpriced = PricedTokenResult(
        isPriced: false,
        estimatedUSD: 0,
        cacheSavingsUSD: 0,
        source: nil,
        effectiveDate: nil,
        usedLongContextTier: false,
        usedOffPeakDiscount: false
    )
}

public struct PricingEngine: Sendable {
    public let builtInRules: [PricingRule]
    private let builtInIndex: [String: [PricingRule]]
    public var openRouterRules: [PricingRule] {
        didSet { rebuildOpenRouterIndex() }
    }
    private var openRouterIndex: [String: PricingRule] = [:]
    public var customRules: [CustomPricingRecord]

    public init(
        builtInRules: [PricingRule] = [],
        customRules: [CustomPricingRecord] = [],
        openRouterRules: [PricingRule] = []
    ) {
        self.builtInRules = builtInRules
        self.customRules = customRules
        self.openRouterRules = openRouterRules
        var idx: [String: [PricingRule]] = [:]
        for rule in builtInRules {
            idx[rule.model.lowercased(), default: []].append(rule)
            for alias in rule.aliases {
                idx[alias.lowercased(), default: []].append(rule)
            }
        }
        self.builtInIndex = idx
        rebuildOpenRouterIndex()
    }

    private mutating func rebuildOpenRouterIndex() {
        var idx: [String: PricingRule] = [:]
        // Variants such as ":batch" repeat the standard entry's canonical name at another price.
        // They answer only to their own full id.
        for rule in openRouterRules where rule.model.contains(":") {
            idx[rule.model.lowercased()] = rule
        }
        for rule in openRouterRules where !rule.model.contains(":") {
            for name in [rule.model] + rule.aliases {
                let full = name.lowercased()
                idx[full] = rule
                // Local logs name models without the vendor, and Claude logs write 5-5 for 5.5.
                guard !full.hasPrefix("~"), let slash = full.lastIndex(of: "/") else { continue }
                let short = String(full[full.index(after: slash)...])
                for key in [short, Self.replaceDigitDotDigit(short)] where idx[key] == nil { idx[key] = rule }
            }
        }
        self.openRouterIndex = idx
    }

    private static let utcCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }()

    public static func loadDefault(bundle: Bundle? = nil, contractsURL: URL? = nil) -> PricingEngine {
        var candidateURLs: [URL] = []
        if let contractsURL {
            candidateURLs.append(contractsURL)
        }
        if let resURL = bundle?.url(forResource: "pricing-overrides", withExtension: "json") {
            candidateURLs.append(resURL)
        }
        if let mainResURL = Bundle.main.url(forResource: "pricing-overrides", withExtension: "json") {
            candidateURLs.append(mainResURL)
        }
        let cwdURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Contracts/pricing-overrides.json")
        candidateURLs.append(cwdURL)

        #if DEBUG
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Pricing
            .deletingLastPathComponent() // PulseCore
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // Pulse
            .appendingPathComponent("Contracts/pricing-overrides.json")
        candidateURLs.append(sourceURL)
        #endif

        for url in candidateURLs {
            if let data = try? Data(contentsOf: url),
               let catalog = try? JSONDecoder().decode(PricingCatalogFile.self, from: data) {
                return PricingEngine(builtInRules: catalog.rules, openRouterRules: Self.loadCachedOpenRouterRules())
            }
        }
        return PricingEngine(builtInRules: Self.embeddedFallbackRules, openRouterRules: Self.loadCachedOpenRouterRules())
    }

    public static func openRouterCacheURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Pulse/openrouter-pricing.json")
    }

    public static func openRouterCacheUpdatedAt() -> Date? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: openRouterCacheURL().path) else { return nil }
        return attrs[.modificationDate] as? Date
    }

    public static func loadCachedOpenRouterRules() -> [PricingRule] {
        let url = openRouterCacheURL()
        guard let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(PricingCatalogFile.self, from: data) else {
            return []
        }
        guard catalog.schemaVersion < 2 else { return catalog.rules }
        // Version 1 stored a missing cache price as 0.
        return catalog.rules.map { rule in
            guard rule.inputPerMTok > 0, rule.cacheReadPerMTok == 0 || rule.cacheWritePerMTok == 0 else { return rule }
            return PricingRule(model: rule.model, aliases: rule.aliases, inputPerMTok: rule.inputPerMTok, outputPerMTok: rule.outputPerMTok,
                               cacheReadPerMTok: rule.cacheReadPerMTok == 0 ? rule.inputPerMTok : rule.cacheReadPerMTok,
                               cacheWritePerMTok: rule.cacheWritePerMTok == 0 ? rule.inputPerMTok : rule.cacheWritePerMTok,
                               effectiveDate: rule.effectiveDate, source: rule.source)
        }
    }

    public static func parseOpenRouterModelsJSON(_ data: Data, updatedAt: String = PulseDateHelpers.localDayString(from: Date())) -> [PricingRule] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = root["data"] as? [[String: Any]] else { return [] }
        var rules: [PricingRule] = []
        rules.reserveCapacity(list.count)
        for item in list {
            guard let id = item["id"] as? String,
                  let pricing = item["pricing"] as? [String: Any] else { continue }
            func perMTok(_ key: String) -> Double? {
                if let s = pricing[key] as? String, let v = Double(s), v.isFinite, v >= 0 {
                    return v * 1_000_000.0
                }
                if let n = pricing[key] as? NSNumber {
                    let v = n.doubleValue
                    return v.isFinite && v >= 0 ? v * 1_000_000.0 : nil
                }
                return nil
            }
            guard let input = perMTok("prompt"), let output = perMTok("completion") else { continue }
            // Without a listed discount, cached tokens cost the same as any other input.
            let cacheRead = perMTok("input_cache_read") ?? input
            let cacheWrite = perMTok("input_cache_write") ?? input
            var aliases: [String] = []
            if let canonical = item["canonical_slug"] as? String, !canonical.isEmpty, canonical != id {
                aliases.append(canonical)
            }
            rules.append(PricingRule(
                model: id,
                aliases: aliases,
                inputPerMTok: input,
                outputPerMTok: output,
                cacheReadPerMTok: cacheRead,
                cacheWritePerMTok: cacheWrite,
                effectiveDate: updatedAt,
                source: "OpenRouter Live Catalog"
            ))
        }
        return rules
    }

    public static func saveOpenRouterRules(_ rules: [PricingRule]) throws {
        let url = openRouterCacheURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let catalog = PricingCatalogFile(
            schemaVersion: 2,
            updatedAt: PulseDateHelpers.localDayString(from: Date()),
            units: "usd_per_million_tokens",
            rules: rules
        )
        let data = try JSONEncoder().encode(catalog)
        try data.write(to: url, options: .atomic)
    }

    public static func isOpenRouterCacheFresh(maxAgeSeconds: TimeInterval = 86_400) -> Bool {
        guard let mtime = openRouterCacheUpdatedAt() else { return false }
        return Date().timeIntervalSince(mtime) < maxAgeSeconds
    }

    public static let embeddedFallbackRules: [PricingRule] = [
        PricingRule(model: "gpt-6.3-astra", aliases: ["openai/gpt-6.3-astra"], inputPerMTok: 8.0, outputPerMTok: 40.0, cacheReadPerMTok: 0.4, cacheWritePerMTok: 10.0, longContextThresholdInputTokens: 272_000, longContextInputMultiplier: 2.0, longContextOutputMultiplier: 1.5, effectiveDate: "2026-12-13", source: "OpenAI API Standard (embedded)"),
        PricingRule(model: "gpt-6.2-sol", aliases: ["openai/gpt-6.2-sol"], inputPerMTok: 2.0, outputPerMTok: 10.0, cacheReadPerMTok: 0.1, cacheWritePerMTok: 2.5, longContextThresholdInputTokens: 272_000, longContextInputMultiplier: 2.0, longContextOutputMultiplier: 1.5, effectiveDate: "2026-11-18", source: "OpenAI API Standard (embedded)"),
        PricingRule(model: "gpt-6.1-terra", aliases: ["openai/gpt-6.1-terra"], inputPerMTok: 1.0, outputPerMTok: 5.0, cacheReadPerMTok: 0.05, cacheWritePerMTok: 1.25, longContextThresholdInputTokens: 272_000, longContextInputMultiplier: 2.0, longContextOutputMultiplier: 1.5, effectiveDate: "2026-11-01", source: "OpenAI API Standard (embedded)"),
        PricingRule(model: "gemini-helium", aliases: ["gemini-4-helium", "google/gemini-helium", "google/gemini-4-helium"], inputPerMTok: 1.5, outputPerMTok: 7.5, cacheReadPerMTok: 0.075, cacheWritePerMTok: 0.0, effectiveDate: "2026-12-19", source: "Google Standard (embedded)")
    ]

    public func allDisplayRules() -> [PricingRule] {
        let convertedCustom = customRules.map { rec in
            PricingRule(
                model: rec.modelPattern,
                aliases: [],
                inputPerMTok: rec.inputPerMTok,
                outputPerMTok: rec.outputPerMTok,
                cacheReadPerMTok: rec.cacheReadPerMTok,
                cacheWritePerMTok: rec.cacheWritePerMTok,
                effectiveDate: rec.effectiveDate,
                source: rec.sourceNote.isEmpty ? L("用户自定义") : rec.sourceNote,
                isCustom: true,
                providerFilter: rec.provider,
                customRuleId: rec.id
            )
        }
        return convertedCustom + builtInRules
    }

    /// A rule and the period it applies to.
    struct DatedRule: Sendable {
        let rule: PricingRule
        var start = Date.distantPast
        var end = Date.distantFuture
    }

    public func resolveRule(for modelId: String, provider: ProviderID? = nil, at timestamp: Date) -> PricingRule? {
        Self.rule(in: datedRules(for: modelId, provider: provider), at: timestamp)
    }

    /// Whether a price for the model was published. A model with only the user's own price may be an internal one that nobody can choose.
    func hasPublishedPrice(for modelId: String) -> Bool {
        datedRules(for: modelId, provider: nil).contains { !$0.rule.isCustom }
    }

    static func rule(in rules: [DatedRule], at timestamp: Date) -> PricingRule? {
        rules.first { timestamp >= $0.start && timestamp < $0.end }?.rule
    }

    /// Every rule that can apply to a model, in order of precedence: custom, built in, live catalog.
    /// Unknown internal models such as codex-auto-review stay unpriced unless the user adds a price.
    func datedRules(for modelId: String, provider: ProviderID?) -> [DatedRule] {
        let candidates = Self.normalizedCandidates(for: modelId)
        guard !candidates.isEmpty else { return [] }
        var out: [DatedRule] = []

        // 1. Custom prices, from the day the user chose. The newest price in force wins.
        let usable = customRules.filter { $0.provider == nil || provider == nil || $0.provider == provider }
        for candidate in candidates {
            let matches = usable
                .filter { $0.modelPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == candidate }
                .sorted { ($0.effectiveDate, $0.updatedAt) > ($1.effectiveDate, $1.updatedAt) }
            for custom in matches {
                out.append(DatedRule(rule: PricingRule(
                    model: custom.modelPattern,
                    inputPerMTok: custom.inputPerMTok,
                    outputPerMTok: custom.outputPerMTok,
                    cacheReadPerMTok: custom.cacheReadPerMTok,
                    cacheWritePerMTok: custom.cacheWritePerMTok,
                    effectiveDate: custom.effectiveDate,
                    source: custom.sourceNote.isEmpty ? L("用户自定义") : custom.sourceNote,
                    isCustom: true,
                    providerFilter: custom.provider
                ), start: Self.dayStart(custom.effectiveDate, calendar: .current) ?? .distantPast))
            }
        }

        // 2. Built-in prices. The oldest open-ended one also covers usage from before its start date.
        if let hits = candidates.lazy.compactMap({ builtInIndex[$0] }).first(where: { !$0.isEmpty }) {
            let newestFirst = hits.sorted { $0.effectiveDate > $1.effectiveDate }
            for rule in newestFirst {
                let lastDay = rule.endDate.flatMap { Self.dayStart($0, calendar: Self.utcCalendar) }
                out.append(DatedRule(rule: rule, start: Self.dayStart(rule.effectiveDate, calendar: Self.utcCalendar) ?? .distantPast,
                                     end: lastDay?.addingTimeInterval(86_400) ?? .distantFuture))
            }
            if let fallback = newestFirst.last(where: { $0.endDate == nil }) {
                out.append(DatedRule(rule: fallback))
                return out
            }
        }

        // 3. Live OpenRouter catalog.
        if let hit = candidates.lazy.compactMap({ openRouterIndex[$0] }).first {
            out.append(DatedRule(rule: hit))
        }
        return out
    }

    private static func dayStart(_ day: String, calendar: Calendar) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    public func estimateCost(for event: UsageEvent) -> PricedTokenResult {
        Self.estimateCost(for: event, rule: resolveRule(for: event.modelId, provider: event.provider, at: event.timestamp))
    }

    /// - Parameter asListed: price the tokens as if the model of the rule had been used through its own API at the normal
    ///   service tier, whichever tool recorded them.
    static func estimateCost(for event: UsageEvent, rule: PricingRule?, asListed: Bool = false) -> PricedTokenResult {
        guard let rule else { return .unpriced }

        let freshInput = Double(event.freshInputTokens)
        let cacheRead = Double(max(0, min(event.cachedInputTokens, event.inputTokens)))
        let cacheWrite5m = Double(max(0, event.cacheWrite5mTokens))
        let cacheWrite1h = Double(max(0, event.cacheWrite1hTokens))
        // Reasoning tokens already included in output_tokens for Codex/Muse/Antigravity; do NOT double-bill.
        let output = Double(max(0, event.reasoningIncludedInOutput ? event.outputTokens : (event.outputTokens + event.reasoningOutputTokens)))

        var inputMult = 1.0
        var outputMult = 1.0
        var usedLongContext = false
        if let threshold = rule.longContextThresholdInputTokens,
           event.inputTokens > threshold {
            inputMult = rule.longContextInputMultiplier ?? 2.0
            outputMult = rule.longContextOutputMultiplier ?? 1.5
            usedLongContext = true
        }

        var usedOffPeak = false
        if rule.deepSeekPeakOffPeak == true && Self.isDeepSeekOffPeak(at: event.timestamp) {
            inputMult *= 0.5
            outputMult *= 0.5
            usedOffPeak = true
        }

        // Codex service tier multipliers (fast/priority = 2x, ultrafast = 6x).
        if !asListed, event.provider == .codex, let tier = event.serviceTier?.lowercased() {
            if tier == "ultrafast" {
                inputMult *= 6.0
                outputMult *= 6.0
            } else if tier == "priority" || tier == "fast" {
                inputMult *= 2.0
                outputMult *= 2.0
            }
        }

        let rate5m = rule.cacheWrite5mPerMTok ?? rule.cacheWritePerMTok
        let rate1h: Double
        if let explicit1h = rule.cacheWrite1hPerMTok {
            rate1h = explicit1h
        } else if asListed ? ModelCompany.resolve(modelId: rule.model, fallbackProvider: .doubao) == .anthropic : event.provider == .claude {
            rate1h = rule.inputPerMTok * 2.0
        } else {
            rate1h = rule.cacheWritePerMTok
        }

        let cost = (
            (freshInput * rule.inputPerMTok * inputMult) +
            (cacheRead * rule.cacheReadPerMTok * inputMult) +
            (cacheWrite5m * rate5m * inputMult) +
            (cacheWrite1h * rate1h * inputMult) +
            (output * rule.outputPerMTok * outputMult)
        ) / 1_000_000.0

        let cacheSavings = cacheRead * max(0, (rule.inputPerMTok - rule.cacheReadPerMTok) * inputMult) / 1_000_000.0

        return PricedTokenResult(
            isPriced: true,
            estimatedUSD: max(0, cost),
            cacheSavingsUSD: max(0, cacheSavings),
            source: rule.source,
            effectiveDate: rule.effectiveDate,
            usedLongContextTier: usedLongContext,
            usedOffPeakDiscount: usedOffPeak
        )
    }

    /// DeepSeek V4 / V4.1 peak hours: 01:00–04:00 UTC and 06:00–10:00 UTC.
    /// Starting 2026-08-22T16:00:00Z (Beijing 2026-08-23 00:00), Beijing weekends are off-peak (0.5x) all day.
    public static func isDeepSeekOffPeak(at date: Date) -> Bool {
        let seconds = Int64(floor(date.timeIntervalSince1970))
        func floorDiv(_ a: Int64, _ b: Int64) -> Int64 { a >= 0 ? a / b : (a - b + 1) / b }
        let weekendPolicyStart: Int64 = 1_787_414_400 // 2026-08-22T16:00:00Z
        if seconds >= weekendPolicyStart {
            // 1970-01-01 was a Thursday. 0=Sunday, 6=Saturday, in UTC+8.
            let weekday = (floorDiv(seconds + 8 * 3600, 86_400) + 4) % 7
            if weekday == 0 || weekday == 6 { return true }
        }
        let hour = floorDiv(seconds, 3600) - floorDiv(seconds, 86_400) * 24
        let isPeak = (hour >= 1 && hour < 4) || (hour >= 6 && hour < 10)
        return !isPeak
    }

    public static func normalizedCandidates(for rawModel: String) -> [String] {
        let base = rawModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !base.isEmpty else { return [] }

        var results: [String] = []
        func push(_ s: String) {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !results.contains(trimmed) else { return }
            results.append(trimmed)
        }

        push(base)

        // Strip provider prefix (e.g., google/gemini-helium, openai/gpt-6.3-astra)
        let unprefixed: String
        if let slash = base.lastIndex(of: "/") {
            unprefixed = String(base[base.index(after: slash)...])
            push(unprefixed)
        } else {
            unprefixed = base
        }

        // Guard against delivery tiers that should NOT inherit standard rates silently.
        let nonStandardTiers = ["-batch", "-flex", "-priority"]
        let hasNonStandard = nonStandardTiers.contains { unprefixed.hasSuffix($0) }
        if !hasNonStandard {
            let thinkingSuffixes = [
                "-tiered-xhigh", "-tiered-high", "-tiered-medium", "-tiered-low", "-tiered-minimal",
                "-xhigh", "-high", "-medium", "-low", "-minimal", "-wm"
            ]
            for suffix in thinkingSuffixes where unprefixed.hasSuffix(suffix) {
                let stripped = String(unprefixed.dropLast(suffix.count))
                push(stripped)
            }
        }

        // Claude dot <-> dash normalization (e.g. claude-opus-5.5 <-> claude-opus-5-5), zero-alloc ASCII scan
        let snapshot = results
        for item in snapshot {
            let dashed = Self.replaceDigitDotDigit(item)
            if dashed != item {
                push(dashed)
            }
        }

        return results
    }

    private static func replaceDigitDotDigit(_ s: String) -> String {
        let bytes = Array(s.utf8)
        guard bytes.count >= 3 else { return s }
        var out = bytes
        var changed = false
        for i in 1..<(bytes.count - 1) {
            if bytes[i] == 0x2E, // '.'
               bytes[i - 1] >= 0x30 && bytes[i - 1] <= 0x39,
               bytes[i + 1] >= 0x30 && bytes[i + 1] <= 0x39 {
                out[i] = 0x2D // '-'
                changed = true
            }
        }
        return changed ? String(decoding: out, as: UTF8.self) : s
    }

}

/// Prices a run of events. A long history holds few distinct models, so each one is looked up once.
struct PriceBook {
    private struct Key: Hashable { let provider: ProviderID; let model: String }
    private let engine: PricingEngine
    private var rules: [Key: [PricingEngine.DatedRule]] = [:]

    init(_ engine: PricingEngine) { self.engine = engine }

    mutating func price(_ event: UsageEvent) -> PricedTokenResult {
        let key = Key(provider: event.provider, model: event.modelId)
        let dated: [PricingEngine.DatedRule]
        if let known = rules[key] {
            dated = known
        } else {
            dated = engine.datedRules(for: event.modelId, provider: event.provider)
            rules[key] = dated
        }
        return PricingEngine.estimateCost(for: event, rule: PricingEngine.rule(in: dated, at: event.timestamp))
    }

    /// What the higher price for a long context added to the estimate of an event.
    mutating func longContextSurcharge(_ event: UsageEvent, price: PricedTokenResult) -> Double {
        guard price.usedLongContextTier, let rule = PricingEngine.rule(in: rules[Key(provider: event.provider, model: event.modelId)] ?? [], at: event.timestamp) else { return 0 }
        var plain = rule
        plain.longContextThresholdInputTokens = nil
        return price.estimatedUSD - PricingEngine.estimateCost(for: event, rule: plain).estimatedUSD
    }
}

public enum LiveExchangeRateStore {
    private struct CacheFile: Codable {
        let updatedAtEpoch: Double
        let rates: [String: Double]
    }

    public static func cacheURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Pulse/fx-rates.json")
    }

    public static func loadCachedRates() -> [CurrencyCode: Double] {
        guard let data = try? Data(contentsOf: cacheURL()),
              let cache = try? JSONDecoder().decode(CacheFile.self, from: data) else {
            return [:]
        }
        var out: [CurrencyCode: Double] = [:]
        for c in CurrencyCode.allCases {
            if let r = cache.rates[c.rawValue], r.isFinite, r > 0 {
                out[c] = r
            }
        }
        return out
    }

    public static func isCacheFresh(maxAgeSeconds: TimeInterval = 86_400) -> Bool {
        guard let data = try? Data(contentsOf: cacheURL()),
              let cache = try? JSONDecoder().decode(CacheFile.self, from: data) else {
            return false
        }
        return Date().timeIntervalSince1970 - cache.updatedAtEpoch < maxAgeSeconds
    }

    public static func parseAndSave(_ data: Data) -> [CurrencyCode: Double]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let ratesObj = root["rates"] as? [String: Any] else {
            return nil
        }
        var raw: [String: Double] = [:]
        var out: [CurrencyCode: Double] = [:]
        for c in CurrencyCode.allCases {
            let val: Double?
            if let d = ratesObj[c.rawValue] as? Double { val = d }
            else if let n = ratesObj[c.rawValue] as? NSNumber { val = n.doubleValue }
            else { val = nil }
            if let v = val, v.isFinite, v > 0 {
                raw[c.rawValue] = v
                out[c] = v
            }
        }
        guard !raw.isEmpty else { return nil }
        let cache = CacheFile(updatedAtEpoch: Date().timeIntervalSince1970, rates: raw)
        if let encoded = try? JSONEncoder().encode(cache) {
            let url = cacheURL()
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? encoded.write(to: url, options: .atomic)
        }
        return out
    }
}
