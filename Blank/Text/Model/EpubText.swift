import Foundation

/// EPUB ⇄ blocks. Paragraph-like elements of the spine documents are rewritten in place; inline
/// markup (emphasis, links, images, line breaks) is kept as structure tokens; tables, code, navigation
/// and everything else stay byte-identical. The "mimetype" entry stays first and uncompressed.
enum EpubText {
    static let blockNames: Set<String> = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "li", "dt", "dd", "figcaption", "blockquote"]
    static let blockLevel: Set<String> = ["p", "div", "ul", "ol", "table", "li", "h1", "h2", "h3", "h4", "h5", "h6",
                                          "blockquote", "section", "figure", "pre", "dl", "article", "aside", "header", "footer"]
    static let excludedAncestors: Set<String> = ["table", "pre", "code", "script", "style", "nav", "svg", "math", "head"]

    static func localName(_ name: String) -> String {
        (name.split(separator: ":").last.map(String.init) ?? name).lowercased()
    }

    /// Content documents in reading order.
    static func spine(_ items: [ZipItem]) throws -> [String] {
        guard let container = items.first(where: { $0.path == "META-INF/container.xml" }) else {
            throw TextImportError.unreadable("META-INF/container.xml missing")
        }
        let containerXML = String(decoding: container.data, as: UTF8.self)
        guard let opfPath = firstMatch(#"full-path="([^"]+)""#, in: containerXML),
              let opf = items.first(where: { $0.path == opfPath }) else {
            throw TextImportError.unreadable("OPF package not found")
        }
        let base = (opfPath as NSString).deletingLastPathComponent
        let opfXML = String(decoding: opf.data, as: UTF8.self)
        var manifest: [String: String] = [:]
        if let regex = try? NSRegularExpression(pattern: #"<(?:\w+:)?item\b[^>]*>"#) {
            for match in regex.matches(in: opfXML, range: NSRange(opfXML.startIndex..., in: opfXML)) {
                guard let range = Range(match.range, in: opfXML) else { continue }
                let tag = String(opfXML[range])
                if let id = XMLTokenizer.attribute("id", in: tag), let href = XMLTokenizer.attribute("href", in: tag) {
                    let decoded = href.removingPercentEncoding ?? href
                    manifest[id] = base.isEmpty ? decoded : (base as NSString).appendingPathComponent(decoded)
                }
            }
        }
        var order: [String] = []
        if let regex = try? NSRegularExpression(pattern: #"<(?:\w+:)?itemref\b[^>]*>"#) {
            for match in regex.matches(in: opfXML, range: NSRange(opfXML.startIndex..., in: opfXML)) {
                guard let range = Range(match.range, in: opfXML) else { continue }
                if let idref = XMLTokenizer.attribute("idref", in: String(opfXML[range])), let path = manifest[idref] {
                    order.append((path as NSString).standardizingPath)
                }
            }
        }
        return order
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    // MARK: - Paragraphs

    /// Rewritable block elements of one XHTML document, in order.
    static func paragraphs(_ tokens: [XMLToken]) -> [StructuredParagraph] {
        var out: [StructuredParagraph] = []
        var stack: [String] = []
        var i = 0
        while i < tokens.count {
            switch tokens[i].kind {
            case let .start(name):
                let local = localName(name)
                if blockNames.contains(local), stack.allSatisfy({ !excludedAncestors.contains($0) }),
                   let end = XMLTokenizer.matchingEnd(tokens, from: i), !containsBlock(tokens, i + 1, end) {
                    out.append(parse(tokens, start: i, end: end, local: local))
                    i = end + 1
                    continue
                }
                stack.append(local)
            case let .end(name):
                let local = localName(name)
                if let last = stack.lastIndex(of: local) { stack.removeSubrange(last...) }
            default:
                break
            }
            i += 1
        }
        return out
    }

    private static func containsBlock(_ tokens: [XMLToken], _ from: Int, _ to: Int) -> Bool {
        guard from < to else { return false }
        return tokens[from..<to].contains { token in
            if case let .start(name) = token.kind { return blockLevel.contains(localName(name)) }
            return false
        }
    }

    private static func parse(_ tokens: [XMLToken], start: Int, end: Int, local: String) -> StructuredParagraph {
        var builder = ParagraphBuilder()
        if end > start + 1 {
            for token in tokens[(start + 1)..<end] {
                switch token.kind {
                case .text:
                    if let decoded = XMLTokenizer.decodeEntities(token.raw) {
                        builder.addText(decoded, format: "")
                    } else {
                        builder.addAtom(token.raw, wrap: nil)
                    }
                default:
                    builder.addAtom(token.raw, wrap: nil)
                }
            }
        }
        let role: TextBlock.Role = switch local {
        case "h1", "h2", "h3", "h4", "h5", "h6": .heading(Int(local.dropFirst()) ?? 2)
        case "li": .listItem
        case "blockquote": .quote
        default: .paragraph
        }
        let words = TextStats.words(in: StructureToken.strip(builder.text))
        return StructuredParagraph(startToken: start, endToken: end, prefix: tokens[start].raw, suffix: tokens[end].raw,
                                   atoms: builder.atoms, spanFormat: builder.spanFormat, text: builder.text,
                                   rewritable: words > 0 && builder.atoms.count <= 6000, role: role)
    }

    /// Line breaks and text with unknown entities; other tags have no text.
    static func shownText(_ xml: String) -> String {
        guard xml.hasPrefix("<") else { return xml }
        let name = xml.dropFirst().prefix { $0 != " " && $0 != ">" && $0 != "/" }
        return localName(String(name)) == "br" ? "\n" : ""
    }

    // MARK: - Load / export

    static func load(_ url: URL) throws -> TextDocument {
        let items: [ZipItem]
        do {
            items = try ZipPackage.read(url)
        } catch {
            throw TextImportError.unreadable(error.localizedDescription)
        }
        var blocks: [TextBlock] = []
        var warnings: [Phrase] = []
        for path in try spine(items) {
            guard let item = items.first(where: { $0.path == path }) else { continue }
            guard let tokens = try? XMLTokenizer.tokenize(String(decoding: item.data, as: UTF8.self)) else {
                warnings.append(Phrase("text.warning.epub.chapter", (path as NSString).lastPathComponent))
                continue
            }
            for (ordinal, paragraph) in paragraphs(tokens).enumerated() {
                let block = TextBlock(id: blocks.count, role: paragraph.role,
                                      text: paragraph.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                      rewritable: paragraph.rewritable, shown: paragraph.shown(shownText), part: path, ordinal: ordinal)
                guard !block.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                blocks.append(block)
            }
        }
        guard blocks.contains(where: \.rewritable) else { throw TextImportError.empty }
        return TextDocument(source: .epub, sourceName: url.lastPathComponent, blocks: blocks, warnings: warnings)
    }

    static func export(original: URL, document: TextDocument, to destination: URL) throws {
        var items = try ZipPackage.read(original)
        var byPart: [String: [Int: String]] = [:]
        for block in document.blocks {
            if let part = block.part, let ordinal = block.ordinal, let rewritten = block.rewritten {
                byPart[part, default: [:]][ordinal] = rewritten
            }
        }
        for index in items.indices {
            guard let rewrites = byPart[items[index].path] else { continue }
            let originalText = String(decoding: items[index].data, as: UTF8.self)
            let tokens = try XMLTokenizer.tokenize(originalText)
            var replacements: [(range: ClosedRange<Int>, xml: String)] = []
            for (ordinal, paragraph) in paragraphs(tokens).enumerated() {
                guard let newText = rewrites[ordinal] else { continue }
                // Leading/trailing whitespace of the original element content is kept outside the text.
                let original = paragraph.text
                let leading = String(original.prefix { $0.isWhitespace })
                let trailing = String(original.reversed().prefix { $0.isWhitespace }.reversed())
                if let xml = paragraph.rebuild(leading + newText + trailing, escape: XMLTokenizer.escapeText, span: { text, _ in text }) {
                    replacements.append((paragraph.startToken...paragraph.endToken, xml))
                }
            }
            let rebuilt = DocxText.apply(replacements, to: tokens)
            guard ContentVerifier.isWellFormedXML(Data(rebuilt.utf8)) else {
                throw TextImportError.unreadable("rebuilt \(items[index].path) is not well-formed")
            }
            items[index].data = Data(rebuilt.utf8)
        }
        // EPUB rule: "mimetype" first and stored.
        if let mimeIndex = items.firstIndex(where: { $0.path == "mimetype" }) {
            var mime = items.remove(at: mimeIndex)
            mime.stored = true
            items.insert(mime, at: 0)
        }
        try ZipPackage.write(items, to: destination)
    }
}
