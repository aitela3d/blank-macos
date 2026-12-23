import CoreImage
import Foundation
import ImageIO

/// HDR photos carry a second, small picture (a "gain map") that tells the screen how much brighter to
/// show highlights. Removing all metadata also removed what links that picture to the photo, so the
/// cleaner keeps the link: it says nothing about the person or the device.
enum GainMap {
    static func exists(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return false }
        return [kCGImageAuxiliaryDataTypeISOGainMap, kCGImageAuxiliaryDataTypeHDRGainMap].contains {
            CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), $0) != nil
        }
    }

    /// How many times brighter than white the photo gets on an HDR screen (1 = an ordinary photo).
    static func headroom(_ url: URL) -> Double {
        guard let image = CIImage(contentsOf: url, options: [.expandToHDR: true]) else { return 1 }
        return Double(image.contentHeadroom)
    }

    /// Older iPhone photos keep the brightness of the gain map in two numbers of Apple's maker note
    /// (HDRHeadroom and HDRGain). exiftool cannot create a maker note, only copy one, so this makes a
    /// tiny JPEG that holds just these two numbers to copy from.
    static func appleNoteDonor(headroom: Double, gain: Double) -> Data? {
        guard headroom.isFinite, gain.isFinite, abs(headroom) < 2000, abs(gain) < 2000 else { return nil }
        func u16(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        func u32(_ v: Int) -> [UInt8] { u16((v >> 16) & 0xFFFF) + u16(v & 0xFFFF) }
        func rational(_ v: Double) -> [UInt8] {
            let scaled = UInt32(bitPattern: Int32((v * 1_000_000).rounded()))
            return u32(Int(scaled)) + u32(1_000_000)
        }
        // Maker note: header, two signed rationals (offsets count from the start of the note).
        let header = Array("Apple iOS\0".utf8) + [0, 1] + Array("MM".utf8)
        let dataStart = header.count + 2 + 12 * 2 + 4
        var note = header + u16(2)
        note += u16(33) + u16(10) + u32(1) + u32(dataStart)
        note += u16(48) + u16(10) + u32(1) + u32(dataStart + 8)
        note += u32(0) + rational(headroom) + rational(gain)
        // TIFF: IFD0 → ExifIFD → MakerNote.
        var tiff: [UInt8] = Array("MM".utf8) + [0, 0x2A] + u32(8)
        tiff += u16(1) + u16(0x8769) + u16(4) + u32(1) + u32(26) + u32(0)
        tiff += u16(1) + u16(0x927C) + u16(7) + u32(note.count) + u32(44) + u32(0) + note
        let exif = Array("Exif\0\0".utf8) + tiff
        // A 1×1 grey picture so that the donor is a valid JPEG.
        var jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE1] + u16(exif.count + 2) + exif
        jpeg += [0xFF, 0xDB, 0x00, 0x43, 0x00] + [UInt8](repeating: 1, count: 64)
        jpeg += [0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x01, 0x00, 0x01, 0x01, 0x01, 0x11, 0x00]
        jpeg += [0xFF, 0xC4, 0x00, 0x14, 0x00, 0x01] + [UInt8](repeating: 0, count: 15) + [0x00]
        jpeg += [0xFF, 0xC4, 0x00, 0x14, 0x10, 0x01] + [UInt8](repeating: 0, count: 15) + [0x00]
        jpeg += [0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, 0x7F, 0xFF, 0xD9]
        return Data(jpeg)
    }
}
