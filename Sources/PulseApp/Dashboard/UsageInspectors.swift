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
    format.dateFormat = showOffset ? "yy/MM/dd HH:mm Z" : "yy/MM/dd HH:mm"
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
                if ending { Button("24:00 · 当日结束") { date = end } }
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
            Text("自定义时间范围").font(.headline)
            TimeEndpoint(title: "开始", date: $ui.draftStart)
            TimeEndpoint(title: "结束", date: $ui.draftEnd, ending: true)
            Text("\(TimeZone.current.identifier) · 包含开始，不含结束 · 每 30 分钟一段")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if !valid {
                    Text(ui.draftStart > Date() ? "开始时间不能晚于现在" : "结束须晚于开始").foregroundStyle(.orange)
                } else if appState.savedCustomInterval != nil {
                    Button("清除保留") {
                        appState.clearSavedCustomInterval()
                        close()
                    }
                    .buttonStyle(.link)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消", action: close).keyboardShortcut(.cancelAction)
                Button("应用") {
                    let interval = DateInterval(start: ui.draftStart, end: ui.draftEnd)
                    close()
                    appState.saveAndSelectCustomInterval(interval)
                }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
    }
}

struct SessionFilters: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState
    let count: Int
    var body: some View {
        let report = appState.activeReport
        HStack(spacing: 10) {
            Menu {
                Button("全部项目") { select(nil) }
                Divider()
                ForEach(report.projectOptions) { p in
                    Button(p.menuLabel) { select(p) }
                }
            } label: { Text(appState.selectedProject?.displayName ?? "全部项目").lineLimit(1) }
            .frame(maxWidth: 155)
            .help(appState.selectedProject?.menuLabel ?? "按项目或项目组筛选")
            Menu {
                Button("全部模型") { ui.sessionModel = nil }
                Divider()
                ForEach(Set(report.models.map(\.modelId)).sorted(), id: \.self) { model in
                    Button(model.isEmpty ? "未知模型" : model) { ui.sessionModel = model }
                }
            } label: { Text(ui.sessionModel ?? "全部模型").lineLimit(1) }
            .frame(maxWidth: 175)
            Button {
                ui.prepareRange(appState)
                ui.showCustomRangePopover = true
            } label: { Label("日期", systemImage: "calendar") }
            Spacer()
            Text("\(count) 个会话").monospacedDigit().foregroundStyle(.secondary)
            Button("清除全部") {
                ui.openSessions()
                ui.expandedCardKey = nil
                ui.projectLimit = 0
                ui.projectSort = "Token"
                appState.rangeHeatmap = true
                appState.clearDrilldown()
                appState.selectedProviderFilter = nil
                appState.selectedRangePreset = .days30
                Task { await appState.reloadReports(refreshData: false) }
            }
        }.controlSize(.small)
        HStack {
            Text(intervalLabel(report.startDate, report.endDate) + " · " + TimeZone.current.identifier + " · 不含结束")
            Spacer()
            Text("按模型匹配会话，保留会话内其他模型").help("项目与全局日期按事件筛选")
        }.font(.caption).foregroundStyle(.secondary)
    }

    private func select(_ p: ProjectChoice?) {
        appState.selectedProject = p
        appState.projectSearchQuery = ""
        Task { await appState.reloadReports(refreshData: false) }
    }
}

