import AppKit
import CoreText
import Foundation
import ImageIO

/// A new DOCX built from blocks (for TXT/MD/PDF/pasted sources). Headings use Word's built-in styles;
/// JPEG images from PDFs are embedded. No author or dates are written.
enum DocxWriter {
    static func write(_ document: TextDocument, to url: URL) throws {
        var body = ""
        var mediaItems: [ZipItem] = []
        var relationships = ""
        var imageIndex = 0
        for block in document.blocks {
            let text = XMLTokenizer.escapeText(block.plainFinal)
            switch block.role {
            case let .heading(level):
                body += paragraph(text, style: "Heading\(min(max(level, 1), 3))")
            case .listItem:
                body += paragraph("• " + text, style: nil)
            case .quote:
                body += paragraph(text, style: "Quote")
            case .image:
                guard let data = block.imageData, let size = imageSize(data) else { continue }
                imageIndex += 1
                let rid = "rIdImg\(imageIndex)"
                mediaItems.append(ZipItem(path: "word/media/image\(imageIndex).jpg", data: data, isDirectory: false))
                relationships += "<Relationship Id=\"\(rid)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"media/image\(imageIndex).jpg\"/>"
                body += imageParagraph(rid: rid, id: imageIndex, size: size)
            case .verbatim:
                for line in text.components(separatedBy: "\n") { body += paragraph(line, style: nil) }
            case .paragraph:
                body += paragraph(text, style: nil)
            }
        }
        let documentXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><w:body>\(body)<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1134" w:right="1134" w:bottom="1134" w:left="1134" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr></w:body></w:document>
        """
        let items: [ZipItem] = [
            ZipItem(path: "[Content_Types].xml", data: Data(contentTypes.utf8), isDirectory: false),
            ZipItem(path: "_rels/.rels", data: Data(rootRels.utf8), isDirectory: false),
            ZipItem(path: "word/document.xml", data: Data(documentXML.utf8), isDirectory: false),
            ZipItem(path: "word/styles.xml", data: Data(styles.utf8), isDirectory: false),
            ZipItem(path: "word/_rels/document.xml.rels", data: Data((documentRelsHead + relationships + "</Relationships>").utf8), isDirectory: false),
            ZipItem(path: "docProps/core.xml", data: Data(OfficeCleaner.emptyCore.utf8), isDirectory: false),
            ZipItem(path: "docProps/app.xml", data: Data(OfficeCleaner.emptyApp.utf8), isDirectory: false),
        ] + mediaItems
        try ZipPackage.write(items, to: url)
    }

    private static func paragraph(_ escapedText: String, style: String?) -> String {
        let pPr = style.map { "<w:pPr><w:pStyle w:val=\"\($0)\"/></w:pPr>" } ?? ""
        let lines = escapedText.components(separatedBy: "\n").map { "<w:t xml:space=\"preserve\">\($0)</w:t>" }
        return "<w:p>\(pPr)<w:r>\(lines.joined(separator: "<w:br/>"))</w:r></w:p>"
    }

    private static func imageSize(_ data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    private static func imageParagraph(rid: String, id: Int, size: CGSize) -> String {
        // Fit into 16 cm width; EMU = 914400 per inch.
        let maxWidthEMU = 5_760_000.0
        let scale = min(1, maxWidthEMU / (size.width * 9525))
        let cx = Int(size.width * 9525 * scale), cy = Int(size.height * 9525 * scale)
        return """
        <w:p><w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="\(cx)" cy="\(cy)"/><wp:docPr id="\(id)" name="Image \(id)"/><a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr><pic:cNvPr id="\(id)" name="image\(id).jpg"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="\(rid)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(cx)" cy="\(cy)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>
        """
    }

    private static let contentTypes = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="jpg" ContentType="image/jpeg"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/><Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/><Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/></Types>
    """

    private static let rootRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/><Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/></Relationships>
    """

    private static let documentRelsHead = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rIdStyles" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
    """

    private static let styles = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:cs="Calibri" w:eastAsia="Calibri"/><w:sz w:val="22"/><w:lang w:val="ru-RU"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style><w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:pPr><w:keepNext/><w:spacing w:before="240" w:after="120"/><w:outlineLvl w:val="0"/></w:pPr><w:rPr><w:b/><w:sz w:val="32"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:pPr><w:keepNext/><w:spacing w:before="200" w:after="100"/><w:outlineLvl w:val="1"/></w:pPr><w:rPr><w:b/><w:sz w:val="28"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading3"><w:name w:val="heading 3"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:pPr><w:keepNext/><w:outlineLvl w:val="2"/></w:pPr><w:rPr><w:b/><w:sz w:val="24"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:pPr><w:ind w:left="567"/></w:pPr><w:rPr><w:i/></w:rPr></w:style></w:styles>
    """
}

/// PDF from blocks with Core Text: A4, system font, headings bold. Layout of the source is not kept.
enum PDFWriter {
    static func write(_ document: TextDocument, to url: URL) throws {
        let text = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: 11)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.paragraphSpacing = 8
        paragraphStyle.lineHeightMultiple = 1.15
        for block in document.blocks where block.role != .image {
            let content = block.plainFinal
            var attributes: [NSAttributedString.Key: Any] = [.font: body, .paragraphStyle: paragraphStyle, .foregroundColor: NSColor.black]
            var line = content
            switch block.role {
            case let .heading(level):
                attributes[.font] = NSFont.boldSystemFont(ofSize: level <= 1 ? 18 : level == 2 ? 15 : 13)
            case .listItem:
                line = "• " + content
            case .quote:
                attributes[.font] = NSFontManager.shared.convert(body, toHaveTrait: .italicFontMask)
            case .verbatim:
                attributes[.font] = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular)
            default:
                break
            }
            text.append(NSAttributedString(string: line + "\n", attributes: attributes))
        }
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        let margin: CGFloat = 56
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, [kCGPDFContextCreator: ""] as CFDictionary) else {
            throw TextImportError.unreadable("PDF context")
        }
        let framesetter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
        var location = 0
        let length = text.length
        repeat {
            context.beginPDFPage(nil)
            let path = CGPath(rect: mediaBox.insetBy(dx: margin, dy: margin), transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: location, length: 0), path, nil)
            CTFrameDraw(frame, context)
            let visible = CTFrameGetVisibleStringRange(frame)
            context.endPDFPage()
            guard visible.length > 0 else { break }
            location += visible.length
        } while location < length
        context.closePDF()
        // No author/producer/dates in the exported file.
        let data = try Data(contentsOf: url)
        try PDFCleaner.blankXMPStreams(PDFCleaner.blankInfoDictionaries(data, keepKeys: [])).write(to: url, options: .atomic)
    }
}

/// Saves a document in the chosen format.
enum TextExporter {
    /// - Parameter original: copy of the imported DOCX/EPUB (needed to keep its structure).
    static func export(_ document: TextDocument, as format: TextExportFormat, original: URL?, to destination: URL) throws {
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".blank-export-\(UUID().uuidString).\(format.fileExtension)")
        defer { try? FileManager.default.removeItem(at: temp) }
        switch format {
        case .txt:
            try Data(PlainTextFormat.plainText(document).utf8).write(to: temp)
        case .md:
            try Data(PlainTextFormat.markdown(document).utf8).write(to: temp)
        case .docx:
            if document.source == .docx, let original {
                try DocxText.export(original: original, document: document, to: temp)
            } else {
                try DocxWriter.write(document, to: temp)
            }
        case .epub:
            guard document.source == .epub, let original else { throw TextImportError.unsupported }
            try EpubText.export(original: original, document: document, to: temp)
        case .pdf:
            try PDFWriter.write(document, to: temp)
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp, backupItemName: nil, options: [.usingNewMetadataOnly])
        } else {
            try FileManager.default.moveItem(at: temp, to: destination)
        }
    }

    /// Loads any supported file.
    static func load(_ url: URL) throws -> TextDocument {
        guard let format = TextSourceFormat(url: url) else { throw TextImportError.unsupported }
        switch format {
        case .txt, .md: return try PlainTextFormat.load(url, format: format)
        case .docx: return try DocxText.load(url)
        case .epub: return try EpubText.load(url)
        case .pdf: return try PDFText.load(url)
        case .pasted: throw TextImportError.unsupported
        }
    }
}
