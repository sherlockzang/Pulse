import PulseCore
import SwiftUI

/// Calendar, the selected day, and the daily and weekly rhythm.
struct ActivityDetailView: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState

    var body: some View {
        let dayKey = Calendar.current.startOfDay(for: ui.inspectDate)
        VStack(alignment: .leading, spacing: 16) {
            calendarCard
            dayCard
            EqualCardPair {
                hoursCard
                weekdaysCard
            }
        }
        .task(id: DayRequest(appState, dayKey)) {
            ui.selectedHeatmapDay = appState.visibleDays.first { Calendar.current.isDate($0.date, inSameDayAs: dayKey) }
            let result = try? await appState.dayReport(dayKey)
            guard !Task.isCancelled else { return }
            ui.hourlyEventsReport = result
        }
    }

    private var calendarCard: some View {
        let days = appState.visibleDays
        let streak = PulseCalendarGrid.streak(days)
        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Text(L("每日用量")).font(.headline)
                    HeatmapScope(appState: appState)
                    Spacer()
                    Text(L("活跃 \(days.filter { $0.totalTokens > 0 }.count) 天 · 当前连续 \(streak.current) 天 · 最长 \(streak.longest) 天"))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                PulseCalendarGrid(cells: appState.calendarDays, selectedDay: $ui.selectedHeatmapDay, unitStyle: appState.preferences.tokenUnitStyle,
                                  weeks: 53, anchor: appState.heatmapAnchor, range: appState.heatmapRange,
                                  open: { ui.inspectDate = $0; ui.showDay = true }) { ui.inspectDate = $0 }
            }
            .padding(6)
        }
        .zIndex(1)
    }

    private var dayCard: some View {
        let isToday = Calendar.current.isDateInToday(ui.inspectDate)
        return GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    Text(TrendColumns.title(DateInterval(start: ui.inspectDate, duration: 1), scale: .day)).font(.headline).monospacedDigit()
                    Spacer()
                    Group {
                        Button(L("前一天"), systemImage: "chevron.left") { step(-1) }.labelStyle(.iconOnly).help(L("前一天"))
                        DatePicker(L("日期"), selection: $ui.inspectDate, in: ...Date(), displayedComponents: .date)
                            .labelsHidden().datePickerStyle(.compact)
                        Button(L("后一天"), systemImage: "chevron.right") { step(1) }.labelStyle(.iconOnly).disabled(isToday).help(L("后一天"))
                        Button(L("今天")) { ui.inspectDate = Calendar.current.startOfDay(for: Date()) }.disabled(isToday)
                    }
                    .controlSize(.small)
                }
                if let report = ui.hourlyEventsReport, report.eventCount > 0 {
                    DayUsage(appState: appState, ui: ui, report: report)
                } else {
                    let outside = appState.dayRange(ui.inspectDate) == nil
                    ContentUnavailableView {
                        Label(outside ? L("这一天不在当前时段内") : L("当日无记录"), systemImage: "calendar")
                    } description: {
                        Text(outside ? L("切换到「完整周历」可查看时段以外的日子。") : L("在上方日历中选择其他日期。"))
                    } actions: {
                        if outside { Button(L("查看完整周历")) { appState.rangeHeatmap = false } }
                    }
                    .frame(height: 180)
                }
            }
            .padding(6)
        }
    }

    private var hoursCard: some View {
        let report = appState.activeReport
        let columns = report.hourly24.enumerated().map { hour, tokens in
            ChartColumn(label: String(format: "%02d", hour), title: String(format: "%02d:00 – %02d:00", hour, hour + 1), values: [tokens],
                        recorded: tokens > 0, note: share(tokens))
        }
        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                cardTitle(L("一天中的分布"), report.circadianPeriods.max { $0.tokens < $1.tokens }.flatMap {
                    $0.tokens > 0 ? L("\($0.label)最多，占 \($0.share.formatted(.percent.precision(.fractionLength(0))))") : nil
                })
                HStack(spacing: 0) {
                    ForEach(report.circadianPeriods) { period in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(period.label).font(.caption).foregroundStyle(.secondary)
                            Text(period.share.formatted(.percent.precision(.fractionLength(1)))).font(.callout.weight(.semibold)).monospacedDigit()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(period.rangeText + " · " + L("\(period.tokens.formatted()) Token"))
                    }
                }
                StackedColumns(series: [ChartSeries(id: "hour", name: L("Token"), slot: 0)], columns: columns,
                               ticks: [[0, 12], [0, 6, 12, 18], Array(stride(from: 0, to: 24, by: 3))], unit: appState.preferences.tokenUnitStyle)
                    .frame(height: 170)
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var weekdaysCard: some View {
        let report = appState.activeReport
        let names = [L("周一"), L("周二"), L("周三"), L("周四"), L("周五"), L("周六"), L("周日")]
        let columns = report.weekday7.enumerated().map { i, tokens in
            ChartColumn(label: names[i], title: names[i], values: [tokens], recorded: tokens > 0, note: share(tokens))
        }
        let weekend = report.weekday7[5] + report.weekday7[6], total = report.cost.totalTokens
        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                cardTitle(L("一周中的分布"), report.weekday7.max().flatMap { top in
                    top > 0 ? report.weekday7.firstIndex(of: top).map { L("\(names[$0])最多") } : nil
                })
                HStack(spacing: 0) {
                    ForEach([(L("工作日"), total - weekend), (L("周末"), weekend)], id: \.0) { name, tokens in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).font(.caption).foregroundStyle(.secondary)
                            Text(total > 0 ? (Double(tokens) / Double(total)).formatted(.percent.precision(.fractionLength(1))) : "—")
                                .font(.callout.weight(.semibold)).monospacedDigit()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(L("\(tokens.formatted()) Token"))
                    }
                }
                StackedColumns(series: [ChartSeries(id: "day", name: L("Token"), slot: 0)], columns: columns, unit: appState.preferences.tokenUnitStyle)
                    .frame(height: 170)
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func cardTitle(_ title: String, _ finding: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline)
            Spacer()
            if let finding { Text(finding).font(.caption).foregroundStyle(.secondary) }
        }
        .help(L("按当前时段与筛选条件统计"))
    }

    private func share(_ tokens: Int64) -> String {
        let total = appState.activeReport.cost.totalTokens
        return total > 0 ? L("占所选时段的 \((Double(tokens) / Double(total)).formatted(.percent.precision(.fractionLength(1))))") : ""
    }

    private func step(_ days: Int) {
        let cal = Calendar.current, today = cal.startOfDay(for: Date())
        ui.inspectDate = min(today, cal.date(byAdding: .day, value: days, to: cal.startOfDay(for: ui.inspectDate)) ?? today)
    }
}

