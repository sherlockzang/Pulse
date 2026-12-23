import SwiftUI
import WidgetKit
#if canImport(PulseWidgetShared)
import PulseWidgetShared
#endif

/// The widget has no settings of its own, so Pulse passes its language along with the numbers.
enum PulseWidgetLanguage {
    static func follow(_ snapshot: PulseWidgetSnapshot?) {
        guard let snapshot else { return Localization.select(.system) }
        // Snapshots written by versions without a language setting are Chinese.
        Localization.select(snapshot.language.flatMap(AppLanguage.init(rawValue:)) ?? .chinese)
    }
}

struct PulseWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: PulseWidgetSnapshot
    var isCurrentDay: Bool { Calendar.current.isDate(snapshot.updatedAt, inSameDayAs: date) }
}

struct PulseTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> PulseWidgetEntry {
        PulseWidgetEntry(date: .now, snapshot: .previewPlaceholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (PulseWidgetEntry) -> Void) {
        let live = PulseWidgetSnapshotStore.read()
        PulseWidgetLanguage.follow(live)
        if let live {
            completion(PulseWidgetEntry(date: .now, snapshot: live))
        } else if context.isPreview {
            completion(PulseWidgetEntry(date: .now, snapshot: .previewPlaceholder))
        } else {
            completion(PulseWidgetEntry(date: .now, snapshot: .empty))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PulseWidgetEntry>) -> Void) {
        let now = Date()
        let saved = PulseWidgetSnapshotStore.read()
        PulseWidgetLanguage.follow(saved)
        let snapshot = saved ?? .empty
        // Schedule time boundaries in advance. A late host refresh must never make a
        // previous day or an expired quota appear current. WidgetKit owns the timers.
        let nextRefresh = now.addingTimeInterval(900)
        let midnight = Calendar.current.dateInterval(of: .day, for: now)?.end ?? nextRefresh
        var dates = Set([now, midnight, now.addingTimeInterval(1800)])
        for q in snapshot.quotas {
            if let reset = q.resetsAt, reset > now && reset <= midnight { dates.insert(reset) }
        }
        for minutes in [5, 10, 15] { dates.insert(now.addingTimeInterval(TimeInterval(minutes * 60))) }
        let entries = dates.sorted().map { PulseWidgetEntry(date: $0, snapshot: snapshot) }
        completion(Timeline(entries: entries, policy: .after(min(nextRefresh, midnight))))
    }
}

@main
struct PulseWidgetBundle: WidgetBundle {
    init() { PulseWidgetLanguage.follow(PulseWidgetSnapshotStore.read()) }

    var body: some Widget {
        PulseSummaryWidget()
        PulseQuotasWidget()
        PulseAntigravityQuotaWidget()
        PulseDailyModelsWidget()
        PulseTopModelsWidget()
        PulseHeatmapWidget()
    }
}
