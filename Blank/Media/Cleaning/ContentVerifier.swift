import AppKit
import CryptoKit
import Foundation
import ImageIO
import PDFKit

/// Checks that a processed file still opens and that its content did not change.
enum ContentVerifier {
    // MARK: - Images

    struct ImageFingerprint: Sendable, Equatable {
        let frameCount: Int
        let width: Int
        let height: Int
        /// SHA-256 of every decoded frame's raw bitmap (orientation is not applied).
        let frameHashes: [Data]
    }

    /// Decodes up to `maxFrames` frames. Nil if the file does not decode.
    static func imageFingerprint(_ url: URL, maxFrames: Int = 300) -> ImageFingerprint? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        var hashes: [Data] = []
        var width = 0, height = 0
        for index in 0..<min(count, maxFrames) {
            let decodeOptions = [kCGImageSourceShouldCache: false, kCGImageSourceShouldCacheImmediately: false] as CFDictionary
            guard let image = CGImageSourceCreateImageAtIndex(source, index, decodeOptions),
                  let data = image.dataProvider?.data as Data? else { return nil }
            if index == 0 {
                width = image.width
                height = image.height
            }
            var hasher = SHA256()
            var header = [image.width, image.height, image.bitsPerComponent, image.bitsPerPixel, image.bytesPerRow]
            hasher.update(data: Data(bytes: &header, count: header.count * MemoryLayout<Int>.size))
            hasher.update(data: data)
            hashes.append(Data(hasher.finalize()))
        }
        return ImageFingerprint(frameCount: count, width: width, height: height, frameHashes: hashes)
    }

    /// True if the image decodes and has a sane size (used where pixels change on purpose).
    static func imageDecodes(_ url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              image.width > 0, image.height > 0 else { return nil }
        return (image.width, image.height)
    }

    // MARK: - SVG

    /// Renders an SVG (from its bytes, so relative links resolve the same way every time) and
    /// hashes the pixels. Nil if it does not render.
    @MainActor
    static func svgFingerprint(_ data: Data) -> ImageFingerprint? {
        guard let image = NSImage(data: data), image.isValid else { return nil }
        let size = image.size
        guard size.width >= 1, size.height >= 1, size.width.isFinite, size.height.isFinite else { return nil }
        let scale = min(2, 2048 / max(size.width, size.height))
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let pixels = context.data else { return nil }
        let digest = SHA256.hash(data: Data(bytes: pixels, count: height * width * 4))
        return ImageFingerprint(frameCount: 1, width: width, height: height, frameHashes: [Data(digest)])
    }

    // MARK: - PDF

    struct PDFFingerprint: Sendable, Equatable {
        let pageCount: Int
        let textHash: Data
    }

    static func pdfFingerprint(_ url: URL) -> PDFFingerprint? {
        guard let document = PDFDocument(url: url) else { return nil }
        return pdfFingerprint(document)
    }

    static func pdfFingerprint(data: Data) -> PDFFingerprint? {
        guard let document = PDFDocument(data: data) else { return nil }
        return pdfFingerprint(document)
    }

    private static func pdfFingerprint(_ document: PDFDocument) -> PDFFingerprint? {
        guard !document.isLocked else { return nil }
        var hasher = SHA256()
        for index in 0..<document.pageCount {
            let text = document.page(at: index)?.string ?? ""
            let normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            hasher.update(data: Data(normalized.utf8))
            hasher.update(data: Data([0]))
        }
        return PDFFingerprint(pageCount: document.pageCount, textHash: Data(hasher.finalize()))
    }

    /// Renders both PDFs small and compares the pages (up to `limit`, evenly spread). Catches lost
    /// pictures, shapes or annotations that a text comparison cannot see.
    static func pdfPagesLookSame(_ first: Data, _ second: Data, limit: Int = 40) -> Bool {
        guard let a = PDFDocument(data: first), let b = PDFDocument(data: second), a.pageCount == b.pageCount else { return false }
        let count = a.pageCount
        let step = max(1, Int((Double(count) / Double(limit)).rounded(.up)))
        for index in stride(from: 0, to: count, by: step) {
            guard let pageA = a.page(at: index), let pageB = b.page(at: index),
                  let pixelsA = renderPage(pageA), let pixelsB = renderPage(pageB), pixelsA.count == pixelsB.count else { return false }
            // Tiny antialiasing differences are fine; a visible change is not.
            var different = 0
            for i in pixelsA.indices where abs(Int(pixelsA[i]) - Int(pixelsB[i])) > 40 { different += 1 }
            if different > max(20, pixelsA.count / 400) { return false }
        }
        return true
    }

    /// One page as 8-bit grey pixels, at most 500 px on the long side.
    private static func renderPage(_ page: PDFPage) -> [UInt8]? {
        let box = page.bounds(for: .cropBox)
        guard box.width >= 1, box.height >= 1, box.width.isFinite, box.height.isFinite else { return nil }
        let scale = 500 / max(box.width, box.height)
        let width = max(1, Int(box.width * scale)), height = max(1, Int(box.height * scale))
        var pixels = [UInt8](repeating: 255, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -box.minX, y: -box.minY)
            page.draw(with: .cropBox, to: context)
            return true
        }
        return drawn ? pixels : nil
    }

    // MARK: - DOCX

    /// All text runs (w:t) of the main document, headers, footers and notes, plus a well-formedness check.
    static func docxText(_ url: URL) -> String? {
        (try? ZipPackage.read(url)).flatMap(docxText)
    }

    private static func docxText(_ items: [ZipItem]) -> String? {
        guard items.contains(where: { $0.path == "word/document.xml" }) else { return nil }
        var text = ""
        for item in items where item.path.hasPrefix("word/") && item.path.hasSuffix(".xml") {
            guard isWellFormedXML(item.data) else { return nil }
            if item.path == "word/document.xml" || item.path.hasPrefix("word/header") || item.path.hasPrefix("word/footer")
                || item.path.hasPrefix("word/footnotes") || item.path.hasPrefix("word/endnotes") {
                text += extractRuns(item.data)
            }
        }
        // Every XML part in the package must still be well-formed.
        for item in items where (item.path.hasSuffix(".xml") || item.path.hasSuffix(".rels")) && !item.path.hasPrefix("word/") {
            guard isWellFormedXML(item.data) else { return nil }
        }
        return text
    }

    // MARK: - Office files

    /// What must stay the same in an Office file, and links between its parts that lead nowhere.
    struct OfficeFingerprint: Sendable, Equatable {
        let content: [String]
        let brokenLinks: Set<String>
    }

    static func officeFingerprint(_ url: URL, format: MediaFormat) -> OfficeFingerprint? {
        guard let items = try? ZipPackage.read(url) else { return nil }
        let content = format == .docx ? docxText(items).map { [$0] } : officeContent(items, mainPart: format == .xlsx ? "xl/workbook" : "ppt/presentation")
        return content.map { OfficeFingerprint(content: $0, brokenLinks: OfficeLinks.broken(items)) }
    }

    /// One line per part of an Excel or PowerPoint file. Parts that cleaning never touches, and all cells of
    /// the sheets, must be the same bytes; the others keep every element and every word. nil = damaged file.
    private static func officeContent(_ items: [ZipItem], mainPart: String) -> [String]? {
        guard items.contains(where: { $0.path.hasPrefix(mainPart) }) else { return nil }
        func hash(_ data: Data) -> String { SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined() }
        var out: [String] = []
        for item in items where !item.isDirectory && !OfficeRules.isRemoved(item.path) {
            let isXML = item.path.hasSuffix(".xml") || item.path.hasSuffix(".rels")
            let isContent = ["xl/", "ppt/"].contains { item.path.hasPrefix($0) } && !item.path.hasSuffix(".rels")
                && !item.path.contains("/media/") && !item.path.contains("/embeddings/")
            guard isContent else {
                // Properties, links, pictures: checked for sense here, pictures one by one when they are cleaned.
                if isXML, !isWellFormedXML(item.data) { return nil }
                continue
            }
            guard OfficeRules.touches(item.path) else {
                out.append("\(item.path) \(hash(item.data))")
                continue
            }
            let sheet = SheetParts(item.data, path: item.path)
            if isXML, !isWellFormedXML(sheet.head + sheet.tail) { return nil }
            var line = "\(item.path) \(hash(sheet.cells)) \(hash(OfficeRules.clean(item.data, path: item.path)))"
            let xml = String(decoding: sheet.head + sheet.tail, as: UTF8.self)
            if item.path.hasPrefix("xl/workbook") {
                // Whole elements are removed here, so the lists of sheets and names are compared as they are.
                for tag in ["sheets", "definedNames"] { line += " " + (OfficeInspector.elementText(xml, tag: "(?:\\w+:)?\(tag)", isPattern: true) ?? "") }
            } else {
                line += " \(xml.utf8.count { $0 == UInt8(ascii: "<") })"
                // The text of a note begins with the name of its author, which is replaced.
                if !xml.contains("commentList") { line += " " + hash(Data(OfficeCleaner.replace(xml, "<[^>]*>", with: "").utf8)) }
            }
            out.append(line)
        }
        return out
    }

    static func isWellFormedXML(_ data: Data) -> Bool {
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        return parser.parse()
    }

    private static func extractRuns(_ data: Data) -> String {
        let xml = String(decoding: data, as: UTF8.self)
        guard let regex = try? NSRegularExpression(pattern: #"<w:t(?:\s[^>]*)?>([^<]*)</w:t>"#) else { return "" }
        var out = ""
        for match in regex.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)) {
            if let range = Range(match.range(at: 1), in: xml) { out += xml[range] }
        }
        return out
    }
}
