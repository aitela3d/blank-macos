import Foundation

/// SVG cleaning. Removes what editors and exporters leave behind (comments, `<metadata>`,
/// Inkscape/Sodipodi attributes with file paths and names, Illustrator private data) and the
/// document title and description. Everything that draws stays byte-identical; the caller checks
/// the result by rendering it.
enum SVGCleaner {
    /// Attribute prefixes of editor-only data (never rendered).
    static let editorPrefixes = ["inkscape:", "sodipodi:"]

    static func clean(_ data: Data) throws -> Data {
        guard let xml = String(data: data, encoding: .utf8) else {
            throw CleanError(Phrase("clean.error.svg.read"), details: "not UTF-8")
        }
        let tokens: [XMLToken]
        do {
            tokens = try XMLTokenizer.tokenize(xml)
        } catch {
            throw CleanError(Phrase("clean.error.svg.read"), details: String(describing: error))
        }
        var out = ""
        var depth = 0
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            switch token.kind {
            case .other:
                // Comments go (exporter stamps like "Generator: Adobe Illustrator"); CDATA, PIs and doctype stay.
                if !token.raw.hasPrefix("<!--") { out += token.raw }
            case let .start(name):
                if removesElement(name, depth: depth) {
                    guard let end = XMLTokenizer.matchingEnd(tokens, from: index) else {
                        throw CleanError(Phrase("clean.error.svg.read"), details: "unclosed <\(name)>")
                    }
                    index = end
                } else {
                    out += stripAttributes(token.raw, root: depth == 0)
                    depth += 1
                }
            case let .empty(name):
                if !removesElement(name, depth: depth) {
                    out += stripAttributes(token.raw, root: depth == 0)
                }
            case .end:
                depth -= 1
                out += token.raw
            case .text:
                out += token.raw
            }
            index += 1
        }
        return Data(out.utf8)
    }

    /// Elements that carry no drawing: metadata, editor views, Illustrator private data, and the
    /// document-level title and description (direct children of the root).
    static func removesElement(_ name: String, depth: Int) -> Bool {
        let local = name.split(separator: ":").last.map(String.init) ?? name
        let isSVGNamespace = !name.contains(":") || name.hasPrefix("svg:")
        if isSVGNamespace && local == "metadata" { return true }
        if name == "sodipodi:namedview" || name == "i:pgf" { return true }
        if depth == 1, isSVGNamespace, local == "title" || local == "desc" { return true }
        return false
    }

    static func stripAttributes(_ raw: String, root: Bool) -> String {
        filterAttributes(raw) { name in
            if editorPrefixes.contains(where: { name.hasPrefix($0) }) { return true }
            return root && (name == "aria-label" || name == "aria-description")
        }
    }

    /// Removes attributes for which `drop` is true, keeping every other byte of the tag. A tag it
    /// cannot parse is returned unchanged.
    static func filterAttributes(_ raw: String, drop: (String) -> Bool) -> String {
        let chars = Array(raw)
        guard chars.first == "<" else { return raw }
        var i = 1
        while i < chars.count, !chars[i].isWhitespace, chars[i] != ">", chars[i] != "/" { i += 1 }
        var out = String(chars[0..<i])
        var changed = false
        while i < chars.count {
            let spaceStart = i
            while i < chars.count, chars[i].isWhitespace { i += 1 }
            if i >= chars.count || chars[i] == ">" || chars[i] == "/" {
                out += String(chars[spaceStart...])
                break
            }
            let nameStart = i
            while i < chars.count, !chars[i].isWhitespace, chars[i] != "=", chars[i] != ">", chars[i] != "/" { i += 1 }
            let name = String(chars[nameStart..<i])
            var j = i
            while j < chars.count, chars[j].isWhitespace { j += 1 }
            guard j < chars.count, chars[j] == "=" else { return raw }
            j += 1
            while j < chars.count, chars[j].isWhitespace { j += 1 }
            guard j < chars.count, chars[j] == "\"" || chars[j] == "'" else { return raw }
            let quote = chars[j]
            j += 1
            while j < chars.count, chars[j] != quote { j += 1 }
            guard j < chars.count else { return raw }
            j += 1
            if drop(name) {
                changed = true
            } else {
                out += String(chars[spaceStart..<j])
            }
            i = j
        }
        return changed ? out : raw
    }
}
