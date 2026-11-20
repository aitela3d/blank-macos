// Generates Blank/Resources/Localizable.xcstrings from Localization/strings.txt.
// Format of strings.txt (one entry per line, '#' starts a comment line):
//     key ¦ English text ¦ Русский текст
// "\n" inside a value becomes a newline. Format specifiers must match between languages.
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
