// Generates Blank/Resources/Localizable.xcstrings from Localization/strings.txt.
// Format of strings.txt (one entry per line, '#' starts a comment line):
//     key ¦ English text ¦ Русский текст
// "\n" inside a value becomes a newline. Format specifiers must match between languages.
// Also packs the names and values of metadata fields (Localization/fields.txt, values.txt)
// into Blank/Resources/fields.json; web/scripts/prepare.mjs does the same for the phone version.
// Usage: swift scripts/gen_strings.swift
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let input = root.appendingPathComponent("Localization/strings.txt")
let output = root.appendingPathComponent("Blank/Resources/Localizable.xcstrings")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

guard let text = try? String(contentsOf: input, encoding: .utf8) else { fail("cannot read \(input.path)") }

func specifiers(_ s: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: "%(?:\\d+\\$)?[-+ 0#]*\\d*(?:\\.\\d+)?(?:ll|l|h)?[@dDiuUxXoOfeEgGcCsSaAp%]") else { return [] }
    let range = NSRange(s.startIndex..., in: s)
    return regex.matches(in: s, range: range).compactMap { Range($0.range, in: s).map { String(s[$0]) } }.sorted()
}

var strings: [String: Any] = [:]
for (index, rawLine) in text.components(separatedBy: "\n").enumerated() {
    let line = rawLine.trimmingCharacters(in: .whitespaces)
    if line.isEmpty || line.hasPrefix("#") { continue }
    let parts = line.components(separatedBy: "¦").map { $0.trimmingCharacters(in: .whitespaces) }
    guard parts.count == 3 else { fail("line \(index + 1): expected 3 fields, got \(parts.count): \(line)") }
    let key = parts[0]
    let en = parts[1].replacingOccurrences(of: "\\n", with: "\n")
    let ru = parts[2].replacingOccurrences(of: "\\n", with: "\n")
    guard !key.isEmpty, !en.isEmpty, !ru.isEmpty else { fail("line \(index + 1): empty field") }
    guard strings[key] == nil else { fail("line \(index + 1): duplicate key \(key)") }
    guard specifiers(en) == specifiers(ru) else { fail("line \(index + 1): format specifiers differ for \(key)") }
    func unit(_ value: String) -> [String: Any] {
        ["stringUnit": ["state": "translated", "value": value]]
    }
    strings[key] = [
        "extractionState": "manual",
        "localizations": ["en": unit(en), "ru": unit(ru)],
    ]
}

let catalog: [String: Any] = ["sourceLanguage": "en", "strings": strings, "version": "1.0"]
do {
    let data = try JSONSerialization.data(withJSONObject: catalog, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: output, options: .atomic)
    print("Wrote \(strings.count) keys to \(output.path)")
} catch {
    fail("\(error)")
}

// MARK: Metadata fields

func lines(_ name: String) -> [(number: Int, text: String)] {
    guard let text = try? String(contentsOf: root.appendingPathComponent("Localization/\(name)"), encoding: .utf8) else { fail("cannot read \(name)") }
    return text.components(separatedBy: "\n").enumerated()
        .map { (number: $0.offset + 1, text: $0.element.trimmingCharacters(in: .whitespaces)) }
        .filter { !$0.text.isEmpty && !$0.text.hasPrefix("#") }
}

func columns(_ line: String) -> [String] {
    line.components(separatedBy: "¦").map { $0.trimmingCharacters(in: .whitespaces) }
}

/// Case, spaces and - _ . do not matter in names of fields (the same rule is in FieldDictionary.swift).
func fieldKey(_ name: String) -> String {
    name.lowercased().filter { !"-_. ".contains($0) }
}

var names: [String: [String]] = [:]
for line in lines("fields.txt") {
    let parts = columns(line.text)
    guard parts.count == 3 || (parts.count == 4 && parts[3] == "*"), parts.allSatisfy({ !$0.isEmpty }) else { fail("fields.txt:\(line.number): expected \"name ¦ English ¦ Русский\"") }
    let key = fieldKey(parts[0])
    guard names[key] == nil else { fail("fields.txt:\(line.number): \(parts[0]) is there twice") }
    names[key] = Array(parts.dropFirst())
}

var common: [String: String] = [:]
var single: [String: String] = [:]
var patterns: [[String]] = []
var remarks: [[String]] = []
var free: [String] = []
func rule(_ parts: [String], _ number: Int) -> [String] {
    guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }) else { fail("values.txt:\(number): expected 3 fields") }
    var pattern = parts[0]
    if pattern.hasPrefix("/"), pattern.hasSuffix("/") {
        pattern = String(pattern.dropFirst().dropLast())
        guard (try? NSRegularExpression(pattern: pattern)) != nil else { fail("values.txt:\(number): bad pattern") }
    } else {
        pattern = "^" + NSRegularExpression.escapedPattern(for: pattern) + "$"
    }
    return [pattern, parts[1], parts[2]]
}
for line in lines("values.txt") {
    if line.text.hasPrefix("free: ") {
        free = line.text.dropFirst(6).split(separator: " ").map { fieldKey(String($0)) }
    } else if line.text.hasPrefix("! ") {
        remarks.append(rule(columns(String(line.text.dropFirst(2))), line.number))
    } else if line.text.hasPrefix("/") {
        patterns.append(rule(columns(line.text), line.number))
    } else {
        let parts = columns(line.text)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }) else { fail("values.txt:\(line.number): expected \"value ¦ Русский\"") }
        // "Orientation: Horizontal" belongs to one field; "Urgency: …" only if such a field exists.
        if let colon = parts[0].range(of: ": "), names[fieldKey(String(parts[0][..<colon.lowerBound]))]?.count == 3 {
            single[fieldKey(String(parts[0][..<colon.lowerBound])) + ":" + parts[0][colon.upperBound...]] = parts[1]
        } else {
            common[parts[0]] = parts[1]
        }
    }
}
do {
    let packed: [String: Any] = ["names": names, "common": common, "single": single, "patterns": patterns, "remarks": remarks, "free": free]
    let data = try JSONSerialization.data(withJSONObject: packed, options: [.sortedKeys, .withoutEscapingSlashes])
    let target = root.appendingPathComponent("Blank/Resources/fields.json")
    try data.write(to: target, options: .atomic)
    print("Wrote \(names.count) field names and \(common.count + single.count) values to \(target.path)")
} catch {
    fail("\(error)")
}
