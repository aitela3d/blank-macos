import Foundation
import ImageIO

/// Metadata segments inside JPEG data, blanked with the same byte length: nothing moves, so it is safe
/// for JPEG streams embedded in a PDF and for the second picture (HDR gain map) of a JPEG file.
enum JPEGMetadata {
    private static let icc = Array("ICC_PROFILE\0".utf8)
    private static let mpf = Array("MPF\0".utf8)
    private static let isoGainMap = Array("urn:iso:std:iso:ts:21496".utf8)
    private static let gainMapWords = [Array("hdrgm:".utf8), Array("HDRGainMap".utf8)]

    /// Segments before the image data that may be blanked: EXIF, XMP, IPTC, comments, C2PA and unknown
    /// application data. Kept: JFIF, colour profile, Adobe colour transform, HDR gain map description.
    static func metadataSegments<Bytes: RandomAccessCollection>(_ bytes: Bytes, from start: Int) -> [Range<Int>]
        where Bytes.Element == UInt8, Bytes.Index == Int {
        var out: [Range<Int>] = []
        let end = bytes.endIndex
        guard start + 4 <= end, bytes[start] == 0xFF, bytes[start + 1] == 0xD8 else { return out }
        var i = start + 2
        while i + 4 <= end, bytes[i] == 0xFF {
            let marker = bytes[i + 1]
            if marker == 0xFF { i += 1; continue }
            // Image data starts (or a marker without a length): stop.
            if marker == 0xDA || marker == 0xD9 || marker == 0x01 || (0xD0...0xD8).contains(marker) { break }
            let length = Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
            let payload = (i + 4)..<(i + 2 + max(length, 2))
            guard length >= 2, payload.upperBound <= end else { break }
            if isMetadata(marker: marker, payload: bytes[payload]), bytes[payload].contains(where: { $0 != 0 }) {
                out.append(payload)
            }
            i = payload.upperBound
        }
        return out
    }

    private static func isMetadata<Bytes: RandomAccessCollection>(marker: UInt8, payload: Bytes) -> Bool where Bytes.Element == UInt8 {
        switch marker {
        case 0xFE: return true
        case 0xE0, 0xEE: return false
        case 0xE1: return !gainMapWords.contains { contains($0, in: payload) }
        case 0xE2: return !payload.starts(with: icc) && !payload.starts(with: mpf) && !payload.starts(with: isoGainMap)
        case 0xE3...0xEF: return true
        default: return false
        }
    }

    private static func contains<Bytes: RandomAccessCollection>(_ needle: [UInt8], in haystack: Bytes) -> Bool where Bytes.Element == UInt8 {
        Data(haystack).range(of: Data(needle)) != nil
    }

    /// Blanks metadata of the JPEG that starts at `start`. Returns the number of blanked segments.
    @discardableResult
    static func blank(_ bytes: inout [UInt8], from start: Int) -> Int {
        let segments = metadataSegments(bytes, from: start)
        for range in segments {
            for i in range { bytes[i] = 0 }
        }
        return segments.count
    }

