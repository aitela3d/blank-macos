import Foundation

/// Protects what must survive a rewrite unchanged. Before sending, each paragraph gets an anchor
/// ⟦Pn⟧ at its start, and inline structure (formatting changes, images, links…), numbers (dates,
/// percentages, sums) and quotations in «» "" “” „“ are replaced by ⟦Pn⟧. After the answer the
/// placeholders are checked (all present, exactly once, anchors and structure in the original order)
/// and the originals are put back.
struct ProtectedChunk: Codable, Sendable, Equatable {
    enum Span: Codable, Sendable, Equatable {
        case anchor(blockID: Int)
        case literal(String)
    }

    var text: String
    var spans: [Int: Span]
    /// Placeholder → block it belongs to (anchors included).
    var owner: [Int: Int]
    /// Anchor placeholders in order.
    var anchors: [Int]
    /// Original block text (with structure tokens) by block id, for checks.
    var originals: [Int: String]
}

enum PlaceholderError: Error, Equatable, LocalizedError {
    case missing([Int])
    case duplicated([Int])
    case unknown([Int])
    case anchorsOutOfOrder
    case misplaced(Int)
    case structureChanged(Int)

    var errorDescription: String? {
        switch self {
        case let .missing(p): "missing placeholders \(p)"
        case let .duplicated(p): "duplicated placeholders \(p)"
        case let .unknown(p): "unknown placeholders \(p)"
        case .anchorsOutOfOrder: "paragraph order changed"
        case let .misplaced(p): "placeholder \(p) moved to another paragraph"
        case let .structureChanged(b): "inline structure order changed in block \(b)"
        }
    }
}

enum Placeholders {
    static func token(_ n: Int) -> String { "⟦P\(n)⟧" }

    /// Tolerates spaces inside the brackets: "⟦ P12 ⟧".
    static let regex: NSRegularExpression? = try? NSRegularExpression(pattern: #"⟦\s*P\s*(\d+)\s*⟧"#)

    /// Spans that must stay verbatim (quotes, numbers, existing brackets, markdown code/links/images).
    static let protectedPattern: NSRegularExpression? = try? NSRegularExpression(pattern: [
        #"«[^«»\n]{1,600}»"#,
        #"„[^“”„\n]{1,600}[“”]"#,
        #"“[^“”\n]{1,600}”"#,
        #""[^"\n]{1,600}""#,
        #"!\[[^\]\n]*\]\([^)\n]*\)"#,
        #"\[[^\]\n]*\]\([^)\n]*\)"#,
        #"`[^`\n]+`"#,
        #"⟦[^⟧\n]*⟧"#,
        #"(?:[$€₽£¥]\s?)?\d+(?:[   ]\d{3})*(?:[.,:/]\d+)*(?:\s?[-–—]\s?\d+(?:[.,:/]\d+)*)?(?:\s?(?:%|‰|₽|\$|€|£|руб\.?|коп\.?|тыс\.?|млн|млрд|USD|EUR|RUB))?"#,
    ].joined(separator: "|"))

    static func protect(_ blocks: [(id: Int, text: String)]) -> ProtectedChunk {
        var counter = 1
        var spans: [Int: ProtectedChunk.Span] = [:]
        var owner: [Int: Int] = [:]
        var anchors: [Int] = []
        var originals: [Int: String] = [:]
        var paragraphs: [String] = []

        for block in blocks {
            originals[block.id] = block.text
            let anchor = counter
            counter += 1
            spans[anchor] = .anchor(blockID: block.id)
            owner[anchor] = block.id
            anchors.append(anchor)
            var out = token(anchor) + " "

            let text = block.text
            let ns = text as NSString
            var matches: [NSRange] = []
            if let regex = protectedPattern {
                var last = 0
                for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) where match.range.location >= last {
                    matches.append(match.range)
                    last = match.range.location + match.range.length
                }
            }
            var position = 0
            func emitPlain(_ range: NSRange) {
                guard range.length > 0 else { return }
                for character in ns.substring(with: range) {
                    if StructureToken.isToken(character) {
                        spans[counter] = .literal(String(character))
                        owner[counter] = block.id
                        out += token(counter)
                        counter += 1
                    } else {
                        out.append(character)
                    }
                }
            }
            for range in matches {
                emitPlain(NSRange(location: position, length: range.location - position))
                spans[counter] = .literal(ns.substring(with: range))
                owner[counter] = block.id
                out += token(counter)
                counter += 1
                position = range.location + range.length
            }
            emitPlain(NSRange(location: position, length: ns.length - position))
            paragraphs.append(out)
        }
        return ProtectedChunk(text: paragraphs.joined(separator: "\n\n"), spans: spans, owner: owner, anchors: anchors, originals: originals)
    }

