import AppKit
import Foundation
import NaturalLanguage
import SwiftUI

/// Offline indicators of machine-like text. A rough guide, not a detector.
struct AISignsReport: Sendable, Equatable {
    struct Hit: Sendable, Equatable {
        let phrase: String
        let count: Int
    }

    var stoplistHits: [Hit]
    var dashCount: Int
    var sentenceCount: Int
    /// Coefficient of variation of sentence length in words (std / mean). Low = monotonous.
    var lengthVariation: Double
    var repeatedStarts: [Hit]
    /// Words in the shortest sentence (0 when there are no sentences).
    var shortestSentence = 0

    var totalStoplistHits: Int { stoplistHits.reduce(0) { $0 + $1.count } }
    /// Below this, sentence lengths are suspiciously uniform.
    static let lowVariation = 0.35
    var isMonotonous: Bool { sentenceCount >= 5 && lengthVariation < Self.lowVariation }

    /// 0 (looks human) … 3 (many signs), for a compact summary.
    var level: Int {
        var score = 0
        if totalStoplistHits >= 3 { score += 1 }
        if dashCount >= 3 { score += 1 }
        if isMonotonous || !repeatedStarts.isEmpty { score += 1 }
        return score
    }

    /// No sentence of 6 words or fewer in a text of 6+ sentences: typical of even machine rhythm.
    var lacksShortSentences: Bool { sentenceCount >= 6 && shortestSentence > 6 }

    /// Problems worth one more targeted edit, phrased for the model (empty = looks fine).
    var issuesForFix: [String] {
        var out: [String] = []
        if !stoplistHits.isEmpty {
            let phrases = stoplistHits.prefix(12).map { "\"\($0.phrase)\"" }.joined(separator: ", ")
            out.append("These stock phrases (or their other forms) are still there: \(phrases). Replace them with plain wording.")
        }
        if isMonotonous {
            out.append("Sentence lengths are too even. Make some sentences much shorter and some longer, by splitting and merging.")
        } else if lacksShortSentences {
            out.append("There are no short sentences. Split a few long sentences so that some have only 2 to 6 words.")
        }
        if !repeatedStarts.isEmpty {
            let starts = repeatedStarts.prefix(3).map { "\"\($0.phrase)\"" }.joined(separator: ", ")
            out.append("Too many sentences start with the same word: \(starts). Vary the openings.")
        }
        return out
    }

    /// Lower is better; used to keep a self-check edit only when it did not make things worse.
    var issueScore: Int {
        totalStoplistHits + (isMonotonous ? 2 : 0) + (lacksShortSentences ? 1 : 0) + repeatedStarts.count
    }
}

enum AISigns {
    static func analyze(_ text: String, stoplist: [String]) -> AISignsReport {
        var counts: [String: Int] = [:]
        for match in StoplistMatcher(stoplist).matches(in: text) { counts[match.phrase, default: 0] += 1 }
        var hits = counts.map { AISignsReport.Hit(phrase: $0.key, count: $0.value) }
        hits.sort { $0.count != $1.count ? $0.count > $1.count : $0.phrase < $1.phrase }

        let dashes = text.filter { $0 == "—" || $0 == "–" }.count

        var lengths: [Int] = []
        var starts: [String: Int] = [:]
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = String(text[range])
            let words = sentence.split { !$0.isLetter && !$0.isNumber }
            if !words.isEmpty {
                lengths.append(words.count)
                let start = words.prefix(1).joined(separator: " ").lowercased()
                starts[start, default: 0] += 1
            }
            return true
        }
        let mean = lengths.isEmpty ? 0 : Double(lengths.reduce(0, +)) / Double(lengths.count)
        let variance = lengths.isEmpty ? 0 : lengths.reduce(0) { $0 + pow(Double($1) - mean, 2) } / Double(lengths.count)
        let cv = mean > 0 ? variance.squareRoot() / mean : 0
        let threshold = max(3, Int((Double(lengths.count) * 0.15).rounded(.up)))
        let repeated = starts.filter { $0.value >= threshold }
            .map { AISignsReport.Hit(phrase: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }
        return AISignsReport(stoplistHits: hits, dashCount: dashes, sentenceCount: lengths.count,
                             lengthVariation: cv, repeatedStarts: Array(repeated.prefix(5)),
                             shortestSentence: lengths.min() ?? 0)
    }

    /// Ranges of `phrase` in `text` (see `StoplistMatcher` for how endings are matched).
    static func ranges(of phrase: String, in text: String) -> [NSRange] {
        StoplistMatcher([phrase]).matches(in: text).map(\.range)
    }

    /// Stop-list phrases and dashes to highlight in `text` (UTF-16 ranges).
    static func highlightRanges(_ text: String, matcher: StoplistMatcher) -> [(range: NSRange, kind: AttributedString.Highlight)] {
        var out: [(range: NSRange, kind: AttributedString.Highlight)] = matcher.matches(in: text).map { ($0.range, .phrase) }
        let ns = text as NSString
        for index in 0..<ns.length {
            let unit = ns.character(at: index)
            if unit == 0x2014 || unit == 0x2013 { out.append((NSRange(location: index, length: 1), .dash)) }
        }
        return out
    }

    /// Highlighted text: stop-list phrases and dashes marked.
    static func highlighted(_ text: String, stoplist: [String]) -> AttributedString {
        var attributed = AttributedString(text)
        for item in highlightRanges(text, matcher: StoplistMatcher(stoplist)) {
            guard let range = Range(item.range, in: attributed) else { continue }
            attributed[range].backgroundColor = SwiftUI.Color(item.kind.color)
        }
        return attributed
    }
}

extension AttributedString {
    enum Highlight {
        case phrase, dash

