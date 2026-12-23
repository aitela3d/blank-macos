import Foundation
import os

/// Interface language. Switching is instant: strings are looked up in the matching `.lproj`
/// compiled from `Localizable.xcstrings`.
enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case ru
    case en

    var id: String { rawValue }

    /// Name shown in the language picker (always in its own language).
    var nativeName: String {
        switch self {
        case .ru: "Русский"
        case .en: "English"
        }
    }

    /// The language of the interface decides about words and numbers ("1,5" or "1.5"), the Mac about 12 or 24 hours.
    var locale: Locale {
        var components = Locale.Components(languageCode: Locale.LanguageCode(rawValue), languageRegion: self == .ru ? .russia : .unitedStates)
        components.hourCycle = Locale.current.hourCycle
        return Locale(components: components)
    }

    /// First start: Russian on a Mac in Russian, otherwise English.
    static var ofSystem: AppLanguage {
        Locale.preferredLanguages.first?.hasPrefix("ru") == true ? .ru : .en
    }
}

/// Thread-safe string lookup for the current interface language.
final class Localizer: Sendable {
    static let shared = Localizer()

    private struct State: Sendable {
        var language: AppLanguage
        var tables: [AppLanguage: [String: String]]
    }

    private let state: OSAllocatedUnfairLock<State>

    init(bundle: Bundle = .main, language: AppLanguage = .ru) {
        var tables: [AppLanguage: [String: String]] = [:]
        for lang in AppLanguage.allCases {
            tables[lang] = Self.loadTable(bundle: bundle, language: lang)
        }
        state = OSAllocatedUnfairLock(initialState: State(language: language, tables: tables))
    }

    var language: AppLanguage {
        state.withLock { $0.language }
    }

    func setLanguage(_ language: AppLanguage) {
        state.withLock { $0.language = language }
    }

    func string(_ key: String) -> String {
        state.withLock { state in
            if let value = state.tables[state.language]?[key] { return value }
            if let value = state.tables[.en]?[key] { return value }
            return key
        }
    }

    /// The text of a key in every language (to recognise a text that was saved in one of them).
    func translations(of key: String) -> [String] {
        state.withLock { state in AppLanguage.allCases.compactMap { state.tables[$0]?[key] } }
    }

    /// All keys known for a language (used by tests).
    func keys(for language: AppLanguage) -> Set<String> {
        state.withLock { Set(($0.tables[language] ?? [:]).keys) }
    }

    private static func loadTable(bundle: Bundle, language: AppLanguage) -> [String: String] {
        guard let path = bundle.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: language.rawValue),
              let dict = NSDictionary(contentsOfFile: path) as? [String: String] else {
            return [:]
        }
        return dict
    }
}

/// Localized string for `key` in the current interface language.
func L(_ key: String) -> String {
    Localizer.shared.string(key)
}

/// Localized format string for `key`, filled with `args` (use %@ for strings, %ld for Int, %.2f for Double).
func L(_ key: String, _ args: any CVarArg...) -> String {
    String(format: Localizer.shared.string(key), locale: Localizer.shared.language.locale, arguments: args)
}

/// A text of the interface that is kept for a while: an error, a note, the state of a file. It holds the key
/// and not the finished words, so it follows a later switch of the language.
struct Phrase: Sendable, Hashable, Codable {
    enum Argument: Sendable, Hashable, Codable {
        case text(String)
        case number(Int)
        case phrase(Phrase)
    }

    let key: String
    let arguments: [Argument]
    /// Added after the text as it is, for example the answer of a server.
    let tail: String

    init(_ key: String, _ arguments: any PhraseArgument..., tail: String = "") {
        self.init(key: key, arguments: arguments.map(\.phraseArgument), tail: tail)
    }

    private init(key: String, arguments: [Argument], tail: String) {
        self.key = key
        self.arguments = arguments
        self.tail = tail
    }

    /// A text that came from outside and has no translation.
    static func plain(_ text: String) -> Phrase { Phrase(key: "", arguments: [], tail: text) }

    /// What to tell the user about an error.
    init(_ error: any Error) {
        self = (error as? any PhrasedError)?.phrase ?? .plain(error.localizedDescription)
    }

    var text: String {
        guard !key.isEmpty else { return tail }
        let format = Localizer.shared.string(key)
        let values: [any CVarArg] = arguments.map {
            switch $0 {
            case let .text(text): text
            case let .number(number): number
            case let .phrase(phrase): phrase.text
            }
        }
        let body = values.isEmpty ? format : String(format: format, locale: Localizer.shared.language.locale, arguments: values)
        return tail.isEmpty ? body : body + " — " + tail
    }

    /// Earlier versions saved finished texts.
    init(from decoder: any Decoder) throws {
        if let old = try? decoder.singleValueContainer().decode(String.self) {
            self = .plain(old)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(key: try container.decode(String.self, forKey: .key),
                  arguments: try container.decode([Argument].self, forKey: .arguments),
                  tail: try container.decode(String.self, forKey: .tail))
    }
}

extension [Phrase] {
    /// All texts in one line; nil when there are none.
    var joined: String? { isEmpty ? nil : map(\.text).joined(separator: " ") }
}

/// An error that knows its text for the user.
protocol PhrasedError: Error {
    var phrase: Phrase { get }
}

protocol PhraseArgument: Sendable {
    var phraseArgument: Phrase.Argument { get }
}

extension String: PhraseArgument {
    var phraseArgument: Phrase.Argument { .text(self) }
}

extension Int: PhraseArgument {
    var phraseArgument: Phrase.Argument { .number(self) }
}

extension Phrase: PhraseArgument {
    var phraseArgument: Phrase.Argument { .phrase(self) }
}

/// Numbers, sizes and dates in the language of the interface (the system would use the language of the Mac).
enum Localized {
    private static var locale: Locale { Localizer.shared.language.locale }

    static func size(_ bytes: Int64) -> String {
        bytes.formatted(ByteCountFormatStyle(style: .file).locale(locale))
    }

    static func date(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale))
    }

    static func number(_ value: Double, digits: Int = 2) -> String {
        value.formatted(FloatingPointFormatStyle<Double>(locale: locale).precision(.fractionLength(digits)))
    }

    static func percent(_ value: Double) -> String {
        value.formatted(FloatingPointFormatStyle<Double>.Percent(locale: locale).precision(.fractionLength(0)).rounded(rule: .down))
    }
}
