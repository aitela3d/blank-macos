import Foundation

/// DOCX ⇄ blocks. Only paragraph text is rewritten in place; tables (and text inside them), styles,
/// images, charts, headers/footers and everything else are copied byte for byte.
enum DocxText {
    static let tableParents: Set<String> = ["w:tbl", "w:txbxContent", "w:p", "mc:Fallback"]
    static let trackedChanges: Set<String> = ["w:ins", "w:del", "w:moveFrom", "w:moveTo"]
    static let droppedMarkers: Set<String> = ["w:proofErr", "w:lastRenderedPageBreak"]

    /// Main document part path from the package relationships.
    static func mainPart(_ items: [ZipItem]) -> String {
        if let rels = items.first(where: { $0.path == "_rels/.rels" }) {
            let xml = String(decoding: rels.data, as: UTF8.self)
            if let regex = try? NSRegularExpression(pattern: #"<Relationship\b[^>]*officeDocument"[^>]*Target="/?([^"]+)""#),
               let match = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
               let range = Range(match.range(at: 1), in: xml) {
                return String(xml[range])
            }
            if let regex = try? NSRegularExpression(pattern: #"<Relationship\b[^>]*Target="/?([^"]+)"[^>]*officeDocument"#),
               let match = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
               let range = Range(match.range(at: 1), in: xml) {
                return String(xml[range])
            }
        }
        return "word/document.xml"
    }

    // MARK: - Discovery

    enum Element {
        case paragraph(StructuredParagraph)
        case table(text: String)
    }

    /// Paragraphs (outside tables) and top-level tables, in document order.
    static func elements(_ tokens: [XMLToken]) -> [Element] {
        var out: [Element] = []
        var stack: [String] = []
        var i = 0
        while i < tokens.count {
            let token = tokens[i]
            switch token.kind {
            case .start("w:tbl") where !stack.contains("w:tbl"):
                let end = XMLTokenizer.matchingEnd(tokens, from: i) ?? i
                out.append(.table(text: tableText(tokens[i...end])))
                i = end + 1
                continue
            case .start("w:p") where stack.allSatisfy({ !tableParents.contains($0) }):
                let end = XMLTokenizer.matchingEnd(tokens, from: i) ?? i
                out.append(.paragraph(parseParagraph(tokens, start: i, end: end)))
                i = end + 1
                continue
            case let .start(name):
                stack.append(name)
            case let .end(name):
                if let last = stack.lastIndex(of: name) { stack.removeSubrange(last...) }
            default:
                break
            }
            i += 1
        }
        return out
    }

    private static func tableText(_ tokens: ArraySlice<XMLToken>) -> String {
        var cells: [String] = []
        var current = ""
        var inText = false
        for token in tokens {
            switch token.kind {
            case .start("w:t"): inText = true
            case .end("w:t"): inText = false
            case .end("w:tc"):
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            case .end("w:tr"):
                cells.append("\n")
            case .text where inText:
                current += XMLTokenizer.decodeEntities(token.raw) ?? token.raw
            default: break
            }
        }
        return cells.joined(separator: " | ").replacingOccurrences(of: " | \n | ", with: "\n")
            .replacingOccurrences(of: " | \n", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func raw(_ tokens: [XMLToken], _ range: ClosedRange<Int>) -> String {
        tokens[range].map(\.raw).joined()
    }

    static func parseParagraph(_ tokens: [XMLToken], start: Int, end: Int) -> StructuredParagraph {
        var prefix = tokens[start].raw
        var j = start + 1
        var pPr = ""
        // Skip insignificant whitespace before properties.
        while j < end, case .text = tokens[j].kind, tokens[j].raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { j += 1 }
        if j < end, case .start("w:pPr") = tokens[j].kind, let pEnd = XMLTokenizer.matchingEnd(tokens, from: j) {
            pPr = raw(tokens, j...pEnd)
            prefix += pPr
            j = pEnd + 1
        }
        var builder = ParagraphBuilder()
        var rewritable = true
        var fieldRaw: String?
        var fieldDepth = 0

        while j < end {
            let token = tokens[j]
            let elementEnd = XMLTokenizer.matchingEnd(tokens, from: j) ?? j
            switch token.kind {
            case .text:
                // Whitespace between elements; text outside runs is not valid WordprocessingML.
                j += 1
                continue
            case let .empty(name) where droppedMarkers.contains(name):
                j += 1
                continue
            case .start("w:r"):
                let runRaw = raw(tokens, j...elementEnd)
                // Complex fields (begin … end) span several runs: keep them as one atom.
                let fieldBegins = runRaw.contains("w:fldCharType=\"begin\"")
                let fieldEnds = runRaw.contains("w:fldCharType=\"end\"")
                if fieldRaw != nil || fieldBegins {
                    fieldRaw = (fieldRaw ?? "") + runRaw
                    fieldDepth += (fieldBegins ? 1 : 0) - (fieldEnds ? 1 : 0)
                    if fieldDepth <= 0, let field = fieldRaw {
                        builder.addAtom(field, wrap: nil)
                        fieldRaw = nil
                        fieldDepth = 0
                    }
                } else if !parseRun(tokens, start: j, end: elementEnd, into: &builder) {
                    builder.addAtom(runRaw, wrap: nil)
                }
            case let .start(name), let .empty(name):
                if trackedChanges.contains(name) { rewritable = false }
                let elementRaw = raw(tokens, j...elementEnd)
                if fieldRaw != nil {
                    fieldRaw = (fieldRaw ?? "") + elementRaw
                } else {
                    builder.addAtom(elementRaw, wrap: nil)
                }
            default:
                break
            }
            j = elementEnd + 1
        }
        if let field = fieldRaw { builder.addAtom(field, wrap: nil) }

        let plain = StructureToken.strip(builder.text)
        if TextStats.words(in: plain) == 0 || builder.atoms.count > 6000 { rewritable = false }
        return StructuredParagraph(
            startToken: start, endToken: end, prefix: prefix, suffix: tokens[end].raw,
            atoms: builder.atoms, spanFormat: builder.spanFormat, text: builder.text,
            rewritable: rewritable, role: role(pPr)
        )
    }

    /// Adds a run's text and inline atoms. Returns false if the run should be kept whole.
    private static func parseRun(_ tokens: [XMLToken], start: Int, end: Int, into builder: inout ParagraphBuilder) -> Bool {
        var k = start + 1
        var rPr = ""
        while k < end, case .text = tokens[k].kind { k += 1 }
        if k < end, case .start("w:rPr") = tokens[k].kind, let rEnd = XMLTokenizer.matchingEnd(tokens, from: k) {
            rPr = raw(tokens, k...rEnd)
            k = rEnd + 1
        } else if k < end, case .empty("w:rPr") = tokens[k].kind {
            rPr = tokens[k].raw
            k += 1
        }
        var pieces: [(text: String?, atom: String?)] = []
        while k < end {
            let token = tokens[k]
            let elementEnd = XMLTokenizer.matchingEnd(tokens, from: k) ?? k
            switch token.kind {
            case .text:
                break
            case .start("w:t"):
                var content = ""
                if elementEnd > k + 1 {
                    for inner in tokens[(k + 1)..<elementEnd] {
                        guard case .text = inner.kind, let decoded = XMLTokenizer.decodeEntities(inner.raw) else { return false }
                        content += decoded
                    }
                }
                pieces.append((content, nil))
            case .empty("w:t"):
                break
            case let .empty(name) where droppedMarkers.contains(name):
                break
            case .start, .empty:
                pieces.append((nil, raw(tokens, k...elementEnd)))
            default:
                return false
            }
            k = elementEnd + 1
        }
        for piece in pieces {
            if let text = piece.text {
                builder.addText(text, format: rPr)
            } else if let atom = piece.atom {
                builder.addAtom(atom, wrap: rPr)
            }
        }
        return true
    }

    private static func role(_ pPr: String) -> TextBlock.Role {
        if let style = XMLTokenizer.attribute("w:val", in: pPr.components(separatedBy: "<w:pStyle").dropFirst().first.map { "<w:pStyle" + $0 } ?? "") {
            let lower = style.lowercased()
            if lower == "title" { return .heading(1) }
            if lower.hasPrefix("heading"), let level = Int(lower.dropFirst("heading".count)) { return .heading(level) }
            if lower.contains("quote") { return .quote }
        }
        if pPr.contains("<w:numPr") { return .listItem }
        return .paragraph
    }

    // MARK: - Plain text of the structure

    /// Elements whose text is not part of the readable text: pictures, text boxes, deleted text, field codes.
    private static let silent: Set<String> = ["w:drawing", "w:pict", "w:object", "mc:AlternateContent", "w:del", "w:moveFrom",
                                              "w:instrText", "w:delText", "w:rPr", "w:pPr"]

    /// Text of a link, a field, a tab, a line break… (empty for everything else).
    static func shownText(_ xml: String) -> String {
        guard let tokens = try? XMLTokenizer.tokenize(xml) else { return "" }
        var out = ""
        var skipped = 0
        var inText = false
        for token in tokens {
            switch token.kind {
            case let .start(name) where silent.contains(name): skipped += 1
            case let .end(name) where silent.contains(name): skipped -= 1
            case _ where skipped > 0: break
            case .start("w:t"), .start("m:t"): inText = true
            case .end("w:t"), .end("m:t"): inText = false
            case .text where inText: out += XMLTokenizer.decodeEntities(token.raw) ?? ""
            case .empty("w:tab"), .empty("w:ptab"): out += "\t"
            case .empty("w:br"), .empty("w:cr"):
                // Page and column breaks are layout, not text.
                if !["page", "column"].contains(XMLTokenizer.attribute("w:type", in: token.raw)) { out += "\n" }
            case .empty("w:noBreakHyphen"): out += "-"
            default: break
            }
        }
        return out
    }

    private static func isTracked(_ paragraph: StructuredParagraph) -> Bool {
        paragraph.atoms.contains { atom in
            guard case let .raw(xml, _) = atom else { return false }
            let name = xml.dropFirst().prefix { $0 != " " && $0 != ">" && $0 != "/" }
            return trackedChanges.contains(String(name))
        }
    }

    // MARK: - Load / export

    static func load(_ url: URL) throws -> TextDocument {
        let items: [ZipItem]
        do {
            items = try ZipPackage.read(url)
        } catch {
            throw TextImportError.unreadable(error.localizedDescription)
        }
        let part = mainPart(items)
        guard let main = items.first(where: { $0.path == part }) else { throw TextImportError.unreadable("no \(part)") }
        let tokens: [XMLToken]
        do {
            tokens = try XMLTokenizer.tokenize(String(decoding: main.data, as: UTF8.self))
        } catch {
            throw TextImportError.unreadable("document.xml is not valid XML")
        }
        var blocks: [TextBlock] = []
        var ordinal = 0
        var hasTracked = false
        for element in elements(tokens) {
            switch element {
            case let .paragraph(paragraph):
                let block = TextBlock(id: blocks.count, role: paragraph.role, text: paragraph.text, rewritable: paragraph.rewritable,
                                      shown: paragraph.shown(shownText), part: part, ordinal: ordinal)
                if !block.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    blocks.append(block)
                    if isTracked(paragraph) { hasTracked = true }
                }
                ordinal += 1
            case let .table(text):
                if !text.isEmpty {
                    blocks.append(TextBlock(id: blocks.count, role: .verbatim, text: text, rewritable: false))
                }
            }
        }
        guard blocks.contains(where: \.rewritable) else { throw TextImportError.empty }
        var document = TextDocument(source: .docx, sourceName: url.lastPathComponent, blocks: blocks)
        if hasTracked {
            document.warnings.append(Phrase("text.warning.docx.tracked"))
        }
        return document
    }

    /// Writes `document` into a copy of the original package: rewritten paragraphs replaced in place,
    /// everything else unchanged. Core/app properties are emptied (no author or edit times).
    static func export(original: URL, document: TextDocument, to destination: URL) throws {
        var items = try ZipPackage.read(original)
        let part = mainPart(items)
        guard let index = items.firstIndex(where: { $0.path == part }) else { throw TextImportError.unreadable("no \(part)") }
        let tokens = try XMLTokenizer.tokenize(String(decoding: items[index].data, as: UTF8.self))
        var rewrittenByOrdinal: [Int: String] = [:]
        for block in document.blocks where block.part == part {
            if let ordinal = block.ordinal, let rewritten = block.rewritten { rewrittenByOrdinal[ordinal] = rewritten }
        }
        var replacements: [(range: ClosedRange<Int>, xml: String)] = []
        var ordinal = 0
        for element in elements(tokens) {
            guard case let .paragraph(paragraph) = element else { continue }
            if let newText = rewrittenByOrdinal[ordinal],
               let xml = paragraph.rebuild(newText, escape: XMLTokenizer.escapeText, span: { text, rPr in
                   "<w:r>" + rPr + "<w:t xml:space=\"preserve\">" + text + "</w:t></w:r>"
               }) {
                replacements.append((paragraph.startToken...paragraph.endToken, xml))
            }
            ordinal += 1
        }
        items[index].data = Data(apply(replacements, to: tokens).utf8)
        for i in items.indices {
            if items[i].path == "docProps/core.xml" { items[i].data = Data(OfficeCleaner.emptyCore.utf8) }
            if items[i].path == "docProps/app.xml" { items[i].data = Data(OfficeCleaner.emptyApp.utf8) }
        }
        guard ContentVerifier.isWellFormedXML(items[index].data) else {
            throw TextImportError.unreadable("rebuilt document.xml is not well-formed")
        }
        try ZipPackage.write(items, to: destination)
    }

    /// Joins tokens, substituting replaced ranges.
    static func apply(_ replacements: [(range: ClosedRange<Int>, xml: String)], to tokens: [XMLToken]) -> String {
        var out = ""
        var i = 0
        var pending = replacements.sorted { $0.range.lowerBound < $1.range.lowerBound }[...]
        while i < tokens.count {
            if let next = pending.first, next.range.lowerBound == i {
                out += next.xml
                i = next.range.upperBound + 1
                pending = pending.dropFirst()
            } else {
                out += tokens[i].raw
                i += 1
            }
        }
        return out
    }
}