/// One day: totals, hours and the models behind them.
struct DayUsage: View {
    let appState: PulseAppState
    let ui: DashboardUIState
    let report: AnalyticsReport

    var body: some View {
        let currency = appState.preferences.currency
        let hours = TrendSeries(report: report, scale: .hour)
        let use = hours.summary(hours.axis.indices).use
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 28) {
                metric(L("Token"), report.cost.totalTokens.formatted())
                metric(L("API 估算"), report.cost.estimateLabel(currency: currency, rate: appState.exchangeRates[currency], includeAPI: false))
                metric(L("调用"), report.eventCount.formatted())
                metric(L("会话"), report.sessions.count.formatted())
                if let peak = hours.peak {
                    metric(L("最忙时段"), clock(peak.range.start) + " – " + clock(peak.range.end))
                }
                Spacer(minLength: 0)
            }
            HStack(alignment: .top, spacing: 22) {
                UsageTrend(appState: appState, ui: ui, report: report, height: 176, showsLegend: false, singleDay: true)
                    .frame(maxWidth: .infinity)
                    .zIndex(1)
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("模型构成")).font(.subheadline.weight(.semibold))
                    ModelUseRows(appState: appState, use: use, total: report.cost.totalTokens, limit: 5)
                }
                .frame(minWidth: 300, maxWidth: 380)
            }
        }
    }

    private func clock(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
        }
        .lineLimit(1)
    }
}
