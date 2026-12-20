import Combine
import PulseCore
import SwiftUI

extension CodexAccount {
    var tint: Color {
        switch color {
        case "mint": .mint
        case "violet", "purple": .purple
        case "blue": .blue
        case "green": .green
        case "orange", "amber": .orange
        case "rose", "pink": .pink
        case "red": .red
        case "teal": .teal
        default: [Color.indigo, .teal, .purple, .orange, .blue, .pink][(Int(shortID, radix: 16) ?? 0) % 6]
        }
    }

    var address: String { email ?? "账号标识 · \(shortID)" }
}

struct CodexAccountPicker: View {
    let appState: PulseAppState
    var compact = false

    var body: some View {
        let follows = appState.codexFollowsDesktop
        let selected = appState.menuCodexAccount.map { appState.codexName($0) } ?? "未登录"
        Menu {
            Button { appState.selectCodexAccount(nil) } label: {
                if follows { Label("自动跟随当前账号", systemImage: "checkmark") }
                else { Text("自动跟随当前账号") }
            }
            Section("固定菜单栏账号") {
                ForEach(appState.codexDirectory.accounts) { account in
                    let current = account.id == appState.activeCodexID
                    let title = appState.codexName(account) + (current ? " · 当前" : "")
                    Button { appState.selectCodexAccount(account.id) } label: {
                        if appState.preferences.codexMenuPin == account.id {
                            Label(title, systemImage: "checkmark")
                        } else { Text(title) }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: follows ? "arrow.triangle.2.circlepath" : "pin.fill")
                Text((follows ? "跟随 · " : "固定 · ") + selected)
                    .lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Color.accentColor.opacity(0.1), in: Capsule())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: compact ? 160 : 214, alignment: .trailing)
        .help("选择菜单栏显示的 Codex 账号，不会更改 Codex 登录")
        .accessibilityLabel("菜单栏账号")
        .accessibilityValue((follows ? "自动跟随 " : "固定 ") + selected)
    }
}

struct CodexAvatar: View {
    let account: CodexAccount
    let title: String
    var size: CGFloat = 24

    var body: some View {
        Text(String(title.prefix(1)).uppercased())
            .font(.system(size: size * 0.5, weight: .semibold, design: .rounded))
            .foregroundStyle(Color.primary)
            .frame(width: size, height: size)
            .background(account.tint.opacity(0.23), in: Circle())
            .overlay(Circle().strokeBorder(account.tint.opacity(0.55), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

struct CodexAccountName: View {
    let appState: PulseAppState
    let account: CodexAccount

    var body: some View {
        let current = account.id == appState.activeCodexID
        let pinned = account.id == appState.preferences.codexMenuPin
        HStack(spacing: 5) {
            Text(appState.codexName(account)).font(.callout.weight(.semibold))
                .lineLimit(1).truncationMode(.middle)
            if current {
                Text("当前").font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.accentColor).padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.12), in: Capsule()).fixedSize()
            }
            if pinned {
                Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Color.accentColor)
                    .accessibilityLabel("菜单栏已固定").help("菜单栏已固定")
            }
        }.help(account.address)
    }
}

@MainActor
private final class CodexRowUI: ObservableObject {
    @Published var draft = ""
    @Published var expanded = false
    @Published var hovered = false
    @Published var editing = false
}

struct CodexNoteEditor: View {
    let appState: PulseAppState
    let account: CodexAccount
    let finish: () -> Void
    @StateObject private var ui = CodexRowUI()
    @FocusState private var editing: Bool

    private func save() {
        appState.saveCodexNote(ui.draft, for: account.id)
        finish()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(account.address).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            TextField("账号备注，留空恢复「\(account.fallbackName)」", text: $ui.draft)
                .textFieldStyle(.roundedBorder).focused($editing).onSubmit(save)
                .onChange(of: ui.draft) { _, new in
                    if new.count > 32 { ui.draft = String(new.prefix(32)) }
                }
            HStack {
                Button("恢复原名") { ui.draft = "" }.buttonStyle(.link)
                Spacer()
                Button("取消", action: finish)
                Button("保存", action: save).buttonStyle(.borderedProminent)
            }.controlSize(.small)
        }
        .onAppear { ui.draft = appState.preferences.codexNotes[account.id] ?? ""; editing = true }
        .onExitCommand(perform: finish)
    }
}

struct CodexNoteButton: View {
    let appState: PulseAppState
    let account: CodexAccount
    @StateObject private var ui = CodexRowUI()

