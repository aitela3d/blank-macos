import Foundation

/// Where a text came from.
enum TextSourceFormat: String, Codable, Sendable, CaseIterable {
    case pasted, txt, md, docx, epub, pdf

    init?(url: URL) {
        switch url.pathExtension.lowercased() {
        case "txt", "text": self = .txt
        case "md", "markdown": self = .md
        case "docx": self = .docx
        case "epub": self = .epub
        case "pdf": self = .pdf
        default: return nil
        }
    }

    var label: String {
        switch self {
        case .pasted: "TXT"
        default: rawValue.uppercased()
        }
    }
}

/// Export targets.
enum TextExportFormat: String, Codable, Sendable, CaseIterable, Identifiable {
    case txt, md, docx, pdf, epub

    var id: String { rawValue }
    var label: String { rawValue.uppercased() }
    var fileExtension: String { rawValue }

    /// Default export for a source: same format; PDF → DOCX.
    static func defaultFor(_ source: TextSourceFormat) -> TextExportFormat {
        switch source {
        case .pasted, .txt: .txt
        case .md: .md
        case .docx, .pdf: .docx
        case .epub: .epub
        }
    }

    static func available(for source: TextSourceFormat) -> [TextExportFormat] {
        source == .epub ? [.epub, .docx, .txt, .md, .pdf] : [.txt, .md, .docx, .pdf]
    }
}

/// One block of a document. Inline structure that must survive a rewrite (format changes, images,
/// links, line breaks…) is kept as private-use characters `StructureToken` inside `text`.
struct TextBlock: Codable, Sendable, Identifiable, Equatable {
    enum Role: Codable, Sendable, Equatable {
        case paragraph
        case heading(Int)
        case listItem
        case quote
        /// Not rewritten: code, tables, images…
        case verbatim
        case image
    }

    var id: Int
    var role: Role
    var text: String
    var rewritable: Bool
    /// Markdown prefix kept outside the rewritten text ("## ", "- ", "1. ").
    var prefix: String = ""
    /// What the structure tokens look like in plain text: link text, tabs, line breaks (nil = nothing).
    var shown: [Int: String]?
    /// Rewritten text (same token convention); nil until rewritten.
    var rewritten: String?
    /// Status after a rewrite attempt.
    var failed = false
    /// JPEG bytes for image blocks (PDF import → DOCX export).
    var imageData: Data?
    /// DOCX/EPUB: package part and paragraph ordinal inside it (to write the text back in place).
    var part: String?
    var ordinal: Int?

    /// Readable text: structure tokens replaced by their own text or removed.
    var plainText: String { StructureToken.reveal(text, shown) }
    var plainRewritten: String? { rewritten.map { StructureToken.reveal($0, shown) } }
    var plainFinal: String { plainRewritten ?? plainText }
}

/// Private-use characters that stand for inline structure inside block text.
enum StructureToken {
    static let base: UInt32 = 0xE000
    static let limit: UInt32 = 0xF8FF

    static func make(_ index: Int) -> Character {
        Character(Unicode.Scalar(base + UInt32(index)) ?? "\u{E000}")
    }

    static func index(of scalar: Unicode.Scalar) -> Int? {
        let v = scalar.value
        guard v >= base, v <= limit else { return nil }
        return Int(v - base)
    }

    static func isToken(_ c: Character) -> Bool {
        c.unicodeScalars.count == 1 && c.unicodeScalars.first.flatMap(index(of:)) != nil
    }

    static func strip(_ s: String) -> String {
        String(s.filter { !isToken($0) })
    }

    static func reveal(_ s: String, _ shown: [Int: String]?) -> String {
        guard let shown, !shown.isEmpty else { return strip(s) }
        var out = ""
        for character in s {
            if isToken(character) {
                if let index = character.unicodeScalars.first.flatMap(index(of:)), let text = shown[index] { out += text }
            } else {
                out.append(character)
            }
        }
        return out
    }

    /// Token indices in order of appearance.
    static func sequence(_ s: String) -> [Int] {
        s.unicodeScalars.compactMap(index(of:))
    }
}

/// A loaded document ready for rewriting and export.
struct TextDocument: Codable, Sendable, Equatable {
    var source: TextSourceFormat
    /// File name; empty for a pasted text.
    var sourceName: String
    var blocks: [TextBlock]
    var warnings: [Phrase] = []

    var displayName: String { Self.displayName(sourceName) }

    /// Earlier versions saved the words "Pasted text" in the language of that moment.
    static func displayName(_ sourceName: String) -> String {
        let isPasted = sourceName.isEmpty || Localizer.shared.translations(of: "text.pasted.name").contains(sourceName)
        return isPasted ? L("text.pasted.name") : sourceName
    }

    var rewritableBlocks: [TextBlock] { blocks.filter(\.rewritable) }

    var wordCount: Int {
        rewritableBlocks.reduce(0) { $0 + TextStats.words(in: $1.plainText) }
    }

    var plainText: String {
        blocks.map { $0.prefix + $0.plainText }.joined(separator: "\n\n")
    }

    var resultText: String {
        blocks.map { $0.prefix + $0.plainFinal }.joined(separator: "\n\n")
    }

    /// Text for "Copy": every text block (images skipped), paragraphs separated by a blank line.
    func copyText(rewritten: Bool) -> String {
        blocks.filter { $0.role != .image }
            .map { $0.prefix + (rewritten ? $0.plainFinal : $0.plainText) }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
    }
}

enum TextStats {
    static func words(in text: String) -> Int {
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            count += 1
        }
        return count
    }
}

enum TextImportError: Error, LocalizedError, PhrasedError {
    case unreadable(String)
    case empty
    case unsupported
    case locked

    var phrase: Phrase {
        switch self {
        case .unreadable: Phrase("text.error.import")
        case .empty: Phrase("text.error.empty")
        case .unsupported: Phrase("text.error.format")
        case .locked: Phrase("text.error.pdf.locked")
        }
    }

    var errorDescription: String? {
        switch self {
        case let .unreadable(details): details
        case .empty: "No text found"
        case .unsupported: "Unsupported format"
        case .locked: "The PDF is protected with a password"
        }
    }
}
