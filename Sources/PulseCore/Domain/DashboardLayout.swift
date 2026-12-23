import Foundation

/// A part of the overview page that can be moved, hidden and resized.
public enum DashboardModule: String, CaseIterable, Codable, Sendable, Identifiable {
    case summary, lifetime, distribution, trend, heatmap, details
    /// These also have a page of their own, so they start hidden.
    case quotas, growth, findings
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .summary: L("用量概览")
        case .lifetime: L("累计统计")
        case .distribution: L("工具与公司分布")
        case .trend: L("用量趋势")
        case .heatmap: L("活跃热力图")
        case .details: L("明细表")
        case .quotas: L("剩余额度")
        case .growth: L("用量变化原因")
        case .findings: L("值得留意与建议")
        }
    }

    /// Tables and the pair of distribution cards need the whole width to stay readable.
    public var canBeHalf: Bool { self != .distribution && self != .details }
}

/// What the overview page shows, from top to bottom.
public struct DashboardLayout: Equatable, Sendable {
    public struct Item: Equatable, Sendable, Identifiable {
        public var id: DashboardModule { module }
        public let module: DashboardModule
        public var isVisible: Bool
        public var isHalf: Bool

        public init(_ module: DashboardModule, isVisible: Bool = true, isHalf: Bool = false) {
            self.module = module
            self.isVisible = isVisible
            self.isHalf = isHalf && module.canBeHalf
        }
    }

    public private(set) var items: [Item]

    public static let standard = DashboardLayout(items: [
        Item(.summary, isHalf: true), Item(.lifetime, isHalf: true), Item(.distribution), Item(.trend, isHalf: true),
        Item(.heatmap, isHalf: true), Item(.details), Item(.quotas, isVisible: false, isHalf: true),
        Item(.growth, isVisible: false, isHalf: true), Item(.findings, isVisible: false)
    ])

    /// Every module appears once. Modules that the items do not mention, for example because they are new in this
    /// version, are added with their standard settings.
    public init(items: [Item]) {
        var seen = Set<DashboardModule>()
        var all = items.filter { seen.insert($0.module).inserted }
        if seen.count < DashboardModule.allCases.count {
            all += Self.standard.items.filter { !seen.contains($0.module) }
        }
        self.items = all
    }

    public mutating func move(from source: IndexSet, to destination: Int) {
        let moving = source.map { items[$0] }
        var rest = items.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        rest.insert(contentsOf: moving, at: destination - source.count { $0 < destination })
        items = rest
    }

    /// Puts a module in the place of another one, which moves aside.
    public mutating func move(_ module: DashboardModule, to other: DashboardModule) {
        guard module != other, let from = items.firstIndex(where: { $0.module == module }), let to = items.firstIndex(where: { $0.module == other }) else { return }
        items.insert(items.remove(at: from), at: to)
    }

    public subscript(_ module: DashboardModule) -> Item {
        get { items.first { $0.module == module } ?? Item(module, isVisible: false) }
        set { if let index = items.firstIndex(where: { $0.module == module }) { items[index] = Item(module, isVisible: newValue.isVisible, isHalf: newValue.isHalf) } }
    }

    /// The visible modules in rows. Two halves in a row share it, and a half without a neighbour gets the whole width.
    public var rows: [[DashboardModule]] {
        var rows: [[DashboardModule]] = [], open: DashboardModule?
        for item in items where item.isVisible {
            if item.isHalf, let left = open {
                rows.append([left, item.module])
                open = nil
            } else {
                if let left = open { rows.append([left]) }
                open = item.isHalf ? item.module : nil
                if !item.isHalf { rows.append([item.module]) }
            }
        }
        if let left = open { rows.append([left]) }
        return rows
    }

    // MARK: Saving

    /// One short text per module, such as "trend:half" or "quotas:full:hidden", in display order.
    public var saved: [String] {
        items.map { "\($0.module.rawValue):\($0.isHalf ? "half" : "full")\($0.isVisible ? "" : ":hidden")" }
    }

    /// Unknown modules are skipped and unknown words are ignored, so settings from another version still load.
    public init(saved: [String]?) {
        guard let saved else { self = .standard; return }
        self.init(items: saved.compactMap { entry in
            let words = entry.split(separator: ":").map(String.init)
            guard let module = words.first.flatMap(DashboardModule.init(rawValue:)) else { return nil }
            let isHalf = words.contains("half") || (!words.contains("full") && Self.standard.items.first { $0.module == module }?.isHalf == true)
            return Item(module, isVisible: !words.contains("hidden"), isHalf: isHalf)
        })
    }
}
