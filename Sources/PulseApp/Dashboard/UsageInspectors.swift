import SwiftUI
import PulseCore

func intervalLabel(_ start: Date, _ end: Date) -> String {
    let format = DateFormatter()
    let zone = TimeZone.current
    let initial = zone.secondsFromGMT(for: start)
    // A short interval can lie entirely within either copy of a repeated hour.
    let showOffset = initial != zone.secondsFromGMT(for: end)
        || initial != zone.secondsFromGMT(for: start.addingTimeInterval(-7200))
        || initial != zone.secondsFromGMT(for: end.addingTimeInterval(7200))
    let thisYear = [start, end].allSatisfy { Calendar.current.isDate($0, equalTo: Date(), toGranularity: .year) }
    format.locale = Localization.locale
    format.dateFormat = (Localization.isEnglish ? (thisYear ? "MMM d, HH:mm" : "MMM d, yyyy, HH:mm") : "yy/MM/dd HH:mm") + (showOffset ? " Z" : "")
    return "\(format.string(from: start)) – \(format.string(from: end))"
}

struct TimeEndpoint: View {
    let title: String
    @Binding var date: Date
    var ending = false

    private var day: Date {
        Calendar.current.startOfDay(for: ending ? date.addingTimeInterval(-1) : date)
    }

    var body: some View {
        let cal = Calendar.current
        let current = day
        let end = cal.dateInterval(of: .day, for: current)?.end ?? date
        let is24 = ending && date == end
        let slots = TrendScale.slots(on: current)
        let selection = Binding<Date>(get: { current }, set: { newDay in
            if is24, let boundary = cal.dateInterval(of: .day, for: newDay)?.end {
                date = boundary
            } else {
                let choices = TrendScale.slots(on: newDay)
                let minute = cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
                date = choices.first(where: {
                    cal.component(.hour, from: $0) * 60 + cal.component(.minute, from: $0) >= minute
                }) ?? choices.last ?? newDay
            }
        })
        HStack {
            DatePicker(title, selection: selection, in: ...Date(), displayedComponents: .date)
                .datePickerStyle(.compact)
            Spacer()
            Menu {
                ForEach(slots, id: \.self) { slot in
                    if !ending || slot > current {
                        Button(clock(slot)) { date = slot }
                    }
                }
                if ending { Button(L("24:00 · 当日结束")) { date = end } }
            } label: {
                Text(is24 ? "24:00" : clock(date)).monospacedDigit()
            }.frame(width: 136)
        }
    }
    private func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm Z"
        return f.string(from: d)
    }
}

extension DashboardUIState {
    func prepareRange(_ app: PulseAppState) {
        if app.selectedRangePreset == .custom, app.customStartDate < app.customEndDate {
            draftStart = app.customStartDate
            draftEnd = app.customEndDate
            return
        }
        if let saved = app.savedCustomInterval {
            draftStart = saved.start
            draftEnd = saved.end
            return
        }
        let range = app.reportRange
        let first = app.activeReport.days.first?.date ?? Calendar.current.startOfDay(for: Date())
        draftStart = app.selectedRangePreset == .all ? first : TrendScale.halfHour.interval(for: range.start).start
        draftEnd = TrendScale.halfHour.interval(for: range.end.addingTimeInterval(-0.001)).end
    }
}

struct RangeEditor: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState
    let close: () -> Void
    var body: some View {
        let valid = ui.draftStart < ui.draftEnd && ui.draftStart <= Date()
        VStack(alignment: .leading, spacing: 12) {
            Text(L("自定义时间范围")).font(.headline)
            TimeEndpoint(title: L("开始"), date: $ui.draftStart)
            TimeEndpoint(title: L("结束"), date: $ui.draftEnd, ending: true)
            Text(L("\(TimeZone.current.identifier) · 包含开始，不含结束 · 每 30 分钟一段"))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if !valid {
                    Text(ui.draftStart > Date() ? L("开始时间不能晚于现在") : L("结束须晚于开始")).foregroundStyle(.orange)
                } else if appState.savedCustomInterval != nil {
                    Button(L("清除保留")) {
                        appState.clearSavedCustomInterval()
                        close()
                    }
                    .buttonStyle(.link)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("取消"), action: close).keyboardShortcut(.cancelAction)
                Button(L("应用")) {
                    let interval = DateInterval(start: ui.draftStart, end: ui.draftEnd)
                    close()
                    appState.saveAndSelectCustomInterval(interval)
                }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
    }
}

struct HeatmapScope: View {
    @Bindable var appState: PulseAppState
    var body: some View {
        Picker(L("热力图范围"), selection: $appState.rangeHeatmap) {
            Text(L("当前时段")).tag(true)
            Text(L("完整周历")).tag(false)
        }.labelsHidden().pickerStyle(.segmented).frame(width: Localization.isEnglish ? 196 : 152).controlSize(.small)
        .help(L("当前时段遵循全局起止时间。完整周历显示整日，保留工具、公司与项目条件。"))
    }
}

