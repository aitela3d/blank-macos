import Foundation

/// Byte-preserving XML tokenizer: concatenating the raw tokens gives back the exact input.
/// Used to rewrite only selected paragraphs of DOCX/EPUB files and keep everything else intact.
struct XMLToken: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case start(String)
        case end(String)
        case empty(String)
        case text
        /// Comment, CDATA, processing instruction, doctype.
        case other
    }

    let kind: Kind
    let raw: String

    var name: String? {
        switch kind {
        case let .start(n), let .end(n), let .empty(n): n
        default: nil
        }
    }
}

enum XMLTokenizer {
    enum TokenizerError: Error { case malformed(Int) }

    static func tokenize(_ xml: String) throws -> [XMLToken] {
        var tokens: [XMLToken] = []
        let chars = Array(xml.utf8)
        var i = 0
        var textStart = 0

        func flushText(upTo end: Int) {
            if end > textStart {
                tokens.append(XMLToken(kind: .text, raw: String(decoding: chars[textStart..<end], as: UTF8.self)))
            }
        }
        func starts(_ s: String, at index: Int) -> Bool {
            let bytes = Array(s.utf8)
            guard index + bytes.count <= chars.count else { return false }
            return Array(chars[index..<(index + bytes.count)]) == bytes
        }
        func find(_ s: String, from index: Int) -> Int? {
            let bytes = Array(s.utf8)
            var j = index
            while j + bytes.count <= chars.count {
                if chars[j] == bytes[0], Array(chars[j..<(j + bytes.count)]) == bytes { return j }
                j += 1
            }
            return nil
        }

        while i < chars.count {
            guard chars[i] == UInt8(ascii: "<") else {
                i += 1
                continue
            }
            flushText(upTo: i)
            var end: Int
            if starts("<!--", at: i) {
                guard let close = find("-->", from: i + 4) else { throw TokenizerError.malformed(i) }
                end = close + 3
                tokens.append(XMLToken(kind: .other, raw: String(decoding: chars[i..<end], as: UTF8.self)))
            } else if starts("<![CDATA[", at: i) {
                guard let close = find("]]>", from: i + 9) else { throw TokenizerError.malformed(i) }
                end = close + 3
                tokens.append(XMLToken(kind: .other, raw: String(decoding: chars[i..<end], as: UTF8.self)))
            } else if starts("<?", at: i) {
                guard let close = find("?>", from: i + 2) else { throw TokenizerError.malformed(i) }
                end = close + 2
                tokens.append(XMLToken(kind: .other, raw: String(decoding: chars[i..<end], as: UTF8.self)))
            } else if starts("<!", at: i) {
                // DOCTYPE (may contain an internal subset in brackets).
                var j = i + 2
                var depth = 0
                while j < chars.count {
                    if chars[j] == UInt8(ascii: "[") { depth += 1 }
                    if chars[j] == UInt8(ascii: "]") { depth -= 1 }
                    if chars[j] == UInt8(ascii: ">"), depth <= 0 { break }
                    j += 1
                }
                guard j < chars.count else { throw TokenizerError.malformed(i) }
                end = j + 1
                tokens.append(XMLToken(kind: .other, raw: String(decoding: chars[i..<end], as: UTF8.self)))
            } else {
                // Tag: find '>' outside quotes.
                var j = i + 1
                var quote: UInt8?
                while j < chars.count {
                    let c = chars[j]
                    if let q = quote {
                        if c == q { quote = nil }
                    } else if c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") {
                        quote = c
                    } else if c == UInt8(ascii: ">") {
                        break
                    }
                    j += 1
                }
                guard j < chars.count else { throw TokenizerError.malformed(i) }
                end = j + 1
                let raw = String(decoding: chars[i..<end], as: UTF8.self)
                let isEnd = chars[i + 1] == UInt8(ascii: "/")
                let isEmpty = chars[j - 1] == UInt8(ascii: "/")
                let nameStart = isEnd ? i + 2 : i + 1
                var k = nameStart
                while k < j, !isSpaceOrTagEnd(chars[k]) { k += 1 }
                let name = String(decoding: chars[nameStart..<k], as: UTF8.self)
                guard !name.isEmpty else { throw TokenizerError.malformed(i) }
                let kind: XMLToken.Kind = isEnd ? .end(name) : (isEmpty ? .empty(name) : .start(name))
                tokens.append(XMLToken(kind: kind, raw: raw))
            }
            i = end
            textStart = i
        }
        flushText(upTo: chars.count)
        return tokens
    }

    private static func isSpaceOrTagEnd(_ c: UInt8) -> Bool {
        c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == UInt8(ascii: "/") || c == UInt8(ascii: ">")
    }

    /// Index of the token that closes the element opened at `start` (or `start` itself for empty tags).
    static func matchingEnd(_ tokens: [XMLToken], from start: Int) -> Int? {
        guard case let .start(name) = tokens[start].kind else { return start }
        var depth = 0
        var i = start
        while i < tokens.count {
            switch tokens[i].kind {
            case let .start(n) where n == name: depth += 1
            case let .end(n) where n == name:
                depth -= 1
                if depth == 0 { return i }
            default: break
            }
            i += 1
        }
        return nil
    }

    // MARK: - Entities

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "mdash": "—", "ndash": "–",
        "hellip": "…", "laquo": "«", "raquo": "»", "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’", "bdquo": "„",
        "copy": "©", "reg": "®", "trade": "™", "shy": "\u{00AD}", "thinsp": "\u{2009}", "ensp": "\u{2002}",
        "emsp": "\u{2003}", "middot": "·", "deg": "°", "times": "×", "minus": "−", "euro": "€", "sect": "§",
    ]

    /// Decodes character references. Returns nil when an unknown named entity is present.
    static func decodeEntities(_ s: String) -> String? {
        guard s.contains("&") else { return s }
        var out = ""
        var index = s.startIndex
        while index < s.endIndex {
            let c = s[index]
            if c == "&", let semi = s[index...].firstIndex(of: ";"), s.distance(from: index, to: semi) <= 10 {
                let entity = String(s[s.index(after: index)..<semi])
                if entity.hasPrefix("#x") || entity.hasPrefix("#X"), let v = UInt32(entity.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) {
                    out.unicodeScalars.append(u)
                } else if entity.hasPrefix("#"), let v = UInt32(entity.dropFirst()), let u = Unicode.Scalar(v) {
                    out.unicodeScalars.append(u)
                } else if let value = named[entity] {
                    out += value
                } else {
                    return nil
                }
                index = s.index(after: semi)
            } else {
                out.append(c)
                index = s.index(after: index)
            }
        }
        return out
    }

    static func escapeText(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Value of an attribute in a raw start tag.
    static func attribute(_ name: String, in rawTag: String) -> String? {
        let pattern = "\\s" + NSRegularExpression.escapedPattern(for: name) + "\\s*=\\s*(\"([^\"]*)\"|'([^']*)')"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: rawTag, range: NSRange(rawTag.startIndex..., in: rawTag)) else { return nil }
        for group in [2, 3] {
            if let range = Range(match.range(at: group), in: rawTag) { return String(rawTag[range]) }
        }
        return nil
    }
}
