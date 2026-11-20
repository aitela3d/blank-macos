import Foundation

/// Rewrites a PNG keeping only chunks needed to display it. Pixel data (IDAT) is copied byte
/// for byte, so the image is identical. Removes text (tEXt/zTXt/iTXt: ComfyUI, A1111…),
/// eXIf, C2PA (caBX), time, and any unknown ancillary chunk.
enum PNGChunkFilter {
    static let signature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    /// Chunks kept always.
    static let essential: Set<String> = [
        "IHDR", "PLTE", "IDAT", "IEND", "tRNS", "gAMA", "cHRM", "sRGB", "sBIT", "pHYs", "cICP", "mDCv", "cLLi",
        // APNG animation.
        "acTL", "fcTL", "fdAT",
    ]

    enum FilterError: Error { case notPNG, truncated }

    /// - Parameters:
    ///   - keepICC: keep the iCCP color profile chunk.
    ///   - keepExifAndXMP: keep eXIf and the XMP iTXt chunk (the "keep essentials" preset writes the
    ///     kept date/camera there after exiftool removed everything else).
    static func filter(_ data: Data, keepICC: Bool, keepExifAndXMP: Bool = false) throws -> Data {
        guard data.count >= 8, data.prefix(8) == signature else { throw FilterError.notPNG }
        var out = signature
        var offset = 8
        let bytes = [UInt8](data)
        var sawEnd = false
        while offset + 12 <= bytes.count {
            let length = Int(UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3]))
            let total = 12 + length
            guard length >= 0, offset + total <= bytes.count else { throw FilterError.truncated }
            let type = String(decoding: bytes[(offset + 4)..<(offset + 8)], as: UTF8.self)
            var keep = essential.contains(type) || (keepICC && type == "iCCP")
            if keepExifAndXMP {
                if type == "eXIf" { keep = true }
                if type == "iTXt" {
                    let body = bytes[(offset + 8)..<(offset + 8 + length)]
                    let keyword = body.prefix { $0 != 0 }
                    keep = String(decoding: keyword, as: UTF8.self) == "XML:com.adobe.xmp"
                }
            }
            if keep {
                out.append(contentsOf: bytes[offset..<(offset + total)])
            }
            offset += total
            if type == "IEND" {
                sawEnd = true
                break
            }
        }
        guard sawEnd else { throw FilterError.truncated }
        return out
    }

    static func filterFile(_ url: URL, keepICC: Bool, keepExifAndXMP: Bool = false) throws {
        let data = try Data(contentsOf: url)
        let filtered = try filter(data, keepICC: keepICC, keepExifAndXMP: keepExifAndXMP)
        if filtered != data {
            try filtered.write(to: url, options: .atomic)
        }
    }
}