struct DayRequest: Equatable {
    let day: Date
    let scope: UsageSelection
    let start: Date
    let end: Date
    let filtered: Bool
    let updated: Date?
    @MainActor init(_ app: PulseAppState, _ date: Date) {
        day = date
        scope = app.currentSelection
        start = app.activeReport.startDate
        end = app.activeReport.endDate
        filtered = app.rangeHeatmap
        updated = app.lastUpdatedAt
    }
}

extension PulseAppState {
    func dayRange(_ date: Date) -> DateInterval? {
        guard let day = Calendar.current.dateInterval(of: .day, for: date) else { return nil }
        if !rangeHeatmap { return day }
        let lo = max(day.start, activeReport.startDate), hi = min(day.end, activeReport.endDate)
        return lo < hi ? DateInterval(start: lo, end: hi) : nil
    }

    func dayReport(_ date: Date) async throws -> AnalyticsReport? {
        guard let range = dayRange(date) else { return nil }
        return try await AnalyticsEngine(pricing: pricingEngine).buildReport(
            store: store, startDate: range.start, endDate: range.end, isHourly: true,
            projectGroups: projectGroups, subscriptions: [], projectSearchQuery: projectSearchQuery,
            projectID: selectedProject?.id, providerFilter: selectedProviderFilter, company: selectedCompany,
            currencyRatesFromUSD: exchangeRates)
    }
}

@MainActor @Observable final class DayDetailState {
    var report: AnalyticsReport?
    var loading = true
    var failed = false
}

struct DayInspector: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState
    @Bindable var state: DayDetailState

    var body: some View {
        let range = appState.dayRange(ui.inspectDate)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(TrendColumns.title(DateInterval(start: ui.inspectDate, duration: 1), scale: .day)).font(.title2.bold())
                    if let range {
                        Text(intervalLabel(range.start, range.end)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            .help(L("\(TimeZone.current.identifier) · 包含开始，不含结束"))
                    }
                }
                Spacer()
                HeatmapScope(appState: appState)
                if let range {
                    Button(L("查看会话")) {
                        ui.showDay = false
                        ui.openSessions()
                        appState.selectInterval(range)
                    }
                    .disabled((state.report?.eventCount ?? 0) == 0)
                }
                Button(L("完成")) { ui.showDay = false }.keyboardShortcut(.cancelAction)
            }
            if range == nil {
                ContentUnavailableView(L("日期在当前范围外"), systemImage: "calendar",
                    description: Text(L("切换至「完整周历」查看这一天，保留工具、公司和项目筛选。")))
            } else if state.loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let report = state.report, report.eventCount > 0 {
                DayUsage(appState: appState, ui: ui, report: report)
                Spacer(minLength: 0)
            } else {
                ContentUnavailableView(state.failed ? L("读取失败，请重新打开") : L("所选时段无记录"), systemImage: "calendar.badge.exclamationmark")
            }
        }
        .padding(18).frame(width: 860, height: 430)
        .task(id: DayRequest(appState, ui.inspectDate)) {
            state.loading = true
            state.failed = false
            state.report = nil
            do {
                let result = try await appState.dayReport(ui.inspectDate)
                guard !Task.isCancelled else { return }
                state.report = result
            } catch {
                guard !Task.isCancelled else { return }
                state.failed = true
            }
            state.loading = false
        }
    }
}

struct GatewayRows: View {
    let windows: [QuotaWindowSnapshot]
    let compact: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(windows) { w in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(w.windowText).fontWeight(.semibold)
                        Spacer()
                        if let limit = w.billingLimit {
                            Text((limit == 0 ? L("零预算") : format(limit)) + " Credit")
                        } else { Text("Credit") }
                    }
                    if let reset = w.resetsAt, reset <= Date() {
                        Text(L("周期已结束 · 等待刷新")).foregroundStyle(.secondary)
                    } else if let used = w.billingUsed {
                        HStack {
                            Text(L("已用 \(format(used))"))
                            if let left = w.creditsRemaining {
                                Text(L("剩余 \(format(left))"))
                            }
                            if let limit = w.billingLimit, used > limit {
                                Text(L("超出 \(format(used - limit))")).foregroundStyle(.orange)
                            }
                        }
                        if let percent = w.usedPercent {
                            ProgressView(value: percent, total: 100).tint(UsagePalette.progressTint(usedPercent: percent))
                        }
                    } else {
                        Text(w.windowId == "session" ? L("今日积分不可用") : L("逐日积分不完整 · 已用与剩余不可用"))
                            .foregroundStyle(.secondary)
                    }
                    if let reset = w.resetsAt {
                        Text(L("重置 \(Localization.stamp(reset)) · 本机 \(TimeZone.current.identifier)"))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if w.id != windows.last?.id { Divider() }
            }
        }.font(compact ? .caption : .callout).monospacedDigit()
    }
    private func format(_ n: Double) -> String {
        n > 0 && n < 0.001 ? "<0.001" : n.formatted(.number.precision(.fractionLength(0...3)))
    }
}
