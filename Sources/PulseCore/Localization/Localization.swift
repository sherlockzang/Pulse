import Foundation
import Synchronization

// Chinese is the source language. A key is the Chinese text itself, with each inserted value written as %@.
// Translations live in Resources/Localization/<language>.lproj/Localizable.strings. See Docs/16-Localization.md.

public enum AppLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case chinese = "zh-Hans"
    case english = "en"

    public var id: String { rawValue }

    /// Languages are listed under their own names, so that everyone can find theirs.
    public var label: String {
        switch self {
        case .system: L("跟随系统")
        case .chinese: "简体中文"
        case .english: "English"
        }
    }

    /// The language the interface really uses. Systems in any other language get English.
    public func resolved(preferred: [String] = Locale.preferredLanguages) -> AppLanguage {
        guard self == .system else { return self }
        return preferred.first?.lowercased().hasPrefix("zh") == true ? .chinese : .english
    }
}

extension AppLanguage {
    private static let key = "display.language"
    /// macOS reads this to pick the language of system menus and panels. It takes effect at the next launch.
    private static let systemKey = "AppleLanguages"

    /// The saved choice. Pulse used to be in Chinese only, so an existing installation stays Chinese until the user
    /// changes it, and a new one follows the system. A value from a newer version falls back to following the system.
    public static func saved(in defaults: UserDefaults, hasEarlierData: Bool) -> AppLanguage {
        guard let raw = defaults.string(forKey: key) else { return hasEarlierData ? .chinese : .system }
        return AppLanguage(rawValue: raw) ?? .system
    }

    /// Saves the choice and switches the text of the running app.
    public func apply(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.key)
        if self != .system {
            defaults.set([rawValue], forKey: Self.systemKey)
        } else if let set = defaults.stringArray(forKey: Self.systemKey), [[Self.chinese.rawValue], [Self.english.rawValue]].contains(set) {
            defaults.removeObject(forKey: Self.systemKey)
        }
        Localization.select(self, preferred: defaults.stringArray(forKey: Self.systemKey) ?? Locale.preferredLanguages)
    }
}

public enum Localization {
    private static let state = Mutex(Translations(.chinese))
    private static var current: Translations { state.withLock { $0 } }

    public static var language: AppLanguage { current.language }
    public static var isEnglish: Bool { language == .english }
    public static var locale: Locale { Locale(identifier: isEnglish ? "en_US" : "zh_Hans_CN") }

    public static func select(_ choice: AppLanguage, preferred: [String] = Locale.preferredLanguages) {
        let language = choice.resolved(preferred: preferred)
        guard language != self.language else { return }
        let made = Translations(language)
        state.withLock { $0 = made }
    }

    /// The text for a key in the current language. A missing translation shows the Chinese text instead of nothing.
    public static func text(_ key: String, _ arguments: [String] = []) -> String {
        current.text(key, arguments)
    }

    /// "3月" or "Mar", for chart axes.
    public static func month(_ number: Int) -> String {
        isEnglish ? englishMonths[(number + 11) % 12] : "\(number)月"
    }
    private static let englishMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "2026年" or "2026".
    public static func year(_ number: Int) -> String { isEnglish ? "\(number)" : "\(number)年" }

    /// A formatter whose pattern is itself a translated text, such as "M月d日" and "MMM d".
    public static func dateFormatter(_ pattern: String, calendar: Calendar = .current) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter
    }

    /// The full date and time, for tooltips.
    public static func stamp(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .numeric, time: .standard, locale: locale))
    }

    /// Text that was written to the database or produced by a background refresh. It is always stored in Chinese,
    /// so that old records and other platforms agree, and turned into the current language when shown.
    public static func display(_ stored: String) -> String { current.display(stored) }
}

/// The texts of one language.
final class Translations: Sendable {
    let language: AppLanguage
    let table: [String: String]
    private struct Cache {
        var templates: [Template]?
        var shown: [String: String] = [:]
    }
    private let cache = Mutex(Cache())

