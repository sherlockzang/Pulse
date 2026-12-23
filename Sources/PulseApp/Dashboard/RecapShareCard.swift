import AppKit
import CoreTransferable
import PulseCore
import SwiftUI
import UniformTypeIdentifiers

/// Preview and options for the picture. It is drawn on this Mac and leaves it only if the user sends it somewhere.
struct RecapShareSheet: View {
    let appState: PulseAppState
    @Bindable var state: RecapState
    let recap: UsageRecap
    @Environment(\.dismiss) private var dismiss
    private let _notice = State<String?>(initialValue: nil)

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            card.scaleEffect(0.8).frame(width: RecapCard.size.width * 0.8, height: RecapCard.size.height * 0.8)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator, lineWidth: 0.5))
            VStack(alignment: .leading, spacing: 14) {
                Text(L("分享卡片")).font(.title3.weight(.semibold))
                Picker(L("外观"), selection: $state.cardIsDark) {
                    Text(L("浅色")).tag(false)
                    Text(L("深色")).tag(true)
                }
                .pickerStyle(.segmented)
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(L("显示估算费用"), isOn: $state.cardShowsCost)
                    Toggle(L("显示项目名称"), isOn: $state.cardShowsProjects).disabled(recap.projects.isEmpty)
                }
                TextField(L("署名（可选）"), text: $state.cardSignature).textFieldStyle(.roundedBorder)
                Text(L("图片只在这台 Mac 上生成。默认不包含账号、项目名称和会话内容。"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if let notice = _notice.wrappedValue { Text(notice).font(.callout).foregroundStyle(.secondary) }
                HStack {
                    Button(L("拷贝"), systemImage: "doc.on.doc", action: copy)
                    ShareLink(item: RecapPicture(png: png), preview: SharePreview(title)) { Label(L("分享…"), systemImage: "square.and.arrow.up") }
                }
                HStack {
                    Button(L("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(L("存储图片…"), action: save).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
            .frame(width: 250, height: RecapCard.size.height * 0.8)
        }
        .padding(24)
    }

    private var title: String { "Pulse \(RecapText.name(recap.period, recap.interval))" }

    private var card: RecapCard {
        let currency = appState.preferences.currency
        return RecapCard(recap: recap, isDark: state.cardIsDark, showsCost: state.cardShowsCost, showsProjects: state.cardShowsProjects,
                         signature: String(state.cardSignature.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)),
                         unit: appState.preferences.tokenUnitStyle, currency: currency, rate: appState.exchangeRates[currency])
    }

    private var png: @MainActor @Sendable () -> Data? {
        let card = card
        return { card.png() }
    }

    private func copy() {
        guard let data = card.png() else { _notice.wrappedValue = L("未能生成图片"); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(data, forType: .png)
        _notice.wrappedValue = L("已拷贝")
    }

    private func save() {
        guard let data = card.png() else { _notice.wrappedValue = L("未能生成图片"); return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "pulse-\(recap.period.rawValue)-\(PulseDateHelpers.localDayString(from: recap.interval.start)).png"
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            _notice.wrappedValue = L("已存储到 \(url.lastPathComponent)")
        } catch {
            _notice.wrappedValue = L("未能存储：\(error.localizedDescription)")
        }
    }
}

/// Draws the picture only when the receiving app asks for it.
private struct RecapPicture: Transferable {
    let png: @MainActor @Sendable () -> Data?

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { picture in
            guard let data = await picture.png() else { throw CocoaError(.fileWriteUnknown) }
            return data
        }
    }
}

/// The picture itself: 1080 × 1350 pixels, with fixed colours so that it looks the same wherever it is opened.
struct RecapCard: View {
    static let size = CGSize(width: 540, height: 675)

    let recap: UsageRecap
    let isDark: Bool
    let showsCost: Bool
    let showsProjects: Bool
    let signature: String
    let unit: TokenUnitStyle
    let currency: CurrencyCode
    let rate: Double?

    @MainActor func png() -> Data? {
        let renderer = ImageRenderer(content: self)
        renderer.scale = 2
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    private var ground: Color { isDark ? Color(red: 0.09, green: 0.10, blue: 0.12) : Color(red: 0.98, green: 0.98, blue: 0.97) }
    private var ink: Color { isDark ? Color(white: 0.96) : Color(red: 0.10, green: 0.11, blue: 0.13) }
    private var quiet: Color { ink.opacity(0.62) }
    private var faint: Color { ink.opacity(0.10) }
    private var accent: Color { isDark ? Color(red: 0.20, green: 0.55, blue: 0.93) : Color(red: 0.15, green: 0.49, blue: 0.88) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Pulse").font(.system(size: 17, weight: .semibold, design: .rounded))
                Spacer()
                Text(recap.period.title).font(.system(size: 14, weight: .medium)).foregroundStyle(quiet)
            }
            Text(RecapText.name(recap.period, recap.interval)).font(.system(size: 24, weight: .semibold)).padding(.top, 20)

            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(PulseDateHelpers.formatCompactTokens(recap.use.tokens, unitStyle: unit))
                    .font(.system(size: 62, weight: .bold, design: .rounded)).foregroundStyle(accent).lineLimit(1).minimumScaleFactor(0.5)
                Text(L("Token")).font(.system(size: 19, weight: .medium)).foregroundStyle(quiet)
                Spacer(minLength: 8)
                if showsCost {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(recap.use.costLabel(currency: currency, rate: rate)).font(.system(size: 21, weight: .semibold, design: .rounded)).lineLimit(1)
                        Text(L("按公开价格估算")).font(.system(size: 11)).foregroundStyle(quiet)
                    }
                    .fixedSize()
                }
            }
            .padding(.top, 2)

            bars.frame(height: 92).padding(.top, 14)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 14) {
                let facts = Array(RecapText.facts(recap, unit: unit, currency: currency, rate: rate, withCost: false).prefix(6))
                ForEach(Array(stride(from: 0, to: facts.count, by: 3)), id: \.self) { start in
                    GridRow {
                        ForEach(facts[start..<min(start + 3, facts.count)], id: \.title) { fact in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(fact.title).font(.system(size: 11.5)).foregroundStyle(quiet)
                                Text(fact.value).font(.system(size: 16, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .padding(.top, 20)

            Rectangle().fill(faint).frame(height: 1).padding(.vertical, 18)

            HStack(alignment: .top, spacing: 28) {
                ranking(L("常用模型"), recap.models) { TrendColumns.name($0) }
                if showsProjects, !recap.projects.isEmpty {
                    ranking(L("主要项目"), recap.projects) { $0 }
                } else {
                    ranking(L("常用工具"), recap.tools) { $0 }
                }
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom) {
                Text(footnote).font(.system(size: 11)).foregroundStyle(quiet).lineLimit(2)
                Spacer()
                if !signature.isEmpty { Text(signature).font(.system(size: 13, weight: .medium)).lineLimit(1) }
            }
        }
        .monospacedDigit()
        .foregroundStyle(ink)
        .padding(34)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(ground)
        .environment(\.colorScheme, isDark ? .dark : .light)
    }

    private var footnote: String {
        let range = RecapText.days(recap.covered)
        return recap.startsLate || recap.isInProgress ? L("记录覆盖 \(range)") : L("根据本机记录统计")
    }

    private var bars: some View {
        let highest = Double(max(1, recap.bars.compactMap(\.tokens).max() ?? 1))
        let gap: CGFloat = recap.period == .month ? 3 : 8
        return GeometryReader { geo in
            HStack(alignment: .bottom, spacing: gap) {
                ForEach(recap.bars) { bar in
                    VStack(spacing: 5) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 2.5)
                            .fill(bar.tokens ?? 0 > 0 ? accent : faint)
                            .frame(height: max(2, (geo.size.height - 20) * Double(bar.tokens ?? 0) / highest))
                        Text(label(bar)).font(.system(size: 10)).foregroundStyle(quiet).fixedSize().frame(height: 13)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func label(_ bar: UsageRecap.Bar) -> String {
        guard recap.period == .month else { return RecapText.barLabel(bar, recap.period) }
        let day = Calendar.current.component(.day, from: bar.range.start)
        return day == 1 || day % 7 == 1 ? "\(day)" : " "
    }

    private func ranking(_ title: String, _ list: [UsageRecap.Ranked], name: @escaping (String) -> String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.system(size: 11.5)).foregroundStyle(quiet)
            ForEach(list.prefix(4)) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(name(item.name)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 6)
                        Text(item.share.formatted(.percent.precision(.fractionLength(0)))).foregroundStyle(quiet)
                    }
                    .font(.system(size: 14, weight: .medium))
                    ShareBar(share: item.share, color: accent, track: faint)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