    /// Positions of placeholders in `text`.
    static func occurrences(in text: String) -> [(number: Int, range: Range<String.Index>)] {
        guard let regex else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let numberRange = Range(match.range(at: 1), in: text), let number = Int(text[numberRange]),
                  let range = Range(match.range, in: text) else { return nil }
            return (number, range)
        }
    }

    /// Checks the model's answer and splits it into paragraphs (still with placeholders).
    static func validate(_ response: String, chunk: ProtectedChunk) -> Result<[(blockID: Int, text: String)], PlaceholderError> {
        let found = occurrences(in: response)
        let numbers = found.map(\.number)
        let expected = Set(chunk.spans.keys)
        var counts: [Int: Int] = [:]
        for n in numbers { counts[n, default: 0] += 1 }
        let unknown = counts.keys.filter { !expected.contains($0) }.sorted()
        if !unknown.isEmpty { return .failure(.unknown(unknown)) }
        let missing = expected.filter { counts[$0] == nil }.sorted()
        if !missing.isEmpty { return .failure(.missing(missing)) }
        let duplicated = counts.filter { $0.value > 1 }.map(\.key).sorted()
        if !duplicated.isEmpty { return .failure(.duplicated(duplicated)) }
        let anchorPositions = found.filter { chunk.anchors.contains($0.number) }.map(\.number)
        guard anchorPositions == chunk.anchors else { return .failure(.anchorsOutOfOrder) }

        var paragraphs: [(blockID: Int, text: String)] = []
        let anchorHits = found.filter { chunk.anchors.contains($0.number) }
        for (index, hit) in anchorHits.enumerated() {
            guard case let .anchor(blockID)? = chunk.spans[hit.number] else { continue }
            let end = index + 1 < anchorHits.count ? anchorHits[index + 1].range.lowerBound : response.endIndex
            let segment = String(response[hit.range.upperBound..<end])
            for inner in occurrences(in: segment) where chunk.owner[inner.number] != blockID {
                return .failure(.misplaced(inner.number))
            }
            paragraphs.append((blockID, segment.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return .success(paragraphs)
    }

    /// Puts the protected originals back. Fails if the order of inline structure changed.
    static func restore(_ paragraphs: [(blockID: Int, text: String)], chunk: ProtectedChunk) -> Result<[Int: String], PlaceholderError> {
        var out: [Int: String] = [:]
        for paragraph in paragraphs {
            var text = paragraph.text
            for hit in occurrences(in: text).reversed() {
                if case let .literal(value)? = chunk.spans[hit.number] {
                    text.replaceSubrange(hit.range, with: value)
                }
            }
            let original = chunk.originals[paragraph.blockID] ?? ""
            guard StructureToken.sequence(text) == StructureToken.sequence(original) else {
                return .failure(.structureChanged(paragraph.blockID))
            }
            out[paragraph.blockID] = text
        }
        return .success(out)
    }
}

/// Groups rewritable blocks into parts of about 1500–2500 words without splitting paragraphs.
enum Chunker {
    static let minimumWords = 1500
    static let maximumWords = 2500

    static func chunks(_ document: TextDocument, minimum: Int = minimumWords, maximum: Int = maximumWords) -> [[Int]] {
        var out: [[Int]] = []
        var current: [Int] = []
        var words = 0
        for block in document.blocks where block.rewritable {
            let count = TextStats.words(in: block.plainText)
            if !current.isEmpty, words >= minimum || words + count > maximum {
                out.append(current)
                current = []
                words = 0
            }
            current.append(block.id)
            words += count
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}

/// Cleans the model's text: long/medium dashes used as punctuation become commas, spacing normalized.
/// Placeholders (which protect numeric ranges) are not touched.
enum PostProcessor {
    static func clean(_ text: String) -> String {
        // Work only between placeholders.
        var out = ""
        var cursor = text.startIndex
        // A dash opens a dialogue line only at the start of a paragraph (right after its anchor).
        var startsParagraph = true
        for hit in Placeholders.occurrences(in: text) {
            let before = text[text.startIndex..<hit.range.lowerBound].last { $0 != " " }
            out += cleanPlain(String(text[cursor..<hit.range.lowerBound]), startsParagraph: startsParagraph)
            out += text[hit.range]
            cursor = hit.range.upperBound
            startsParagraph = before == nil || before == "\n"
        }
        out += cleanPlain(String(text[cursor...]), startsParagraph: startsParagraph)
        return out
    }

    static func cleanPlain(_ s: String, startsParagraph: Bool = true) -> String {
        s.components(separatedBy: "\n").enumerated()
            .map { cleanLine($1, mayBeDialogue: $0 > 0 || startsParagraph) }
            .joined(separator: "\n")
    }

    private static func cleanLine(_ line: String, mayBeDialogue: Bool) -> String {
        var leading = ""
        var t = line
        var dialogue = false
        if mayBeDialogue {
            leading = String(line.prefix { $0 == " " })
            t = String(line.dropFirst(leading.count))
            dialogue = t.hasPrefix("— ") || t.hasPrefix("– ")
            if dialogue { t = String(t.dropFirst(2)) }
        }
        func replace(_ pattern: String, _ template: String) {
            t = t.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        // "Москва — это столица": a comma would be a mistake here, people type a hyphen.
        replace(#"\s+[—–]\s+(?=(?:это|вот|значит)(?!\p{L}))"#, " - ")
        replace(#"\s+[—–]\s+"#, ", ")
        replace(#"(?<=\p{L})[—–](?=\p{L})"#, "-")
        replace(#"\s*[—–]\s*"#, ", ")
        replace(#",\s*,"#, ",")
        replace(#",\s*([.!?;:])"#, "$1")
        replace(#"[ \t]{2,}"#, " ")
        replace(#" +([,.;:!?…])"#, "$1")
        return leading + (dialogue ? "— " + t : t)
    }
}