    var body: some View {
        Button { ui.editing.toggle() } label: {
            Image(systemName: "pencil").frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help("编辑账号备注").accessibilityLabel("编辑 \(appState.codexName(account)) 的备注")
        .popover(isPresented: $ui.editing) {
            CodexNoteEditor(appState: appState, account: account) { ui.editing = false }
                .padding(14).frame(width: 310)
        }
    }
}

struct CodexAccountSettings: View {
    let appState: PulseAppState
    var body: some View {
        if !appState.codexDirectory.accounts.isEmpty {
            LabeledContent("菜单栏显示") { CodexAccountPicker(appState: appState) }
            ForEach(appState.codexDirectory.accounts) { account in
                HStack(spacing: 9) {
                    CodexAvatar(account: account, title: appState.codexName(account), size: 27)
                    VStack(alignment: .leading, spacing: 2) {
                        CodexAccountName(appState: appState, account: account)
                        Text(account.address).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                    Spacer(minLength: 6)
                    CodexNoteButton(appState: appState, account: account)
                }.padding(.vertical, 2)
            }
            Text("自动跟随最近使用的 Codex 窗口。固定账号仅改变 Pulse 的显示。账号退出后自动隐藏，重新登录时恢复备注和固定设置。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// A single panel card keeps all accounts visible without duplicating the provider header.
struct CodexQuickAccounts: View {
    let appState: PulseAppState
    let expanded: Bool
    let toggleDetails: () -> Void

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 7) {
                Button(action: toggleDetails) {
                    HStack(spacing: 6) {
                        ProviderIconView(provider: .codex, size: 18, colored: true)
                        Text("Codex").font(.headline.weight(.semibold))
                        Text("\(appState.codexDirectory.accounts.count)")
                            .font(.caption.weight(.medium).monospacedDigit()).foregroundStyle(.secondary)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain).help("展开用量和快捷操作")
                Spacer(minLength: 0)
                CodexAccountPicker(appState: appState, compact: true)
            }
            .padding(.leading, 14).padding(.trailing, 40)
            .frame(height: 27).padding(.top, 6)

            ForEach(appState.codexDirectory.accounts) { account in
                if let state = appState.codexStates[account.id] {
                    CodexQuickRow(appState: appState, account: account, state: state)
                }
            }
        }
        .padding(.bottom, 7)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}

private struct CodexQuickRow: View {
    let appState: PulseAppState
    let account: CodexAccount
    let state: ProviderQuotaState
    @StateObject private var ui = CodexRowUI()

    private var selected: Bool { appState.menuCodexID == account.id }
    private var windows: [QuotaWindowSnapshot] { state.displayWindows.filter { $0.usedPercent != nil } }
    private var main: [QuotaWindowSnapshot] { windows.filter { $0.poolId == "codex" } }
    private var extra: [QuotaWindowSnapshot] { windows.filter { $0.poolId != "codex" } }

    var body: some View {
        VStack(spacing: 2) {
            Button {
                ui.expanded.toggle()
                if !ui.expanded { ui.editing = false }
            } label: {
                VStack(spacing: 1) {
                    HStack(spacing: 6) {
                        CodexAvatar(account: account, title: appState.codexName(account), size: 19)
                        CodexAccountName(appState: appState, account: account)
                        Spacer(minLength: 2)
                        if let plan = main.first?.planName {
                            Text(plan).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                                .lineLimit(1).layoutPriority(-1)
                        }
                        compactTicket
                        Image(systemName: ui.expanded ? "chevron.up" : "chevron.down")
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                    if !main.isEmpty {
                        QuotaGrid(windows: main, valueMode: appState.preferences.valueMode, appState: appState)
                    }
                    if state.requiresConfirmation(at: Date()) || main.isEmpty {
                        Label(state.health.errorMessage ?? (main.isEmpty ? "尚无额度记录" : "上次同步 · 等待更新"),
                              systemImage: "clock").font(.caption2).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.bottom, 6)
                    }
                }
                .frame(maxWidth: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(ui.expanded ? "收起账号详情" : "展开邮箱、到期明细和账号设置")
            if ui.expanded {
                if !extra.isEmpty {
                    QuotaGrid(windows: extra, valueMode: appState.preferences.valueMode, appState: appState)
                }
                if let billing = state.windows.first(where: { ($0.creditsRemaining ?? 0) > 0 || $0.billingUsed != nil }) {
                    BillingRow(window: billing, valueMode: appState.preferences.valueMode, currency: appState.preferences.currency,
                               exchangeRate: appState.exchangeRates[appState.preferences.currency])
                }
                VStack(alignment: .leading, spacing: 7) {
                    Divider()
                    if ui.editing {
                        CodexNoteEditor(appState: appState, account: account) { ui.editing = false }
                    } else {
                        Text(account.address).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        HStack(spacing: 10) {
                            Button("编辑备注") { ui.editing = true }
                            Button(appState.preferences.codexMenuPin == account.id ? "恢复自动跟随" : "固定到菜单栏") {
                                appState.selectCodexAccount(appState.preferences.codexMenuPin == account.id ? nil : account.id)
                            }
                            Spacer()
                            if let date = state.windows.first?.capturedAt {
                                Text(date, style: .time).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.link)
                    }
                    ForEach(main) { window in
                        if let reset = window.resetsAt {
                            HStack {
                                Text(window.windowLabel).foregroundStyle(.secondary)
                                Spacer()
                                Text("\(PulseDateHelpers.formatLocalClock(reset)) 重置").monospacedDigit()
                            }
                        }
                    }
                    ResetCardsRow(state: state, online: appState.preferences.codexOnlineOptIn, compact: true, expanded: true)
                }
                .font(.caption).padding(.horizontal, 10).padding(.bottom, 8)
            }
        }
        .background(selected ? account.tint.opacity(0.09) : Color.primary.opacity(ui.hovered ? 0.055 : 0.022),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(selected ? account.tint.opacity(0.48) : .clear, lineWidth: 1))
        .padding(.horizontal, 7)
        .onHover { ui.hovered = $0 }
    }

    private var compactTicket: some View {
        TimelineView(.periodic(from: .now, by: 60)) { clock in
            let cards = state.resetCardWindow?.activeResets(at: clock.date)
            let count = cards.map { "\($0.availableCount) 张" } ?? "—"
            HStack(spacing: 3) {
                Image(systemName: "ticket")
                Text("重置卡 \(count)")
                if let expiry = cards?.nextExpiration, let next = CompactCountdown.text(until: expiry, from: clock.date) {
                    Text("· \(next) 到期")
                        .foregroundStyle(expiry.timeIntervalSince(clock.date) < 86400 ? UsagePalette.warning : Color.secondary)
                }
            }
            .font(.caption2.weight(.medium).monospacedDigit()).foregroundStyle(.secondary)
            .lineLimit(1).fixedSize()
            .help("重置卡 \(count) · 点击账号查看到期明细")
        }
    }
}
