import CoreGraphics
import Foundation

/// Finds what exiftool does not report for a PDF: metadata of the photos inside it (GPS, camera, author…).
enum PDFInspector {
    static func fields(_ url: URL) -> [(group: String, name: String, value: String)] {
        guard let document = CGPDFDocument(url as CFURL), document.isUnlocked else { return [] }
        return JPEGMetadata.summary(jpegPictures(document), group: "PDF-Images")
    }

    /// JPEG pictures of the document as stored, including those inside nested forms. Each is listed once.
    static func jpegPictures(_ document: CGPDFDocument, limit: Int = 200) -> [Data] {
        let collector = Collector(limit: limit)
        for index in 1...max(1, document.numberOfPages) {
            guard let dictionary = document.page(at: index)?.dictionary else { continue }
            // Resources may be inherited from a parent node of the page tree.
            var node: CGPDFDictionaryRef? = dictionary
            var depth = 0
            while let current = node, depth < 32 {
                var resources: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(current, "Resources", &resources), let resources {
                    collector.visit(resources, depth: 0)
                    break
                }
                var parent: CGPDFDictionaryRef?
                node = CGPDFDictionaryGetDictionary(current, "Parent", &parent) ? parent : nil
                depth += 1
            }
            if collector.isFull { break }
        }
        return collector.pictures
    }

    private final class Collector {
        var pictures: [Data] = []
        private var seen = Set<Int>()
        private let limit: Int

        init(limit: Int) { self.limit = limit }

        var isFull: Bool { pictures.count >= limit }

        func visit(_ resources: CGPDFDictionaryRef, depth: Int) {
            guard depth < 8, !isFull else { return }
            var xobjects: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects else { return }
            CGPDFDictionaryApplyBlock(xobjects, { [self] _, object, _ in
                var reference: CGPDFStreamRef?
                guard CGPDFObjectGetValue(object, .stream, &reference), let stream = reference,
                      seen.insert(unsafeBitCast(stream, to: Int.self)).inserted, let dictionary = CGPDFStreamGetDictionary(stream) else { return !isFull }
                var name: UnsafePointer<CChar>?
                guard CGPDFDictionaryGetName(dictionary, "Subtype", &name), let name else { return !isFull }
                switch String(cString: name) {
                case "Image":
                    var format = CGPDFDataFormat.raw
                    if let data = CGPDFStreamCopyData(stream, &format) as Data?, format == .jpegEncoded { pictures.append(data) }
                case "Form":
                    var inner: CGPDFDictionaryRef?
                    if CGPDFDictionaryGetDictionary(dictionary, "Resources", &inner), let inner { visit(inner, depth: depth + 1) }
                default:
                    break
                }
                return !isFull
            }, nil)
        }
    }
}
