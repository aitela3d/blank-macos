import Foundation

/// A paragraph of a DOCX/EPUB part, decomposed into text spans and structure atoms.
/// `text` contains one `StructureToken` per atom; spans between atoms keep their own formatting.
struct StructuredParagraph {
    enum Atom {
        /// Formatting changes here; nothing is written.
        case boundary
        /// Raw XML written back as is (image, link, tab, footnote…); optionally wrapped in a run.
        case raw(String, wrap: String?)
    }

    /// Token range of the whole paragraph element in the part.
    let startToken: Int
    let endToken: Int
    let prefix: String
    let suffix: String
    let atoms: [Atom]
    /// Formatting (raw run properties for DOCX, unused for EPUB) for each span; count = atoms + 1.
    let spanFormat: [String]
    let text: String
    let rewritable: Bool
    let role: TextBlock.Role

    /// Plain text of the atoms that have one, by token index (nil when there is none).
    func shown(_ textOf: (String) -> String) -> [Int: String]? {
        var out: [Int: String] = [:]
        for (index, atom) in atoms.enumerated() {
            guard case let .raw(xml, _) = atom else { continue }
            let text = textOf(xml)
            if !text.isEmpty { out[index] = text }
        }
        return out.isEmpty ? nil : out
    }

    /// Builds the paragraph XML from (rewritten) text. Nil if the structure tokens are not all present,
    /// exactly once and in the original order.
    func rebuild(_ newText: String, escape: (String) -> String, span: (String, String) -> String) -> String? {
        guard StructureToken.sequence(newText) == Array(0..<atoms.count) else { return nil }
        var spans: [String] = []
        var current = ""
        for character in newText {
            if StructureToken.isToken(character) {
                spans.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        spans.append(current)
        guard spans.count == atoms.count + 1 else { return nil }
        var out = prefix
        for index in 0...atoms.count {
            let piece = spans[index].replacingOccurrences(of: "\n", with: " ")
            if !piece.isEmpty {
                out += span(escape(piece), spanFormat[index])
            }
            if index < atoms.count, case let .raw(raw, wrap) = atoms[index] {
                if let wrap { out += "<w:r>" + wrap + raw + "</w:r>" } else { out += raw }
            }
        }
        return out + suffix
    }
}

/// Collects text pieces and atoms into a `StructuredParagraph`.
struct ParagraphBuilder {
    private(set) var text = ""
    private(set) var atoms: [StructuredParagraph.Atom] = []
    private(set) var spanFormat: [String] = [""]
    private var currentFormat: String?
    private var spanHasText = false

    /// Normalizes formatting so trivial differences (rsid attributes, whitespace) do not split spans.
    static func canonical(_ format: String) -> String {
        format.replacingOccurrences(of: #"\s+w:rsid[A-Za-z]*="[^"]*""#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    mutating func addText(_ s: String, format: String) {
        guard !s.isEmpty else { return }
        if spanHasText, let current = currentFormat, Self.canonical(current) != Self.canonical(format) {
            atoms.append(.boundary)
            text.append(StructureToken.make(atoms.count - 1))
            spanFormat.append(format)
        } else if !spanHasText {
            spanFormat[spanFormat.count - 1] = format
        }
        text += s
        spanHasText = true
        currentFormat = format
    }

    mutating func addAtom(_ raw: String, wrap: String?) {
        atoms.append(.raw(raw, wrap: wrap))
        text.append(StructureToken.make(atoms.count - 1))
        spanFormat.append(currentFormat ?? "")
        spanHasText = false
    }
}
