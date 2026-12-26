import Foundation
import Testing
@testable import PulseCore

@Suite("Localization Tests")
struct LocalizationTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private let english = Translations(.english)

    @Test("Every Chinese text in the source code has an English version that takes the same values")
    func englishIsComplete() throws {
        // Not shown to people, or the same in both languages.
        let untranslated: Set<String> = ["语言 / Language", "简体中文", "%@月", "%@年", "。", "%@%.2f亿", "%@%.1f万", "%@%@亿", "%@%@万",
                                         " 在线额度：", "状态栏 hook", "预计可用至重置"]
        var missing: [String] = [], mismatched: [String] = [], found = 0
        let files = try #require(FileManager.default.enumerator(at: Self.root.appendingPathComponent("Sources"), includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            for key in Self.chineseTexts(in: try String(contentsOf: file, encoding: .utf8)) where !untranslated.contains(key) {
                found += 1
                guard let text = english.table[key] else {
                    missing.append("\(file.lastPathComponent): \(key)")
                    continue
                }
                if !Self.takesSameValues(key, text) { mismatched.append(key) }
            }
        }
        #expect(found > 1_000)
        #expect(missing == [])
        #expect(mismatched == [])
        #expect(english.table.values.allSatisfy { !$0.contains("。") && !$0.contains("，") && !$0.isEmpty })
    }

    @Test("Values go into numbered places, and counts pick singular or plural")
    func filling() {
        #expect(Translations.fill("%@ {1|call|calls} · %@ {2|model|models}", ["1", "3"]) == "1 call · 3 models")
        #expect(Translations.fill("Only %2$@ of %1$@", ["9M", "2%"]) == "Only 2% of 9M")
        #expect(Translations.fill("Used %2$@% in %1$@ min", ["45", "3.2"]) == "Used 3.2% in 45 min")
        #expect(Translations.fill("%@ 天", ["%@"]) == "%@ 天")
        #expect(Translations.fill("{x} 100%", ["1"]) == "{x} 100%")
        #expect(english.text("没有这句话 %@", ["7"]) == "没有这句话 7")
    }

    @Test("Stored Chinese text is shown in English, including inserted values and joined sentences")
    func storedText() {
        #expect(english.display("5 小时会话") == "5-hour session")
        #expect(english.display("Claude 登录已过期或无权限（HTTP 401），请重新登录 Claude Code")
            == "The Claude sign-in has expired or lacks permission (HTTP 401). Sign in to Claude Code again.")
        // Notes joined from sentences, some of which belong together.
        let start = "本地日志 12 个，本次更新 1 个（解析 40 条）。"
        let end = "本地统计仅用于用量与估算费用，不代表订阅额度。"
        let startText = "12 local logs, 1 updated this time (40 parsed)."
        let endText = "Local statistics cover usage and estimated cost only, not subscription quotas."
        #expect(english.display(start + end) == startText + " " + endText)
        #expect(english.display(start + end + " 在线额度：在线额度已更新。") == startText + " " + endText + " Online quota: Online quota updated.")
        #expect(english.display("3 小时前 的记录，非实时。未找到 Claude Code CLI 登录。桌面版会话日志不含订阅额度，可在设置中启用额度缓存或登录 CLI。" + end)
            == "Recorded 3h ago, not live. No Claude Code CLI sign-in found. Desktop session logs have no subscription quota. "
            + "Turn on the quota cache in Settings, or sign in to the CLI. " + endText)
        #expect(english.display("已同步 1/2 个账号。暂时无法连接 Codex") == "1 of 2 accounts synced. Codex cannot be reached at the moment")
        #expect(english.display("已同步 3/3 个账号。已扫描 718 个会话文件，本次增量更新 0 个。")
            == "3 of 3 accounts synced. 718 session files scanned, 0 updated this time.")
        #expect(english.display("Claude 官方额度 + 本地日志 · 12:00") == "Official Claude quota + Local logs · 12:00")
        #expect(english.display("本地日志 7 个 · Claude Desktop 会话 7 个，本次更新 1 个（解析 8 条）。")
            == "7 local logs · 7 Claude Desktop sessions, 1 updated this time (8 parsed).")
        #expect(english.display("周预算 · 手动") == "Weekly budget · Manual")
        #expect(english.display("赠送 1.50 · 充值 20.00") == "Granted 1.50 · Topped up 20.00")
        #expect(english.display("Gemini 5h") == "Gemini 5h")
        #expect(english.display("我的备注") == "我的备注")
        #expect(Translations(.chinese).display("5 小时会话") == "5 小时会话")
    }

    @Test("Existing installations stay Chinese, new ones follow the system, unknown values fall back")
    func savedLanguage() throws {
        let name = "com.pulse.tests.language"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(AppLanguage.saved(in: defaults, hasEarlierData: true) == .chinese)
        #expect(AppLanguage.saved(in: defaults, hasEarlierData: false) == .system)
        defaults.set("en", forKey: "display.language")
        #expect(AppLanguage.saved(in: defaults, hasEarlierData: true) == .english)
        defaults.set("tlh", forKey: "display.language")
        #expect(AppLanguage.saved(in: defaults, hasEarlierData: true) == .system)

        #expect(AppLanguage.system.resolved(preferred: ["zh-Hant-TW", "en"]) == .chinese)
        #expect(AppLanguage.system.resolved(preferred: ["de-DE"]) == .english)
        #expect(AppLanguage.system.resolved(preferred: []) == .english)
        #expect(AppLanguage.english.resolved(preferred: ["zh-Hans"]) == .english)
    }

    // MARK: Reading the source code

    private static func takesSameValues(_ key: String, _ text: String) -> Bool {
        let formats = /%(?:\.\d+f|0?\d*d|%)/
        func values(_ text: String) -> Int {
            text.components(separatedBy: "%@").count - 1 + Set(text.matches(of: /%\d\$@/).map { String($0.0) }).count
        }
        func rest(_ text: String) -> [String] {
            text.replacing(/%(\d\$)?@/, with: "").matches(of: formats).map { String($0.0) }.sorted()
        }
        // A plain period name reads better in English without the word for usage.
        return values(key) == values(text) && rest(key) == rest(text)
    }

    /// The Chinese string literals of a Swift file, with inserted values written as %@.
    private static func chineseTexts(in source: String) -> [String] {
        var reader = Reader(Array(source))
        reader.readCode(untilParenthesis: false)
        return reader.texts.filter { $0.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) || $0.value == 0xFF1A || $0.value == 0x3002 } }
    }

    private struct Reader {
        let source: [Character]
        var position = 0
        var texts: [String] = []

        init(_ source: [Character]) { self.source = source }

        private func has(_ text: String) -> Bool {
            position + text.count <= source.count && source[position..<position + text.count].elementsEqual(text)
        }

        mutating func readCode(untilParenthesis: Bool) {
            var depth = 0
            while position < source.count {
                if has("//") {
                    while position < source.count, source[position] != "\n" { position += 1 }
                } else if has("/*") {
                    while position < source.count, !has("*/") { position += 1 }
                } else if has("#\"") {
                    position += 2
                    while position < source.count, !has("\"#") { position += 1 }
                    position += 2
                } else if source[position] == "\"" {
                    readText()
                } else {
                    if source[position] == "(" { depth += 1 }
                    if source[position] == ")" {
                        if untilParenthesis, depth == 0 { return }
                        depth -= 1
                    }
                    position += 1
                }
            }
        }

        private mutating func readText() {
            let quote = has("\"\"\"") ? "\"\"\"" : "\""
            position += quote.count
            var text = ""
            while position < source.count, !has(quote) {
                if has("\\(") {
                    position += 2
                    readCode(untilParenthesis: true)
                    position += 1
                    text += "%@"
                } else if source[position] == "\\" {
                    text.append(source[position + 1] == "n" ? "\n" : source[position + 1])
                    position += 2
                } else {
                    text.append(source[position])
                    position += 1
                }
            }
            position += quote.count
            if quote.count == 3 {
                var lines = text.components(separatedBy: "\n")
                let indent = lines.last?.count ?? 0
                lines = lines.dropFirst().dropLast().map { String($0.dropFirst(indent)) }
                text = lines.joined(separator: "\n")
            }
            texts.append(text)
        }
    }
}
