import Foundation

/// Pictures embedded in an SVG as base64 `data:` URIs. A photo placed on a drawing keeps its own EXIF
/// (GPS, camera), so these are found, cleaned and put back.
enum DataURIImages {
    struct Item: Sendable {
        /// Byte range of the base64 text.
        let range: Range<Int>
        let fileExtension: String
        let data: Data
    }

    private static let extensions = [
        "jpeg": "jpg", "jpg": "jpg", "png": "png", "webp": "webp", "gif": "gif", "tiff": "tif", "heic": "heic", "avif": "avif",
    ]

    static func find(in document: Data) -> [Item] {
        var out: [Item] = []
        let bytes = [UInt8](document)
        let start = Data("data:image/".utf8)
        let marker = Data(";base64,".utf8)
        var from = document.startIndex
        while let hit = document.range(of: start, in: from..<document.endIndex) {
            from = hit.upperBound
            // The type and its parameters are short: "jpeg;charset=utf-8;base64,".
            let limit = min(document.endIndex, hit.upperBound + 80)
            guard let base64 = document.range(of: marker, in: hit.upperBound..<limit) else { continue }
            let type = String(decoding: document[hit.upperBound..<base64.lowerBound], as: UTF8.self)
                .split(separator: ";").first.map { $0.lowercased() } ?? ""
            guard let ext = extensions[type] else { continue }
            let first = base64.upperBound - document.startIndex
            var end = first
            var text: [UInt8] = []
            scan: while end < bytes.count {
                switch bytes[end] {
                case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2B, 0x2F, 0x3D:
                    text.append(bytes[end])
                    end += 1
                case 0x20, 0x09, 0x0A, 0x0D:
                    end += 1
                case 0x26:
                    // Line breaks may be written as "&#10;".
                    guard let close = bytes[end..<min(end + 8, bytes.count)].firstIndex(of: 0x3B),
                          end + 1 < bytes.count, bytes[end + 1] == 0x23 else { break scan }
                    end = close + 1
                default:
                    break scan
                }
            }
            if let data = Data(base64Encoded: Data(text)), !data.isEmpty {
                out.append(Item(range: first..<end, fileExtension: ext, data: data))
            }
            from = document.startIndex + end
        }
        return out
    }

    /// Puts new picture data in place of the found items (`replacements` by item index).
    static func replace(_ items: [Item], with replacements: [Int: Data], in document: Data) -> Data {
        var out = Data()
        var position = 0
        for (index, item) in items.enumerated() {
            guard let data = replacements[index] else { continue }
            out.append(document[(document.startIndex + position)..<(document.startIndex + item.range.lowerBound)])
            out.append(data.base64EncodedData())
            position = item.range.upperBound
        }
        out.append(document[(document.startIndex + position)...])
        return out
    }
}
