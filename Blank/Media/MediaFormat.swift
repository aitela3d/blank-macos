import Foundation

enum MediaKind: String, Sendable, CaseIterable {
    case photo
    case raw
    case video
    case audio
    case document

    var systemImage: String {
        switch self {
        case .photo: "photo"
        case .raw: "camera.aperture"
        case .video: "film"
        case .audio: "waveform"
        case .document: "doc.text"
        }
    }
}

/// Every file format the Media tab accepts. Detection is by file extension (case-insensitive).
enum MediaFormat: String, Sendable, CaseIterable, Codable {
    case jpeg, png, heic, webp, tiff, gif, avif, bmp, svg
    case dng, cr2, cr3, nef, arw, raf, orf, rw2
    case mp4, mov, m4v, mkv, webm, avi, mpeg
    case threeGP = "3gp"
    case mp3, m4a, wav, flac, ogg, opus, aiff
    case pdf, docx, xlsx, pptx
    /// Formats that can be viewed and converted, but not cleaned or edited.
    case otherPhoto, otherRaw, otherVideo, otherAudio

    private static let extensionMap: [String: MediaFormat] = [
        "jpg": .jpeg, "jpeg": .jpeg, "jpe": .jpeg, "jfif": .jpeg,
        "png": .png,
        "heic": .heic, "heif": .heic, "hif": .heic,
        "webp": .webp,
        "tif": .tiff, "tiff": .tiff,
        "gif": .gif,
        "avif": .avif,
        "bmp": .bmp,
        "svg": .svg,
        "dng": .dng, "cr2": .cr2, "cr3": .cr3, "nef": .nef, "arw": .arw, "raf": .raf, "orf": .orf, "rw2": .rw2,
        "mp4": .mp4, "mov": .mov, "m4v": .m4v, "mkv": .mkv, "webm": .webm, "avi": .avi,
        "mpg": .mpeg, "mpeg": .mpeg, "3gp": .threeGP,
        "mp3": .mp3, "m4a": .m4a, "wav": .wav, "wave": .wav, "flac": .flac, "ogg": .ogg, "oga": .ogg,
        "opus": .opus, "aif": .aiff, "aiff": .aiff,
        "pdf": .pdf, "docx": .docx, "xlsx": .xlsx, "pptx": .pptx,
    ].merging(convertOnlyExtensions) { first, _ in first }

    private static let convertOnlyExtensions: [String: MediaFormat] = {
        let groups: [(MediaFormat, String)] = [
            (.otherPhoto, "psd psb tga jp2 j2k jpf jpx jxl exr hdr ico icns cur heics avifs apng mpo ppm pgm pbm pnm pam pcx sgi qoi dds xbm dpx pict pct dib"),
            (.otherRaw, "crw nrw srw pef srf sr2 erf kdc dcr 3fr fff iiq mrw rwl mos"),
            (.otherVideo, "wmv asf flv f4v ts mts m2ts m2t vob ogv ogm 3g2 mxf dv rm rmvb divx m1v m2v mpe mjpeg mjpg nut y4m amv wtv h264 hevc"),
            (.otherAudio, "aac wma ac3 eac3 amr awb caf ape wv tta dts au snd mka mp2 m4b m4r aifc spx ra mpc voc w64 3ga gsm dsf dff"),
        ]
        var map: [String: MediaFormat] = [:]
        for (format, list) in groups {
            for ext in list.split(separator: " ") { map[String(ext)] = format }
        }
        return map
    }()

    init?(url: URL) {
        guard let format = Self.extensionMap[url.pathExtension.lowercased()] else { return nil }
        self = format
    }

    static func isSupported(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard extensionMap[ext] != nil else { return false }
        // ".ts" and ".mts" are also program texts (TypeScript).
        return ext == "ts" || ext == "mts" ? looksLikeTransportStream(url) : true
    }

    /// MPEG transport streams have the byte 0x47 at the start of every packet of 188 bytes
    /// (192 bytes in camera files, where it comes after four other bytes).
    private static func looksLikeTransportStream(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 197), head.count == 197 else { return false }
        let bytes = [UInt8](head)
        return (bytes[0] == 0x47 && bytes[188] == 0x47) || (bytes[4] == 0x47 && bytes[196] == 0x47)
    }

    /// Can be viewed and converted, but not cleaned, masked or edited.
    var isConvertOnly: Bool {
        [.otherPhoto, .otherRaw, .otherVideo, .otherAudio].contains(self)
    }

    var kind: MediaKind {
        switch self {
        case .jpeg, .png, .heic, .webp, .tiff, .gif, .avif, .bmp, .svg, .otherPhoto: .photo
        case .dng, .cr2, .cr3, .nef, .arw, .raf, .orf, .rw2, .otherRaw: .raw
        case .mp4, .mov, .m4v, .mkv, .webm, .avi, .mpeg, .threeGP, .otherVideo: .video
        case .mp3, .m4a, .wav, .flac, .ogg, .opus, .aiff, .otherAudio: .audio
        case .pdf, .docx, .xlsx, .pptx: .document
        }
    }

    /// Short uppercase label for the UI.
    var label: String {
        switch self {
        case .jpeg: "JPEG"
        case .heic: "HEIC"
        default: rawValue.uppercased()
        }
    }

    /// Label for one file: formats without a case of their own are called by their extension.
    func label(for url: URL) -> String {
        isConvertOnly ? url.pathExtension.uppercased() : label
    }

    /// ZIP packages with XML parts inside.
    var isOffice: Bool { [.docx, .xlsx, .pptx].contains(self) }

    /// QuickTime/ISO-BMFF family (exiftool can write these).
    var isQuickTimeFamily: Bool {
        [.mp4, .mov, .m4v, .m4a, .threeGP].contains(self)
    }

    /// Formats where ffprobe adds useful container/stream tags on top of exiftool.
    var usesFFprobeForReading: Bool {
        [.mkv, .webm, .avi, .mp3, .wav, .flac, .ogg, .opus, .aiff, .otherVideo, .otherAudio].contains(self)
    }

    /// Formats whose tags are changed by an ffmpeg remux (exiftool cannot write them).
    var editsWithFFmpeg: Bool {
        [.mkv, .webm, .avi, .mp3, .wav, .flac, .ogg, .opus, .aiff].contains(self)
    }

    /// MPEG program streams have no metadata fields at all: the file content is never rewritten.
    var hasNoEmbeddedMetadata: Bool {
        self == .mpeg
    }

    /// Photos that masking can process (RAW is skipped on purpose).
    var isMaskablePhoto: Bool {
        [.jpeg, .png, .heic, .webp, .tiff, .avif].contains(self)
    }
}
