import PulseCore
import SwiftUI

/// A short result of something the user just did. Successes go away by themselves; problems stay until dismissed.
struct StatusNote: Equatable, ExpressibleByStringInterpolation {
    let text: String
    var isProblem = false

    init(stringLiteral value: String) { text = value }
    init(_ text: String, isProblem: Bool = false) {
        self.text = text
        self.isProblem = isProblem
    }
}

/// Something that makes the numbers on screen incomplete or out of date.
struct DataNotice: Equatable, Identifiable {
    let id: String
    let text: String
}

struct DashboardNotices: View {
    let appState: PulseAppState
    @Bindable var ui: DashboardUIState

    var body: some View {
        ForEach(appState.dataNotices) { notice in
            row(notice.text, symbol: "exclamationmark.triangle.fill", tint: PulseTheme.warmAmber) {
                appState.dismissNotice(notice)
            }
        }
        if let note = ui.statusBanner {
            row(note.text, symbol: note.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                tint: note.isProblem ? PulseTheme.warmAmber : PulseTheme.emerald) {
                ui.statusBanner = nil
            }
            .task(id: note) {
                guard !note.isProblem, (try? await Task.sleep(for: .seconds(5))) != nil else { return }
                ui.statusBanner = nil
            }
        }
    }

    private func row(_ text: String, symbol: String, tint: Color, dismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(L("关闭提示"), systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}

/// An amount in a table. Missing prices stand out, because they are something the user can fix.
struct EstimateLabel: View {
    let text: String

    var body: some View {
        if text == EstimateText.unpriced {
            Text(text).font(.caption2.weight(.semibold)).foregroundStyle(PulseTheme.warmAmber)
                .help(L("没有这个模型的价格。可在设置的「模型价格」中补充。"))
        } else {
            Text(text).font(.caption.monospacedDigit()).lineLimit(1)
        }
    }
}
