import Foundation

/// Names and values of metadata fields in the language of the interface. exiftool and ffprobe know only English
/// words, so a field keeps what they reported (it is needed to change or delete the field), and the words for the
/// user are looked up here. Source: Localization/fields.txt and values.txt (scripts/gen_strings.swift).
struct FieldDictionary: Sendable {
    static let shared = FieldDictionary(url: Bundle.main.url(forResource: "fields", withExtension: "json"))

    private struct Packed: Decodable {
        /// key: English, Russian, "*" when the value is one of a fixed set.
        var names: [String: [String]] = [:]
        var common: [String: String] = [:]
        var single: [String: String] = [:]
        var patterns: [[String]] = []
        var remarks: [[String]] = []
        var free: [String] = []
    }

    private struct Pattern: Sendable {
        let expression: NSRegularExpression
        let english: String
        let russian: String

        init?(_ row: [String]) {
            guard row.count == 3, let expression = try? NSRegularExpression(pattern: row[0]) else { return nil }
            self.expression = expression
            english = row[1]
            russian = row[2]
        }

        func apply(to text: String, _ language: AppLanguage) -> String? {
            let range = NSRange(text.startIndex..., in: text)
            guard expression.firstMatch(in: text, range: range) != nil else { return nil }
            return expression.stringByReplacingMatches(in: text, range: range, withTemplate: language == .ru ? russian : english)
        }
    }

    private struct Entry: Sendable {
        let english: String
        let russian: String
        let hasFixedValues: Bool
    }

    private let names: [String: Entry]
    private let common: [String: String]
    private let single: [String: String]
    private let patterns: [Pattern]
    private let remarks: [Pattern]
    private let free: Set<String>

