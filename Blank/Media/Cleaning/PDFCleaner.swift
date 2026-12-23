import Foundation
import PDFKit

/// PDF cleaning. ExifTool edits to PDF are reversible (old metadata stays in the file), so the
/// document is rebuilt with PDFKit (fresh file, no incremental history), annotation authors are
/// removed, and the Info dictionary / XMP that Quartz writes are blanked in place with the same
/// byte length (cross-reference offsets stay valid).
///
/// Some PDFs do not survive a Quartz rebuild intact (e.g. non-embedded fonts get re-encoded and
/// "€" turns into "¤"). Then the original bytes are patched in place instead, and only if nothing
/// informative would remain. Photos inside a PDF carry their own EXIF (GPS, camera, author): it is
/// blanked in both cases.
enum PDFCleaner {
    enum Outcome {
        case cleaned(notes: [Phrase])
        case skipped(reason: Phrase)
    }

    static func isSigned(_ data: Data) -> Bool {
        data.range(of: Data("/ByteRange".utf8)) != nil && data.range(of: Data("/Sig".utf8)) != nil
    }

    /// Rewrites `url` in place (it is the work copy).
    static func clean(_ url: URL, keepCreationDate: Bool) throws -> Outcome {
        let original = try Data(contentsOf: url)
        guard let document = PDFDocument(data: original) else {
            throw CleanError(Phrase("clean.error.pdf.open"))
        }
        if document.isEncrypted || document.isLocked {
            return .skipped(reason: Phrase("clean.skip.pdf.encrypted"))
        }
        if isSigned(original) {
            return .skipped(reason: Phrase("clean.skip.pdf.signed"))
        }
        let creationDate = document.documentAttributes?[PDFDocumentAttribute.creationDateAttribute]

        // Annotation authors and dates.
        var hasAnnotationAuthors = false
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            for annotation in page.annotations {
                if !(annotation.userName ?? "").isEmpty { hasAnnotationAuthors = true }
                annotation.userName = nil
                annotation.modificationDate = nil
            }
        }
        var attributes: [AnyHashable: Any] = [:]
        if keepCreationDate, let creationDate { attributes[PDFDocumentAttribute.creationDateAttribute] = creationDate }
        document.documentAttributes = attributes