    /// Index just after the end marker of the JPEG that starts at `start`; nil when it is cut off.
    static func endOfImage(_ bytes: [UInt8], from start: Int) -> Int? {
        guard start + 4 <= bytes.count, bytes[start] == 0xFF, bytes[start + 1] == 0xD8 else { return nil }
        var i = start + 2
        while i + 1 < bytes.count {
            guard bytes[i] == 0xFF else { return nil }
            let marker = bytes[i + 1]
            if marker == 0xFF { i += 1; continue }
            if marker == 0xD9 { return i + 2 }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) { i += 2; continue }
            guard i + 4 <= bytes.count else { return nil }
            i += 2 + max(2, Int(bytes[i + 2]) << 8 | Int(bytes[i + 3]))
            guard marker == 0xDA else { continue }
            // Picture data: runs until a marker that is not a restart marker or a stuffed zero.
            while i + 1 < bytes.count {
                if bytes[i] == 0xFF, bytes[i + 1] != 0, bytes[i + 1] != 0xFF, !(0xD0...0xD7).contains(bytes[i + 1]) { break }
                i += 1
            }
        }
        return nil
    }

    /// After the photo itself, keeps only further JPEG pictures (the HDR gain map), without their
    /// metadata. Anything else stored there (video clips, maker data) is removed. Pictures do not move.
    static func cleanTrailer(_ data: Data) -> Data {
        var bytes = [UInt8](data)
        guard let photoEnd = endOfImage(bytes, from: 0), photoEnd < bytes.count else { return data }
        var end = photoEnd
        var i = photoEnd
        while i + 2 < bytes.count {
            guard bytes[i] == 0xFF, bytes[i + 1] == 0xD8, bytes[i + 2] == 0xFF, let pictureEnd = endOfImage(bytes, from: i) else {
                i += 1
                continue
            }
            for gap in end..<i { bytes[gap] = 0 }
            blank(&bytes, from: i)
            end = pictureEnd
            i = pictureEnd
        }
        return Data(bytes[0..<end])
    }

    // MARK: - Reading (for pictures inside documents)

    /// Personal data of an embedded picture as exiftool-like names; empty when there is none.
    static func fields(_ data: Data) -> [(name: String, value: String)] {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return [] }
        var out: [(String, String)] = []
        func text(_ value: Any?) -> String? {
            let string: String? = switch value {
            case let s as String: s
            case let n as NSNumber: n.stringValue
            case let list as [Any]: list.map { "\($0)" }.joined(separator: ", ")
            default: nil
            }
            let trimmed = string?.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        func add(_ name: String, _ dictionary: [CFString: Any]?, _ key: CFString) {
            if let value = text(dictionary?[key]) { out.append((name, value)) }
        }
        if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
           let lat = (gps[kCGImagePropertyGPSLatitude] as? NSNumber)?.doubleValue,
           let lon = (gps[kCGImagePropertyGPSLongitude] as? NSNumber)?.doubleValue {
            let south = (gps[kCGImagePropertyGPSLatitudeRef] as? String)?.uppercased().hasPrefix("S") ?? false
            let west = (gps[kCGImagePropertyGPSLongitudeRef] as? String)?.uppercased().hasPrefix("W") ?? false
            out.append(("GPSPosition", String(format: "%.6f, %.6f", south ? -lat : lat, west ? -lon : lon)))
        }
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let aux = props[kCGImagePropertyExifAuxDictionary] as? [CFString: Any]
        let iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
        let png = props[kCGImagePropertyPNGDictionary] as? [CFString: Any]
        add("DateTimeOriginal", exif, kCGImagePropertyExifDateTimeOriginal)
        add("Make", tiff, kCGImagePropertyTIFFMake)
        add("Model", tiff, kCGImagePropertyTIFFModel)
        add("LensModel", exif, kCGImagePropertyExifLensModel)
        add("SerialNumber", exif, kCGImagePropertyExifBodySerialNumber)
        add("SerialNumber", aux, kCGImagePropertyExifAuxSerialNumber)
        add("Artist", tiff, kCGImagePropertyTIFFArtist)
        add("Copyright", tiff, kCGImagePropertyTIFFCopyright)
        add("Software", tiff, kCGImagePropertyTIFFSoftware)
        add("ImageDescription", tiff, kCGImagePropertyTIFFImageDescription)
        add("UserComment", exif, kCGImagePropertyExifUserComment)
        add("ByLine", iptc, kCGImagePropertyIPTCByline)
        add("Caption", iptc, kCGImagePropertyIPTCCaptionAbstract)
        add("Author", png, kCGImagePropertyPNGAuthor)
        add("Comment", png, kCGImagePropertyPNGComment)
        add("Description", png, kCGImagePropertyPNGDescription)
        return out
    }

    /// Merges the fields of many pictures: one line per name with its distinct values.
    static func summary(_ pictures: [Data], group: String, limit: Int = 200) -> [(group: String, name: String, value: String)] {
        var order: [String] = []
        var values: [String: [String]] = [:]
        for picture in pictures.prefix(limit) {
            for field in fields(picture) {
                if values[field.name] == nil { order.append(field.name) }
                if !(values[field.name] ?? []).contains(field.value) { values[field.name, default: []].append(field.value) }
            }
        }
        return order.flatMap { name -> [(group: String, name: String, value: String)] in
            let list = values[name] ?? []
            // Every place on its own line, so that the map link works.
            if name == "GPSPosition" { return list.prefix(20).map { (group, name, $0) } }
            return [(group, name, list.prefix(5).joined(separator: "; ") + (list.count > 5 ? "; +\(list.count - 5)" : ""))]
        }
    }
}