struct HeatmapScope: View {
    @Bindable var appState: PulseAppState
    var body: some View {
        Picker("热力图范围", selection: $appState.rangeHeatmap) {
            Text("当前时段").tag(true)
            Text("完整周历").tag(false)
        }.labelsHidden().pickerStyle(.segmented).frame(width: 152).controlSize(.small)
        .help("当前时段遵循全局起止时间。完整周历显示整日，保留工具、公司与项目条件。")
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

private struct ModelRows: View {
    let models: [String: Int64]
    let total: Int64
    var body: some View {
        let keys = models.keys.sorted {
            let a = models[$0] ?? 0, b = models[$1] ?? 0
            return a == b ? $0 < $1 : a > b
        }
        ScrollView {
            LazyVStack(spacing: 10) {
                ForEach(keys, id: \.self) { key in
                    let tokens = models[key] ?? 0
                    let fraction = total > 0 ? Double(tokens) / Double(total) : 0
                    HStack(spacing: 14) {
                        Text(key.isEmpty || key == "unknown" ? "模型未提供" : key)
                            .lineLimit(1).truncationMode(.middle).frame(width: 240, alignment: .leading).help(key)
                        ProgressView(value: fraction).tint(PulseTheme.oceanTeal)
                        Text(tokens.formatted()).monospacedDigit().frame(width: 132, alignment: .trailing)
                        Text(total > 0 ? fraction.formatted(.percent.precision(.fractionLength(1))) : "—")
                            .frame(width: 68, alignment: .trailing).monospacedDigit()
                    }
                }
            }.padding(.trailing, 12)
        }
    }
}

@MainActor @Observable final class DayDetailState {
    var report: AnalyticsReport?
    var loading = true
    var failed = false
}

@MainActor @Observable final class TrendDetailState {
    var editRange = false
    var scale: TrendScale = .day
    var series: TrendSeries?
    var page = 0
    var hover: Int?
    var pinned: Int?
}

struct DayInspector: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState
    @Bindable var state: DayDetailState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(PulseDateHelpers.localDayString(from: ui.inspectDate), systemImage: "calendar")
                    .font(.title2.bold())
                HeatmapScope(appState: appState)
                Spacer()
                Button("完成") { ui.showDay = false }.keyboardShortcut(.cancelAction)
            }
            if let range = appState.dayRange(ui.inspectDate) {
                Text(intervalLabel(range.start, range.end) + " · \(TimeZone.current.identifier) · 不含结束")
                    .font(.caption).foregroundStyle(.secondary)
                if state.loading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let report = state.report, report.eventCount > 0 {
                    HStack {
                        Text("\(report.cost.totalTokens.formatted()) Token").font(.title.bold())
                        Text("\(report.eventCount) 次调用 · \(report.sessions.count) 个会话").foregroundStyle(.secondary)
                        Spacer()
                        Button("查看会话 ↗") {
                            ui.showDay = false
                            ui.openSessions()
                            appState.selectInterval(range)
                        }.buttonStyle(.glassProminent)
                    }
                    UsageTrend(appState: appState, ui: ui, report: report, singleDay: true)
                    Divider()
                    Text("模型构成 · Token 及当日占比").font(.headline)
                    ModelRows(models: Dictionary(report.models.map { ($0.modelId, $0.totalTokens) }, uniquingKeysWith: +),
                              total: report.cost.totalTokens)
                } else {
                    ContentUnavailableView(state.failed ? "读取失败，请重新打开" : "所选时段无记录", systemImage: "calendar.badge.exclamationmark")
                }
            } else {
                ContentUnavailableView("日期在当前范围外", systemImage: "calendar",
                    description: Text("切换至「完整周历」查看这一天，保留工具、公司和项目筛选。"))
            }
        }.padding().frame(width: 778, height: 594)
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