        guard var rebuilt = document.dataRepresentation() else {
            throw CleanError(Phrase("clean.error.pdf.write"))
        }
        let keep: Set<String> = keepCreationDate ? ["/CreationDate"] : []
        rebuilt = blankInfoDictionaries(rebuilt, keepKeys: keep)
        rebuilt = blankXMPStreams(rebuilt)
        rebuilt = blankEmbeddedPhotos(rebuilt)
        if sameContent(original, rebuilt) {
            try rebuilt.write(to: url, options: .atomic)
            return .cleaned(notes: [Phrase("clean.note.pdf.rebuilt")])
        }
        // The rebuild changed pages or text: clean the original bytes in place instead.
        // Annotation authors cannot be removed that way, so such files are left alone.
        guard !hasAnnotationAuthors, let patched = patchInPlace(original, keepKeys: keep) else {
            return .skipped(reason: Phrase("clean.skip.pdf.rebuild"))
        }
        try patched.write(to: url, options: .atomic)
        return .cleaned(notes: [Phrase("clean.note.pdf.inplace")])
    }

    /// True when both PDFs open with the same page count, the same text on every page and pages that
    /// look the same.
    static func sameContent(_ original: Data, _ rebuilt: Data) -> Bool {
        guard let before = ContentVerifier.pdfFingerprint(data: original),
              let after = ContentVerifier.pdfFingerprint(data: rebuilt), before == after else { return false }
        return ContentVerifier.pdfPagesLookSame(original, rebuilt)
    }

    /// Blanks the Info dictionaries and XMP of the original bytes without rebuilding (content
    /// streams stay byte-identical). Nil when something informative would remain: an Info
    /// dictionary or XMP packet inside a compressed stream cannot be reached this way.
    static func patchInPlace(_ data: Data, keepKeys: Set<String>) -> Data? {
        let patched = blankEmbeddedPhotos(blankXMPStreams(blankInfoDictionaries(data, keepKeys: keepKeys)))
        guard let document = PDFDocument(data: patched), !document.isLocked else { return nil }
        let allowed = Set(keepKeys.map { String($0.drop(while: { $0 == "/" })) })
        for (key, value) in document.documentAttributes ?? [:] {
            let name = (key as? String) ?? (key as? PDFDocumentAttribute)?.rawValue ?? String(describing: key)
            if allowed.contains(name) { continue }
            if let text = value as? String, text.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            if let list = value as? [Any], list.isEmpty { continue }
            return nil
        }
        if hasCompressedXMP(patched) { return nil }
        return patched
    }

    /// True if an XML metadata stream is compressed (its packet is not visible as plain bytes).
    static func hasCompressedXMP(_ data: Data) -> Bool {
        let text = String(decoding: data, as: Unicode.ASCII.self)
        let dict = #"<<(?:[^<>]|<[^<]|>[^>])*?/Subtype\s*/XML(?:[^<>]|<[^<]|>[^>])*?>>"#
        guard let regex = try? NSRegularExpression(pattern: dict) else { return true }
        let ns = text as NSString
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            where ns.substring(with: match.range).contains("/Filter") {
            return true
        }
        return false
    }

    // MARK: - Same-length patching

    /// Blanks the body of every Info dictionary referenced by a trailer (`/Info n g R`), except
    /// entries in `keepKeys`. Other objects (outlines, annotations…) are never touched.
    static func blankInfoDictionaries(_ data: Data, keepKeys: Set<String>) -> Data {
        var bytes = [UInt8](data)
        let text = String(decoding: bytes, as: Unicode.ASCII.self)
        let ns = text as NSString
        guard let infoRef = try? NSRegularExpression(pattern: #"/Info\s+(\d+)\s+(\d+)\s+R"#) else { return data }
        var references = Set<[String]>()
        for match in infoRef.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            references.insert([ns.substring(with: match.range(at: 1)), ns.substring(with: match.range(at: 2))])
        }
        for reference in references {
            let pattern = "(?<![0-9])\(reference[0])\\s+\(reference[1])\\s+obj\\s*<<((?:[^<>]|<[^<]|>[^>])*?)>>\\s*endobj"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let bodyRange = match.range(at: 1)
                let body = ns.substring(with: bodyRange)
                var kept = ""
                for key in keepKeys.sorted() {
                    if let entry = extractEntry(body, key: key) { kept += " " + utcDateEntry(entry) }
                }
                let replacement = kept.padding(toLength: bodyRange.length, withPad: " ", startingAt: 0)
                guard replacement.utf8.count == bodyRange.length else { continue }
                for (offset, byte) in replacement.utf8.enumerated() {
                    bytes[bodyRange.location + offset] = byte
                }
            }
        }
        return Data(bytes)
    }

    /// Quartz writes dates in the time zone of this Mac, which would itself be information:
    /// "/CreationDate (D:20250102080405+05'00')" → "/CreationDate (D:20250102030405Z)" (never longer).
    static func utcDateEntry(_ entry: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"^(/\w+\s*)\(D:(\d{14})([+-])(\d{2})'?(\d{2})?'?\)$"#),
              let match = regex.firstMatch(in: entry, range: NSRange(entry.startIndex..., in: entry)) else { return entry }
        func group(_ index: Int) -> String { Range(match.range(at: index), in: entry).map { String(entry[$0]) } ?? "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss"
        guard let local = formatter.date(from: group(2)), let hours = Int(group(4)) else { return entry }
        let offset = TimeInterval(hours * 3600 + (Int(group(5)) ?? 0) * 60) * (group(3) == "-" ? -1 : 1)
        return "\(group(1))(D:\(formatter.string(from: local.addingTimeInterval(-offset)))Z)"
    }

    /// Blanks EXIF, XMP, IPTC and comments of JPEG pictures stored as plain JPEG streams (how scanners,
    /// printers and "photo to PDF" apps write them). The pictures themselves are not touched.
    static func blankEmbeddedPhotos(_ data: Data) -> Data {
        blankPhotos(data, onlyWithLocation: false).data
    }

    /// "GPS only" for a PDF: blanks the shooting data of the photos that contain coordinates.
    /// Returns false when there are none.
    static func removePhotoLocations(_ url: URL) throws -> Bool {
        let original = try Data(contentsOf: url)
        let result = blankPhotos(original, onlyWithLocation: true)
        guard result.count > 0 else { return false }
        if isSigned(original) { throw CleanError(Phrase("clean.skip.pdf.signed")) }
        guard sameContent(original, result.data) else {
            throw CleanError(Phrase("clean.error.verify"), details: "PDF pages changed after removing photo locations")
        }
        try result.data.write(to: url, options: .atomic)
        return true
    }

    private static func blankPhotos(_ data: Data, onlyWithLocation: Bool) -> (data: Data, count: Int) {
        var bytes = [UInt8](data)
        var count = 0
        let keyword = Data("stream".utf8)
        var searchFrom = data.startIndex
        while let found = data.range(of: keyword, in: searchFrom..<data.endIndex) {
            searchFrom = found.upperBound
            var start = found.upperBound - data.startIndex
            if start < bytes.count, bytes[start] == 0x0D { start += 1 }
            if start < bytes.count, bytes[start] == 0x0A { start += 1 }
            if start + 3 < bytes.count, bytes[start] == 0xFF, bytes[start + 1] == 0xD8, bytes[start + 2] == 0xFF {
                if onlyWithLocation {
                    let end = JPEGMetadata.endOfImage(bytes, from: start) ?? bytes.count
                    guard JPEGMetadata.fields(Data(bytes[start..<end])).contains(where: { $0.name == "GPSPosition" }) else { continue }
                }
                if JPEGMetadata.blank(&bytes, from: start) > 0 { count += 1 }
            }
        }
        return (Data(bytes), count)
    }

    /// Blanks XMP packet contents (`<?xpacket begin` … `<?xpacket end…?>`) with spaces and removes
    /// `/Metadata n 0 R` references, keeping the byte length.
    static func blankXMPStreams(_ data: Data) -> Data {
        var bytes = [UInt8](data)
        let begin = Array("<?xpacket begin".utf8)
        let endMarker = Array("<?xpacket end".utf8)
        var searchFrom = 0
        while let start = find(begin, in: bytes, from: searchFrom) {
            guard let endStart = find(endMarker, in: bytes, from: start),
                  let close = find(Array("?>".utf8), in: bytes, from: endStart) else { break }
            let end = close + 2
            for i in start..<end where bytes[i] != 0x0A && bytes[i] != 0x0D {
                bytes[i] = 0x20
            }
            searchFrom = end
        }
        // Remove catalog references to metadata streams.
        let text = String(decoding: bytes, as: Unicode.ASCII.self)
        if let regex = try? NSRegularExpression(pattern: #"/Metadata\s+\d+\s+\d+\s+R"#) {
            for match in regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
                for i in match.range.location..<(match.range.location + match.range.length) {
                    bytes[i] = 0x20
                }
            }
        }
        return Data(bytes)
    }

    /// `/Key (literal)` or `/Key <hex>` from a dictionary body. Literal strings may contain
    /// balanced or escaped parentheses.
    static func extractEntry(_ body: String, key: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: key) + #"(?![A-Za-z0-9])\s*"#),
              let match = regex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
              let range = Range(match.range, in: body) else { return nil }
        let chars = Array(body[range.upperBound...])
        guard let first = chars.first else { return nil }
        var end: Int?
        if first == "<" {
            if let close = chars.firstIndex(of: ">"),
               chars[1..<close].allSatisfy({ $0.isHexDigit || $0.isWhitespace }) {
                end = close
            }
        } else if first == "(" {
            var depth = 0
            var index = 0
            while index < chars.count {
                switch chars[index] {
                case "\\": index += 1
                case "(": depth += 1
                case ")":
                    depth -= 1
                    if depth == 0 { end = index }
                default: break
                }
                if end != nil { break }
                index += 1
            }
        }
        guard let end else { return nil }
        return String(body[range]) + String(chars[0...end])
    }

    private static func find(_ needle: [UInt8], in haystack: [UInt8], from: Int) -> Int? {
        guard !needle.isEmpty, haystack.count >= needle.count, from <= haystack.count - needle.count else { return nil }
        var i = from
        let last = haystack.count - needle.count
        while i <= last {
            if haystack[i] == needle[0] {
                var j = 1
                while j < needle.count && haystack[i + j] == needle[j] { j += 1 }
                if j == needle.count { return i }
            }
            i += 1
        }
        return nil
    }
}