    init(_ language: AppLanguage) {
        self.language = language
        table = language == .chinese ? [:] : Self.loadTable(language)
    }

    func text(_ key: String, _ arguments: [String] = []) -> String {
        Self.fill(table[key] ?? key, arguments)
    }

    // MARK: Stored text

    func display(_ stored: String) -> String {
        guard language != .chinese else { return stored }
        if let known = table[stored] ?? cache.withLock({ $0.shown[stored] }) { return known }
        guard stored.unicodeScalars.contains(where: Self.isChinese) else { return stored }
        let made = translate(stored, depth: 0)
        cache.withLock {
            if $0.shown.count > 200 { $0.shown.removeAll() }
            $0.shown[stored] = made
        }
        return made
    }

    private struct Template: Sendable {
        let key: String
        /// The fixed parts around the inserted values.
        let parts: [String]
        let weight: Int
        let stops: Int

        init?(_ key: String) {
            let parts = key.components(separatedBy: "%@")
            let weight = parts.reduce(0) { $0 + $1.count }
            guard parts.count > 1, parts.contains(where: { $0.unicodeScalars.contains { $0.value > 0x2FFF } }) else { return nil }
            self.key = key
            self.parts = parts
            self.weight = weight
            stops = key.count { $0 == "。" }
        }

        /// The inserted values, if `text` was made from this template.
        func match(_ text: String) -> [String]? {
            guard text.hasPrefix(parts[0]) else { return nil }
            var rest = text[text.index(text.startIndex, offsetBy: parts[0].count)...]
            var values: [String] = []
            for (index, part) in parts.enumerated().dropFirst() {
                if index == parts.count - 1 {
                    guard rest.hasSuffix(part) else { return nil }
                    values.append(String(rest.dropLast(part.count)))
                } else {
                    guard !part.isEmpty, let found = rest.range(of: part) else { return nil }
                    values.append(String(rest[..<found.lowerBound]))
                    rest = rest[found.upperBound...]
                }
            }
            return values
        }
    }

    private func translate(_ text: String, depth: Int) -> String {
        if let exact = table[text] { return exact }
        guard depth < 4, text.unicodeScalars.contains(where: Self.isChinese) else { return text }
        // Notes are put together from independent sentences. Each stretch is looked up by itself, the longest one first.
        var sentences: [String] = [], current = ""
        for character in text {
            current.append(character)
            if character == "。" { sentences.append(current); current = "" }
        }
        if !current.isEmpty { sentences.append(current) }
        if sentences.count > 1 {
            var made: [String] = [], start = 0
            while start < sentences.count {
                let end = (start + 2..<sentences.count + 1).reversed().first {
                    known(sentences[start..<$0].joined().trimmingCharacters(in: .whitespaces), depth: depth) != nil
                } ?? start + 1
                let stretch = sentences[start..<end].joined().trimmingCharacters(in: .whitespaces)
                made.append(known(stretch, depth: depth) ?? translate(stretch, depth: depth + 1))
                start = end
            }
            return made.filter { !$0.isEmpty }.joined(separator: " ")
        }
        // Lists such as "本地日志 7 个 · Claude Desktop 会话 7 个" have to be taken apart before a template can match across them.
        for separator in [" · ", " + "] where text.contains(separator) {
            let parts = text.components(separatedBy: separator).map { translate($0, depth: depth + 1) }
            if !parts.contains(where: { $0.unicodeScalars.contains(where: Self.isChinese) }) { return parts.joined(separator: separator) }
        }
        if let made = known(text, depth: depth) { return made }
        if text.hasSuffix("。") {
            let body = translate(String(text.dropLast()), depth: depth + 1)
            return body.hasSuffix(".") ? body : body + "."
        }
        return text
    }