        var color: NSColor {
            switch self {
            case .phrase: NSColor(srgbRed: 0.76, green: 0.27, blue: 0.24, alpha: 0.35)
            case .dash: NSColor(srgbRed: 0.84, green: 0.65, blue: 0.28, alpha: 0.45)
            }
        }
    }
}

/// Word-level comparison of the original and the rewritten text.
enum WordDiff {
    /// Words and the spaces/punctuation between them, so joining gives the original text back.
    static func tokens(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        var currentIsWord: Bool?
        for character in text {
            let isWord = character.isLetter || character.isNumber
            if currentIsWord == isWord || currentIsWord == nil {
                current.append(character)
            } else {
                out.append(current)
                current = String(character)
            }
            currentIsWord = isWord
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// (left with removed words marked, right with inserted words marked, share of changed words 0…1).
    static func compare(_ old: String, _ new: String) -> (AttributedString, AttributedString, Double) {
        let a = tokens(old), b = tokens(new)
        let difference = b.difference(from: a)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }
        func build(_ list: [String], marked: Set<Int>, color: Mark) -> AttributedString {
            var out = AttributedString()
            for (i, token) in list.enumerated() {
                var piece = AttributedString(token)
                if marked.contains(i), token.contains(where: { $0.isLetter || $0.isNumber }) {
                    piece.backgroundColor = color.color
                }
                out += piece
            }
            return out
        }
        let wordsA = a.filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }.count
        let changed = removed.filter { a[$0].contains(where: { $0.isLetter || $0.isNumber }) }.count
        let share = wordsA == 0 ? 0 : Double(changed) / Double(wordsA)
        return (build(a, marked: removed, color: .removed), build(b, marked: inserted, color: .inserted), share)
    }

    enum Mark {
        case removed, inserted
        var color: SwiftUI.Color {
            switch self {
            case .removed: SwiftUI.Color(red: 0.84, green: 0.41, blue: 0.37, opacity: 0.35)
            case .inserted: SwiftUI.Color(red: 0.43, green: 0.70, blue: 0.49, opacity: 0.35)
            }
        }
    }
}

/// Finds stop-list phrases word by word. Earlier words of a phrase must match exactly; the last
/// word also matches other endings ("уникальный" → "уникальным", "delve" → "delves"). Case and
/// "ё"/"е" are ignored, punctuation between words is skipped.
struct StoplistMatcher: Sendable {
    struct Match: Sendable, Equatable {
        let phrase: String
        let range: NSRange
    }

    private struct Pattern: Sendable {
        let phrase: String
        let words: [String]
        /// Stem of the last word when it may take other endings.
        let lastStem: String?
    }

    private let buckets: [String: [Pattern]]

    init(_ phrases: [String]) {
        var buckets: [String: [Pattern]] = [:]
        var seen = Set<String>()
        for raw in phrases {
            let phrase = raw.lowercased().trimmingCharacters(in: .whitespaces)
            let words = Self.words(in: phrase).map(\.word)
            guard let last = words.last, !phrase.isEmpty, seen.insert(phrase).inserted else { continue }
            let pattern = Pattern(phrase: phrase, words: words, lastStem: Self.stem(last))
            let first = words.count == 1 ? (pattern.lastStem ?? last) : words[0]
            buckets[Self.key(first), default: []].append(pattern)
        }
        self.buckets = buckets
    }

    func matches(in text: String) -> [Match] {
        guard !buckets.isEmpty else { return [] }
        let words = Self.words(in: text)
        var out: [Match] = []
        for index in words.indices {
            guard let candidates = buckets[Self.key(words[index].word)] else { continue }
            for pattern in candidates where index + pattern.words.count <= words.count {
                var matched = true
                for offset in pattern.words.indices {
                    let word = words[index + offset].word
                    let expected = pattern.words[offset]
                    if offset == pattern.words.count - 1, let stem = pattern.lastStem {
                        matched = word.hasPrefix(stem) && word.count - stem.count <= 4
                    } else {
                        matched = word == expected
                    }
                    if !matched { break }
                }
                if matched {
                    let start = words[index].range.location
                    let end = NSMaxRange(words[index + pattern.words.count - 1].range)
                    out.append(Match(phrase: pattern.phrase, range: NSRange(location: start, length: end - start)))
                }
            }
        }
        return out
    }

    private static func key(_ word: String) -> String { String(word.prefix(3)) }

    /// Lowercased words ("ё" folded to "е") with their UTF-16 ranges.
    static func words(in text: String) -> [(word: String, range: NSRange)] {
        var out: [(word: String, range: NSRange)] = []
        var current = String.UnicodeScalarView()
        var start = 0
        var offset = 0
        func flush() {
            guard !current.isEmpty else { return }
            let word = String(current).lowercased().replacingOccurrences(of: "ё", with: "е")
            out.append((word, NSRange(location: start, length: offset - start)))
            current = String.UnicodeScalarView()
        }
        for scalar in text.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                if current.isEmpty { start = offset }
                current.append(scalar)
            } else {
                flush()
            }
            offset += scalar.utf16.count
        }
        flush()
        return out
    }

    /// Stem that may take other endings, or nil when the word must match exactly (short words).
    static func stem(_ word: String) -> String? {
        let chars = Array(word)
        var end = chars.count
        let cyrillic = word.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
        if cyrillic {
            if word.hasSuffix("ся") || word.hasSuffix("сь") { end -= 2 }
            while end > 0, "аеиоуыэюяйь".contains(chars[end - 1]) { end -= 1 }
            return end >= 5 ? String(chars[0..<end]) : nil
        }
        guard chars.allSatisfy({ $0.isASCII }) else { return nil }
        if end > 0, chars[end - 1] == "e" || chars[end - 1] == "y" { end -= 1 }
        return end >= 4 ? String(chars[0..<end]) : nil
    }
}

