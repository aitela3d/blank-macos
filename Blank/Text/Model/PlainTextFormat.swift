import Foundation

/// TXT / Markdown / pasted text: parsing into blocks and writing back.
enum PlainTextFormat {
    /// Reads a text file trying UTF-8, UTF-16 (BOM), Windows-1251, Mac Cyrillic, Latin-1.
    static func readText(_ url: URL) throws -> String {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw TextImportError.unreadable(error.localizedDescription)
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let s = String(data: data, encoding: .utf16) { return s }
        if let s = String(data: data, encoding: .utf8) { return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s }
        for encoding in [String.Encoding.windowsCP1251, .macOSRoman, .isoLatin1] {
            if let s = String(data: data, encoding: encoding) { return s }
        }
        throw TextImportError.unreadable("Unknown text encoding")
    }

    /// Splits text into blocks. Markdown structure (headings, lists, quotes, fenced code, tables) is
    /// recognized; code and tables are kept verbatim.
    static func parse(_ raw: String, markdown: Bool) -> [TextBlock] {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = text.components(separatedBy: "\n")
        var blocks: [TextBlock] = []
        var paragraph: [String] = []
        var index = 0

        func add(_ role: TextBlock.Role, _ body: String, prefix: String = "", rewritable: Bool = true) {
            let trimmed = body.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty || !rewritable else { return }
            blocks.append(TextBlock(id: blocks.count, role: role, text: rewritable ? trimmed : body,
                                    rewritable: rewritable && TextStats.words(in: trimmed) > 0, prefix: prefix))
        }
        func flush() {
            if !paragraph.isEmpty {
                add(.paragraph, paragraph.joined(separator: " "))
                paragraph.removeAll()
            }
        }

        // Plain text with no blank lines at all: one paragraph per line.
        let hasBlankLines = lines.contains { $0.trimmingCharacters(in: .whitespaces).isEmpty }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flush()
                index += 1
                continue
            }
            if markdown {
                if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                    flush()
                    let fence = String(trimmed.prefix(3))
                    var code = [line]
                    index += 1
                    while index < lines.count {
                        code.append(lines[index])
                        if lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { index += 1; break }
                        index += 1
                    }
                    add(.verbatim, code.joined(separator: "\n"), rewritable: false)
                    continue
                }
                if trimmed.hasPrefix("|") {
                    flush()
                    var table: [String] = []
                    while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                        table.append(lines[index])
                        index += 1
                    }
                    add(.verbatim, table.joined(separator: "\n"), rewritable: false)
                    continue
                }
                if let heading = trimmed.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                    flush()
                    let level = trimmed[heading].filter { $0 == "#" }.count
                    add(.heading(level), String(trimmed[heading.upperBound...]), prefix: String(repeating: "#", count: level) + " ")
                    index += 1
                    continue
                }
                if let bullet = trimmed.range(of: #"^([-*+]|\d{1,3}[.)])\s+"#, options: .regularExpression) {
                    flush()
                    add(.listItem, String(trimmed[bullet.upperBound...]), prefix: String(trimmed[bullet]))
                    index += 1
                    continue
                }
                if trimmed.hasPrefix(">") {
                    flush()
                    add(.quote, String(trimmed.drop { $0 == ">" || $0 == " " }), prefix: "> ")
                    index += 1
                    continue
                }
                if trimmed.range(of: #"^!\[[^\]]*\]\([^)]*\)$"#, options: .regularExpression) != nil {
                    flush()
                    add(.image, trimmed, rewritable: false)
                    index += 1
                    continue
                }
            }
            if hasBlankLines {
                paragraph.append(trimmed)
            } else {
                add(.paragraph, trimmed)
            }
            index += 1
        }
        flush()
        return blocks.enumerated().map { offset, block in
            var b = block
            b.id = offset
            return b
        }
    }

    static func load(_ url: URL, format: TextSourceFormat) throws -> TextDocument {
        let text = try readText(url)
        let blocks = parse(text, markdown: format == .md)
        guard blocks.contains(where: \.rewritable) else { throw TextImportError.empty }
        return TextDocument(source: format, sourceName: url.lastPathComponent, blocks: blocks)
    }

    static func pasted(_ text: String) -> TextDocument? {
        let blocks = parse(text, markdown: true)
        guard blocks.contains(where: \.rewritable) else { return nil }
        return TextDocument(source: .pasted, sourceName: "", blocks: blocks)
    }

    // MARK: - Writing

    static func plainText(_ document: TextDocument) -> String {
        document.blocks.map(\.plainFinal).joined(separator: "\n\n") + "\n"
    }

    static func markdown(_ document: TextDocument) -> String {
        document.blocks.map { block -> String in
            let body = switch block.role {
            case .verbatim: block.plainFinal
            case .heading: block.plainFinal.replacingOccurrences(of: "\n", with: " ")
            // Two spaces at the end of a line keep a line break in Markdown.
            default: block.plainFinal.replacingOccurrences(of: "\n", with: "  \n")
            }
            switch block.role {
            case let .heading(level):
                return block.prefix.isEmpty ? String(repeating: "#", count: min(max(level, 1), 6)) + " " + body : block.prefix + body
            case .listItem:
                return (block.prefix.isEmpty ? "- " : block.prefix) + body
            case .quote:
                return "> " + body
            case .image where block.imageData != nil:
                return ""
            default:
                return block.prefix + body
            }
        }.filter { !$0.isEmpty }.joined(separator: "\n\n") + "\n"
    }
}