    /// The translation of a whole key, with its inserted values translated as well.
    private func known(_ text: String, depth: Int) -> String? {
        if let exact = table[text] { return exact }
        let stops = text.count { $0 == "。" }
        for template in templates where stops < 2 || template.stops == stops {
            guard let values = template.match(text) else { continue }
            // An empty value would leave two spaces, or one at the end.
            return self.text(template.key, values.map { translate($0, depth: depth + 1) })
                .replacing("  ", with: " ").trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private var templates: [Template] {
        cache.withLock { cache in
            if let made = cache.templates { return made }
            let made = table.keys.compactMap(Template.init).sorted { ($0.weight, $0.key) > ($1.weight, $1.key) }
            cache.templates = made
            return made
        }
    }

    private static func isChinese(_ scalar: Unicode.Scalar) -> Bool { (0x3400...0x9FFF).contains(scalar.value) }

    // MARK: Filling in values

    /// `%@` takes the next value and `%2$@` the second one. `{2|day|days}` picks a form by whether the second value is 1.
    static func fill(_ template: String, _ values: [String]) -> String {
        guard !values.isEmpty else { return template }
        var out = "", next = 0
        var rest = Substring(template)
        while let mark = rest.firstIndex(where: { $0 == "%" || $0 == "{" }) {
            out += rest[..<mark]
            rest = rest[mark...]
            if rest.hasPrefix("%@") {
                out += values.indices.contains(next) ? values[next] : ""
                next += 1
                rest = rest.dropFirst(2)
            } else if let found = rest.prefixMatch(of: /%(\d)\$@/), let position = Int(found.1) {
                out += values.indices.contains(position - 1) ? values[position - 1] : ""
                rest = rest[found.range.upperBound...]
            } else if let found = rest.prefixMatch(of: /\{(\d)\|([^|{}]*)\|([^|{}]*)\}/), let position = Int(found.1) {
                out += values.indices.contains(position - 1) && values[position - 1] == "1" ? found.2 : found.3
                rest = rest[found.range.upperBound...]
            } else {
                out.append(rest.removeFirst())
            }
        }
        return out + rest
    }

    // MARK: Loading

    static func loadTable(_ language: AppLanguage) -> [String: String] {
        for url in tableURLs(language) {
            if let table = NSDictionary(contentsOf: url) as? [String: String], !table.isEmpty { return table }
        }
        return [:]
    }

    private static func tableURLs(_ language: AppLanguage) -> [URL] {
        let path = "\(language.rawValue).lproj/Localizable.strings"
        var urls = [Bundle.main.resourceURL?.appendingPathComponent(path)].compactMap { $0 }
        #if DEBUG
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        urls.append(root.appendingPathComponent("Resources/Localization/" + path))
        #endif
        return urls
    }
}

/// Chinese source text with inserted values. Whole numbers are grouped, as SwiftUI does in its own text.
public struct LocalizedText: ExpressibleByStringInterpolation, Sendable {
    let key: String
    let arguments: [String]

    public init(stringLiteral value: String) {
        key = value
        arguments = []
    }

    public init(stringInterpolation: StringInterpolation) {
        key = stringInterpolation.key
        arguments = stringInterpolation.arguments
    }

    public struct StringInterpolation: StringInterpolationProtocol {
        var key = ""
        var arguments: [String] = []

        public init(literalCapacity: Int, interpolationCount: Int) { arguments.reserveCapacity(interpolationCount) }
        public mutating func appendLiteral(_ literal: String) { key += literal }
        public mutating func appendInterpolation(_ value: String) { add(value) }
        public mutating func appendInterpolation(_ value: Substring) { add(String(value)) }
        public mutating func appendInterpolation(_ value: some BinaryInteger) { add(Int64(value).formatted()) }
        private mutating func add(_ value: String) {
            key += "%@"
            arguments.append(value)
        }
    }
}

/// Text for the interface in the current language.
public func L(_ text: LocalizedText) -> String {
    Localization.text(text.key, text.arguments)
}
