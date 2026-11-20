import Foundation
import PDFKit

/// PDF → blocks. Paragraphs are rebuilt from line geometry (layout is not preserved); embedded JPEG
/// images are extracted where possible. Tables become plain text lines.
enum PDFText {
    struct Line {
        let text: String
        let bounds: CGRect
    }

    static func load(_ url: URL) throws -> TextDocument {
        guard let document = PDFDocument(url: url) else { throw TextImportError.unreadable("PDF cannot be opened") }
        guard !document.isLocked else { throw TextImportError.unreadable(L("text.error.pdf.locked")) }
        var blocks: [TextBlock] = []
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            let lines = (page.selection(for: page.bounds(for: .mediaBox))?.selectionsByLine() ?? []).compactMap { selection -> Line? in
                guard let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
                return Line(text: text, bounds: selection.bounds(for: page))
            }
            for paragraph in paragraphs(from: lines) {
                blocks.append(TextBlock(id: blocks.count, role: paragraph.heading ? .heading(2) : .paragraph,
                                        text: paragraph.text, rewritable: TextStats.words(in: paragraph.text) > 0))
            }
            for image in jpegImages(page) {
                blocks.append(TextBlock(id: blocks.count, role: .image, text: L("text.image.placeholder"),
                                        rewritable: false, imageData: image))
            }
        }
        guard blocks.contains(where: \.rewritable) else { throw TextImportError.empty }
        return TextDocument(source: .pdf, sourceName: url.lastPathComponent, blocks: blocks,
                            warnings: [L("text.warning.pdf.layout")])
    }

    struct Paragraph {
        var text: String
        var heading: Bool
    }

    /// Groups lines into paragraphs: a larger vertical gap, an indent, or a short line ending a sentence
    /// starts a new paragraph; hyphenated line ends are joined.
    static func paragraphs(from lines: [Line]) -> [Paragraph] {
        guard !lines.isEmpty else { return [] }
        let heights = lines.map(\.bounds.height).sorted()
        let lineHeight = max(heights[heights.count / 2], 1)
        let left = lines.map(\.bounds.minX).sorted()[lines.count / 4]
        let maxWidth = lines.map(\.bounds.width).max() ?? 1
        var out: [Paragraph] = []
        var current: Paragraph?
        var previous: Line?

        for line in lines {
            // Page numbers and similar noise.
            if line.text.count <= 4, line.text.allSatisfy(\.isNumber) { continue }
            let isHeading = line.bounds.height > lineHeight * 1.35 && line.text.count < 120
            var startsNew = current == nil || isHeading || (current?.heading ?? false)
            if let prev = previous, !startsNew {
                let gap = prev.bounds.minY - line.bounds.maxY
                let indented = line.bounds.minX > left + lineHeight * 0.9
                let prevEndsSentence = prev.text.last.map { ".!?:…»\"”".contains($0) } ?? false
                let prevShort = prev.bounds.width < maxWidth * 0.82
                startsNew = gap > lineHeight * 0.75 || indented || (prevEndsSentence && prevShort)
            }
            if startsNew {
                if let current { out.append(current) }
                current = Paragraph(text: line.text, heading: isHeading)
            } else if var paragraph = current {
                if paragraph.text.hasSuffix("-"), let first = line.text.first, first.isLowercase {
                    paragraph.text.removeLast()
                    paragraph.text += line.text
                } else {
                    paragraph.text += " " + line.text
                }
                current = paragraph
            }
            previous = line
        }
        if let current { out.append(current) }
        return out
    }

    /// JPEG streams of image XObjects on the page (no decoding, bytes as stored).
    static func jpegImages(_ page: PDFPage) -> [Data] {
        guard let cgPage = page.pageRef, let pageDictionary = cgPage.dictionary else { return [] }
        var resources: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(pageDictionary, "Resources", &resources), let resources else { return [] }
        var xobjects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects else { return [] }
        final class Box { var images: [Data] = [] }
        let box = Box()
        CGPDFDictionaryApplyBlock(xobjects, { _, object, _ in
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream, let dictionary = CGPDFStreamGetDictionary(stream) else { return true }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype, String(cString: subtype) == "Image" else { return true }
            var width: CGPDFInteger = 0, height: CGPDFInteger = 0
            CGPDFDictionaryGetInteger(dictionary, "Width", &width)
            CGPDFDictionaryGetInteger(dictionary, "Height", &height)
            guard width >= 64, height >= 64 else { return true }
            var format = CGPDFDataFormat.raw
            if let data = CGPDFStreamCopyData(stream, &format) as Data?, format == .jpegEncoded {
                box.images.append(data)
            }
            return true
        }, nil)
        return box.images
    }
}
