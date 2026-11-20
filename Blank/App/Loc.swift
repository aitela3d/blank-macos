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

    var locale: Locale { Locale(identifier: rawValue) }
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
