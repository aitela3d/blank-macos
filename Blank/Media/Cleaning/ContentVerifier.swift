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

    // MARK: - DOCX

    /// All text runs (w:t) of the main document, headers, footers and notes, plus a well-formedness check.
    static func docxText(_ url: URL) -> String? {
        guard let items = try? ZipPackage.read(url) else { return nil }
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