    init(url: URL?) {
        let packed = url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Packed.self, from: $0) } ?? Packed()
        names = packed.names.compactMapValues { row in
            row.count >= 2 ? Entry(english: row[0], russian: row[1], hasFixedValues: row.count > 2) : nil
        }
        common = packed.common
        single = packed.single
        patterns = packed.patterns.compactMap(Pattern.init)
        remarks = packed.remarks.compactMap(Pattern.init)
        free = Set(packed.free)
    }

    // MARK: Names

    /// Case, spaces and - _ . do not matter ("creation_time", "CreationTime").
    static func key(_ name: String) -> String {
        String(name.lowercased().filter { !"-_. ".contains($0) })
    }

    /// nil when the dictionary does not know the field.
    func knownName(_ name: String, group: String = "", language: AppLanguage) -> String? {
        func text(_ entry: Entry) -> String { language == .ru ? entry.russian : entry.english }
        if let entry = entry(name, group: group) { return text(entry) }
        if let (entry, number) = numbered(name) { return text(entry).replacingOccurrences(of: "#", with: number) }
        // "Title-rus", "ProfileDescriptionML-de-DE": the same text in another language.
        if let match = name.wholeMatch(of: /(.+?)-([a-z]{2,3}(?:-[A-Za-z]{2,4})?)/), let entry = entry(String(match.output.1), group: group) {
            return "\(text(entry)) (\(match.output.2))"
        }
        return nil
    }

    /// The name for the user; an unknown one is split into words as it is.
    func name(_ name: String, group: String = "", language: AppLanguage = Localizer.shared.language) -> String {
        knownName(name, group: group, language: language) ?? MetadataField.prettify(name)
    }

    private func entry(_ name: String, group: String) -> Entry? {
        let key = Self.key(name)
        return (group.isEmpty ? nil : names[Self.key(group) + ":" + key]) ?? names[key]
    }

    /// "CuePoint12Name": the number is not in the dictionary, "CuePoint#Name" is.
    private func numbered(_ name: String) -> (entry: Entry, number: String)? {
        guard let digits = name.firstMatch(of: /\d+/) else { return nil }
        return names[Self.key(name.replacingCharacters(in: digits.range, with: "#"))].map { ($0, String(digits.output)) }
    }

    /// Groups that the app makes itself have words; the groups of exiftool are names of standards ("IFD0", "XMP-dc").
    static func group(_ group: String) -> String {
        if group == "Container" { return L("group.container") }
        for (prefix, key) in [("Stream", "group.stream"), ("Track", "group.track"), ("Chapter", "group.chapter"), ("MPImage", "group.picture")] {
            if let number = group.wholeMatch(of: /[A-Za-z]+(\d+)/), group.hasPrefix(prefix) { return L(key, String(number.output.1)) }
        }
        if let dash = group.firstIndex(of: "-"), ["DOCX", "XLSX", "PPTX", "PDF", "SVG"].contains(group[..<dash]) {
            let kind = group[..<dash]
            switch group[dash...] {
            case "-Core", "-App": return "\(kind) · \(L("group.properties"))"
            case "-Custom": return "\(kind) · \(L("group.custom"))"
            case "-Images", "-Image": return "\(kind) · \(L("group.images"))"
            case "-Media": return "\(kind) · \(L("group.media"))"
            default: break
            }
        }
        return group
    }

    // MARK: Values

    /// The value for the user. Texts written by people are never touched.
    func value(_ value: String, name: String, group: String = "", source: FieldSource = .exiftool,
               language: AppLanguage = Localizer.shared.language) -> String {
        let key = Self.key(name)
        guard value.count <= 300, source != .ffprobe, !free.contains(key) else { return value }
        if source != .embedded, let translated = measured(value, language) { return translated }
        guard language == .ru else { return value }
        if (entry(name, group: group) ?? numbered(name)?.entry)?.hasFixedValues == true { return words(value, key: key) ?? value }
        // Yes and no mean the same in every field.
        return ["Yes", "No", "True", "False", "(none)", "n/a"].contains(value) ? common[value] ?? value : value
    }

    /// "35 mm" and lists such as "35 mm, 50 mm".
    private func measured(_ value: String, _ language: AppLanguage) -> String? {
        if let whole = apply(patterns, to: value, language) { return whole }
        guard value.contains(", ") else { return nil }
        var translated: [String] = []
        var rest = "" // one item can have a comma of its own: "(Binary data 32 bytes, use -b option to extract)"
        for part in value.components(separatedBy: ", ") {
            rest += rest.isEmpty ? part : ", " + part
            guard let text = apply(patterns, to: rest, language) else { continue }
            translated.append(translated.isEmpty ? text : Self.uncapitalized(text))
            rest = ""
        }
        return rest.isEmpty ? translated.joined(separator: ", ") : nil
    }

    private func words(_ value: String, key: String) -> String? {
        if let whole = word(value, key: key) { return whole }
        for separator in ["; ", ", "] where value.contains(separator) {
            var parts: [String] = []
            for part in value.components(separatedBy: separator) {
                guard part.contains(where: \.isLetter) else { parts.append(part); continue }
                guard let translated = word(part, key: key) else { parts = []; break }
                parts.append(parts.isEmpty || separator == "; " ? translated : Self.uncapitalized(translated))
            }
            if !parts.isEmpty { return parts.joined(separator: separator) }
        }
        return nil
    }

    private func word(_ value: String, key: String) -> String? {
        if let known = single["\(key):\(value)"] ?? common[value] { return known }
        if let match = value.wholeMatch(of: /Unknown \((.*)\)/) {
            let unknown = common["Unknown"] ?? "Unknown"
            return match.output.1.isEmpty ? unknown : "\(unknown) (\(match.output.1))"
        }
        return nil
    }

    /// "Авто, Сработала" → "Авто, сработала"; abbreviations stay.
    private static func uncapitalized(_ text: String) -> String {
        guard text.count > 1, !text.prefix(2).allSatisfy(\.isUppercase) else { return text }
        return text.prefix(1).lowercased() + text.dropFirst()
    }

    private func apply(_ rules: [Pattern], to text: String, _ language: AppLanguage) -> String? {
        for rule in rules {
            if let result = rule.apply(to: text, language) { return result }
        }
        return nil
    }

    // MARK: Remarks of exiftool

    /// "[minor] Suspicious MakerNotes offset… [x2]" in plain words.
    func remark(_ message: String, language: AppLanguage = Localizer.shared.language) -> String {
        let text = message.replacing(#/^\[[Mm]inor\]\s/#, with: "").replacing(#/\s\[x\d+\]$/#, with: "")
        return apply(remarks, to: text, language) ?? L("media.tool.remark", text)
    }
}

extension MetadataField {
    /// "DateTimeOriginal" → "Дата съёмки".
    var displayName: String { FieldDictionary.shared.name(name, group: group) }

    /// The value in the language of the interface. Changes are made with `value`.
    var displayValue: String { FieldDictionary.shared.value(value, name: name, group: group, source: source) }

    var displayGroup: String { FieldDictionary.group(group) }
}
