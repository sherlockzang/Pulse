import AppKit
import PulseCore
import PulseMacServices
import SwiftUI
import UniformTypeIdentifiers

/// Date range controls, filters and helpers shared by the pages.
extension DashboardView {
    // MARK: - Shared Controls & Helpers

    var rangePresetPicker: some View {
        Picker(L("时段"), selection: Binding<TimeRangePreset?>(
            get: {
                let preset = appState.selectedRangePreset
                return (preset == .custom || preset == .hours24) ? nil : preset
            },
            set: { preset in
                guard let preset else { return }
                appState.selectedRangePreset = preset
                appState.selectedBucketId = nil
                Task { await appState.reloadReports(refreshData: false) }
            }
        )) {
            Text(L("今天")).tag(TimeRangePreset.today)
            Text(L("7天")).tag(TimeRangePreset.days7)
            Text(L("30天")).tag(TimeRangePreset.days30)
            Text(L("90天")).tag(TimeRangePreset.days90)
            Text(L("全部")).tag(TimeRangePreset.all)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
    }

    var customRangeToolbarButton: some View {
        let customInterval: DateInterval? = {
            if appState.selectedRangePreset == .custom, appState.customStartDate < appState.customEndDate {
                return DateInterval(start: appState.customStartDate, end: appState.customEndDate)
            }
            return appState.savedCustomInterval
        }()
        let isCustomActive = appState.selectedRangePreset == .custom
        let helpText: String = {
            if let interval = customInterval {
                return isCustomActive
                    ? L("当前自定义时段：\(intervalLabel(interval.start, interval.end)) · 点击编辑（右键可清除）")
                    : L("已保留自定义时段：\(intervalLabel(interval.start, interval.end)) · 点击切回（右键编辑或清除）")
            }
            return shortDateRangePillTitle + " · " + L("自定义日期与快捷区间")
        }()
        let accessibilityText: String = {
            if let interval = customInterval {
                return isCustomActive ? L("编辑自定义时段，\(intervalLabel(interval.start, interval.end))") : L("切回已保留自定义时段，\(intervalLabel(interval.start, interval.end))")
            }
            return L("选择自定义日期，\(shortDateRangePillTitle)")
        }()

        return Button {
            if !isCustomActive, appState.savedCustomInterval != nil {
                appState.selectSavedCustomInterval()
            } else {
                ui.prepareRange(appState)
                ui.showCustomRangePopover.toggle()
            }
        } label: {
            if isCustomActive, let interval = customInterval {
                HStack(spacing: 4) {
                    Image(systemName: "calendar")
                    Text(compactCustomSegmentTitle(for: interval))
                        .monospacedDigit()
                }
                .font(.callout.weight(isCustomActive ? .semibold : .regular))
                .foregroundStyle(isCustomActive ? Color.accentColor : Color.primary)
                .fixedSize()
            } else {
                Image(systemName: "calendar")
            }
        }
        .popover(isPresented: $ui.showCustomRangePopover, arrowEdge: .bottom) {
            customRangePopoverContent
        }
        .contextMenu {
            Button(L("编辑自定义时段…")) {
                ui.prepareRange(appState)
                ui.showCustomRangePopover = true
            }
            if appState.savedCustomInterval != nil {
                Button(L("清除已保留时段"), role: .destructive) {
                    appState.clearSavedCustomInterval()
                }
            }
        }
        .help(helpText)
        .accessibilityLabel(accessibilityText)
    }

    func compactCustomSegmentTitle(for interval: DateInterval) -> String {
        let cal = Calendar.current
        let fullDayStart = cal.startOfDay(for: interval.start) == interval.start
        let fullDayEnd = cal.startOfDay(for: interval.end) == interval.end
        let df = DateFormatter()
        let endInc = interval.end.addingTimeInterval(-1)
        let sameDay = cal.isDate(interval.start, inSameDayAs: max(interval.start, endInc))
        let currentYear = cal.component(.year, from: Date())
        let sameYearAsNow = cal.component(.year, from: interval.start) == currentYear
            && cal.component(.year, from: max(interval.start, endInc)) == currentYear
        if fullDayStart && fullDayEnd {
            df.dateFormat = sameYearAsNow ? "M/d" : Localization.isEnglish ? "M/d/yy" : "yy/M/d"
            return sameDay ? df.string(from: interval.start) : "\(df.string(from: interval.start))-\(df.string(from: endInc))"
        }
        if sameDay {
            df.dateFormat = "M/d"
            let tf = DateFormatter()
            tf.dateFormat = "HH:mm"
            let endClock = fullDayEnd ? "24:00" : tf.string(from: interval.end)
            return "\(df.string(from: interval.start)) \(tf.string(from: interval.start))-\(endClock)"
        }
        df.dateFormat = sameYearAsNow ? "M/d" : Localization.isEnglish ? "M/d/yy" : "yy/M/d"
        return "\(df.string(from: interval.start))-\(df.string(from: max(interval.start, endInc)))"
    }

    var customRangePopoverContent: some View {
        let now = Date()
        return VStack(alignment: .leading, spacing: 12) {
            RangeEditor(appState: appState, ui: ui) { ui.showCustomRangePopover = false }
            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text(L("快捷区间"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                GlassEffectContainer(spacing: 6) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 6)], spacing: 6) {
                        quickRangeChip("24h") {
                            appState.selectedRangePreset = .hours24
                            appState.selectedBucketId = nil
                            ui.showCustomRangePopover = false
                            Task { await appState.reloadReports(refreshData: false) }
                        }
                        quickRangeChip(L("本周")) {
                            let cal = Calendar.current
                            let today = cal.startOfDay(for: now)
                            let offset = (cal.component(.weekday, from: today) + 5) % 7
                            applyCustomRange(start: cal.date(byAdding: .day, value: -offset, to: today) ?? today, end: today)
                        }
                        quickRangeChip(L("本月")) {
                            let cal = Calendar.current
                            let today = cal.startOfDay(for: now)
                            let start = cal.date(from: cal.dateComponents([.year, .month], from: today)) ?? today
                            applyCustomRange(start: start, end: today)
                        }
                        quickRangeChip(L("上月")) {
                            let cal = Calendar.current
                            let today = cal.startOfDay(for: now)
                            let thisStart = cal.date(from: cal.dateComponents([.year, .month], from: today)) ?? today
                            let prevStart = cal.date(byAdding: .month, value: -1, to: thisStart) ?? today
                            let prevEnd = cal.date(byAdding: .day, value: -1, to: thisStart) ?? today
                            applyCustomRange(start: prevStart, end: prevEnd)
                        }
                        quickRangeChip(L("近 14 天")) {
                            let cal = Calendar.current
                            let today = cal.startOfDay(for: now)
                            applyCustomRange(start: cal.date(byAdding: .day, value: -13, to: today) ?? today, end: today)
                        }
                        quickRangeChip(L("近 90 天")) {
                            appState.selectedRangePreset = .days90
                            appState.selectedBucketId = nil
                            ui.showCustomRangePopover = false
                            Task { await appState.reloadReports(refreshData: false) }
                        }
                        quickRangeChip(L("今年")) {
                            let cal = Calendar.current
                            let today = cal.startOfDay(for: now)
                            let start = cal.date(from: DateComponents(year: cal.component(.year, from: today), month: 1, day: 1)) ?? today
                            applyCustomRange(start: start, end: today)
                        }
                    }
                }
            }
        }
        .padding()
        .frame(width: 400)
    }

    func quickRangeChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.glass)
            .controlSize(.small)
    }

    var shortDateRangePillTitle: String {
        if appState.selectedRangePreset == .custom { return L("自定义时段") }
        if appState.selectedRangePreset == .all { return L("全部记录") }
        if appState.selectedRangePreset == .hours24 { return L("过去 24 小时") }
        let range = PulseDateHelpers.dateRange(
            for: appState.selectedRangePreset,
            customStart: appState.customStartDate,
            customEnd: appState.customEndDate, exclusiveEnd: true
        )
        let df = Localization.dateFormatter(Calendar.current.isDate(range.start, equalTo: range.end.addingTimeInterval(-1), toGranularity: .year) ? L("M月d日") : "yy/M/d")
        let endInclusive = Calendar.current.date(byAdding: .day, value: -1, to: range.end) ?? range.end
        if Calendar.current.isDate(range.start, inSameDayAs: max(range.start, endInclusive)) {
            return df.string(from: range.start)
        }
        return "\(df.string(from: range.start)) — \(df.string(from: max(range.start, endInclusive)))"
    }

    var formattedRangeSubtitle: String {
        if appState.selectedRangePreset == .custom { return intervalLabel(appState.reportRange.start, appState.reportRange.end) }
        if appState.selectedRangePreset == .all { return appState.lifetimeStats.firstUsedDay.map { L("自 \($0) 起") } ?? L("全部记录") }
        if appState.selectedRangePreset == .hours24 { return L("过去 24 小时") }
        let range = PulseDateHelpers.dateRange(
            for: appState.selectedRangePreset,
            customStart: appState.customStartDate,
            customEnd: appState.customEndDate, exclusiveEnd: true
        )
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let endInclusive = Calendar.current.date(byAdding: .day, value: -1, to: range.end) ?? range.end
        if Calendar.current.isDate(range.start, inSameDayAs: endInclusive) { return df.string(from: range.start) }
        return "\(df.string(from: range.start)) — \(df.string(from: max(range.start, endInclusive)))"
    }

    func applyCustomRange(start: Date, end: Date) {
        let exclusiveEnd = Calendar.current.dateInterval(of: .day, for: end)?.end ?? end
        ui.showCustomRangePopover = false
        appState.saveAndSelectCustomInterval(DateInterval(start: start, end: exclusiveEnd))
    }

    var discoveredProjectPaths: [String] {
        var paths = Set<String>()
        for p in appState.activeReport.projects where !p.isUnclassified { paths.formUnion(p.paths) }
        for g in appState.projectGroups { paths.formUnion(g.paths) }
        return paths.sorted()
    }

    func serviceColor(_ status: UpstreamServiceHealth) -> Color {
        switch status {
        case .operational: PulseTheme.emerald
        case .degraded: PulseTheme.warmAmber
        case .outage: PulseTheme.coralRose
        case .maintenance: PulseTheme.sapphire
        case .unknown: PulseTheme.coolSlate
        }
    }

    func exportFile(_ format: ExportFormat) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "pulse-export-\(PulseDateHelpers.localDayString(from: Date())).\(format.rawValue)"
        panel.allowedContentTypes = format == .json ? [.json] : [.commaSeparatedText]
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                do {
                    let sessionIDs = ui.activePage == .sessions ? Set(filteredSessions.map(\.id)) : nil
                    try await appState.exportData(format: format, to: url, sessionIDs: sessionIDs)
                    ui.statusBanner = StatusNote(L("已导出至 \(url.lastPathComponent)"))
                } catch {
                    ui.statusBanner = StatusNote(L("导出失败 · \(error.localizedDescription)"), isProblem: true)
                }
            }
        }
    }
}