struct TrendInspector: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState
    @Bindable var state: TrendDetailState
    private let size = 72

    var body: some View {
        let report = appState.activeReport
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("使用趋势", systemImage: "chart.bar.xaxis").font(.title2.bold())
                Spacer()
                Button {
                    ui.prepareRange(appState)
                    state.editRange = true
                } label: { Label("调整日期", systemImage: "calendar") }
                    .popover(isPresented: $state.editRange) {
                        RangeEditor(appState: appState, ui: ui) { state.editRange = false }
                            .padding().frame(width: 410)
                    }
                    .help("修改全局范围，同步更新总览、项目与会话")
                Picker("粒度", selection: $state.scale) {
                    ForEach(TrendScale.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 266)
                Button("完成") { ui.showTrend = false }.keyboardShortcut(.cancelAction)
            }
            Text(intervalLabel(report.startDate, report.endDate) + " · \(TimeZone.current.identifier) · 不含结束")
                .font(.caption).foregroundStyle(.secondary)
            if let series = state.series, !series.bins.isEmpty {
                GroupBox {
                    HStack(spacing: 18) {
                        metric("总 Token", series.total.formatted())
                        metric("API 估价", report.cost.estimateLabel(currency: appState.preferences.currency,
                            rate: appState.exchangeRates[appState.preferences.currency], includeAPI: false))
                        metric("会话", report.sessions.count.formatted())
                        metric("有用量的时段", "\(series.activeCount) / \(series.bins.count)")
                        if let peak = series.peak, let i = series.bins.firstIndex(where: { $0.id == peak.id }) {
                            Button {
                                state.page = i / size
                                state.pinned = i % size
                                state.hover = nil
                            } label: {
                                metric("峰值 ↗  " + label(peak), peak.sample.tokens.formatted())
                            }.buttonStyle(.plain).help("定位到峰值时段")
                        }
                        Spacer()
                        metric("调用", report.eventCount.formatted())
                    }
                    .padding(4)
                }
                if let peak = series.peak, series.total > 0 {
                    let share = Double(peak.sample.tokens) / Double(series.total)
                    let average = series.total / Int64(max(1, series.activeCount))
                    Text("峰值占总量 \(share.formatted(.percent.precision(.fractionLength(1))))，每个有用量的时段平均 \(average.formatted()) Token。")
                        .font(.callout.weight(.medium))
                }
                plot(series)
            } else if state.series == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("当前筛选无记录", systemImage: "chart.bar")
            }
        }.padding().frame(width: 852, height: 624)
        .onAppear { state.editRange = false; state.scale = report.isHourly ? .halfHour : .day }
        .task(id: TrendRequest(scale: state.scale, report: report)) {
            state.series = nil
            let selected = state.scale
            let result = await Task.detached(priority: .userInitiated) {
                TrendSeries(report: report, scale: selected)
            }.value
            guard !Task.isCancelled else { return }
            state.page = max(0, result.bins.count - 1) / size
            state.hover = nil
            state.pinned = nil
            state.series = result
        }
    }
    private struct TrendRequest: Equatable {
        let scale: TrendScale
        let report: AnalyticsReport
    }
    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        }
    }
    private func label(_ bin: TrendBin) -> String {
        let f = DateFormatter()
        f.dateFormat = state.scale == .month ? "yyyy-MM" : state.scale == .day ? "MM-dd" : "MM/dd HH:mm"
        return f.string(from: bin.id)
    }
    @ViewBuilder private func plot(_ series: TrendSeries) -> some View {
        let bins = Array(series.bins.dropFirst(state.page * size).prefix(size))
        let lastPage = (series.bins.count - 1) / size
        let index = state.pinned ?? state.hover ?? (bins.count - 1)
        HStack {
            Text(state.pinned == nil ? "仅显示有记录的时段 · 悬停查看，点击固定 · 空缺不计为零" : "已固定时段 · 点击其他柱形切换，重复点击取消").foregroundStyle(.secondary)
            Spacer()
            if lastPage > 0 {
                Button("上一页") { state.page -= 1; state.hover = nil; state.pinned = nil }.disabled(state.page == 0)
                Text("\(state.page + 1) / \(lastPage + 1)").monospacedDigit()
                Button("下一页") { state.page += 1; state.hover = nil; state.pinned = nil }.disabled(state.page >= lastPage)
            }
        }.font(.caption).controlSize(.small)
        PulseBars(labels: bins.map(label), values: bins.map { [$0.sample.tokens] },
                  palette: [PulseTheme.oceanTeal], unit: appState.preferences.tokenUnitStyle,
                  detailKeys: bins.map { intervalLabel($0.range.start, $0.range.end) },
                  pinned: state.pinned, pickAction: "固定或取消固定时段",
                  onHighlight: { state.hover = $0 }, onPick: { state.pinned = state.pinned == $0 ? nil : $0 })
            .frame(height: 174)
        Divider()
        if bins.indices.contains(index) {
            let bin = bins[index]
            let sample = bin.sample
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(intervalLabel(bin.range.start, bin.range.end)).font(.headline)
                    Text("\(sample.tokens.formatted()) Token · \(sample.count) 次调用 · \(sample.sessions.count) 个会话 · \(cost(sample))")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if state.pinned != nil { Button("取消固定") { state.pinned = nil } }
                if state.scale != .halfHour {
                    Button(state.scale == .month ? "按日展开" : "按半小时展开") {
                        state.scale = state.scale == .month ? .day : .halfHour
                        appState.selectInterval(bin.range)
                    }.help("将所选时段设为全局范围，按更细粒度查看")
                }
                Button("查看时段会话 ↗") {
                    ui.showTrend = false
                    ui.openSessions()
                    appState.selectInterval(bin.range)
                }.buttonStyle(.glassProminent)
            }
            ModelRows(models: sample.models, total: sample.tokens)
        }
    }
    private func cost(_ sample: TrendSample) -> String {
        guard sample.pricedCount > 0 else { return "无可用单价" }
        let currency = appState.preferences.currency
        let value = PulseDateHelpers.formatCurrency(sample.estimate, currency: currency, rateFromUSD: appState.exchangeRates[currency])
        return (sample.pricedCount == sample.count ? "API 估价 " : "部分已定价 ≥ ") + value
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
                        Text(w.windowLabel).fontWeight(.semibold)
                        Spacer()
                        if let limit = w.billingLimit {
                            Text((limit == 0 ? "零预算" : format(limit)) + " Credit")
                        } else { Text("Credit") }
                    }
                    if let reset = w.resetsAt, reset <= Date() {
                        Text("周期已结束 · 等待刷新").foregroundStyle(.secondary)
                    } else if let used = w.billingUsed {
                        HStack {
                            Text("已用 " + format(used))
                            if let left = w.creditsRemaining {
                                Text("剩余 " + format(left))
                            }
                            if let limit = w.billingLimit, used > limit {
                                Text("超出 " + format(used - limit)).foregroundStyle(.orange)
                            }
                        }
                        if let percent = w.usedPercent {
                            ProgressView(value: percent, total: 100).tint(UsagePalette.progressTint(usedPercent: percent))
                        }
                    } else {
                        Text(w.windowId == "session" ? "今日积分不可用" : "逐日积分不完整 · 已用与剩余不可用")
                            .foregroundStyle(.secondary)
                    }
                    if let reset = w.resetsAt {
                        Text("重置 \(reset.formatted(date: .numeric, time: .shortened)) · 本机 \(TimeZone.current.identifier)")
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
