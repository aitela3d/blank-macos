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
    case pdf, docx

    private static let extensionMap: [String: MediaFormat] = [
        "jpg": .jpeg, "jpeg": .jpeg, "jpe": .jpeg,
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
        "pdf": .pdf, "docx": .docx,
    ]

    init?(url: URL) {
        guard let format = Self.extensionMap[url.pathExtension.lowercased()] else { return nil }
        self = format
    }

    static func isSupported(_ url: URL) -> Bool {
        extensionMap[url.pathExtension.lowercased()] != nil
    }

    var kind: MediaKind {
        switch self {
        case .jpeg, .png, .heic, .webp, .tiff, .gif, .avif, .bmp, .svg: .photo
        case .dng, .cr2, .cr3, .nef, .arw, .raf, .orf, .rw2: .raw
        case .mp4, .mov, .m4v, .mkv, .webm, .avi, .mpeg, .threeGP: .video
        case .mp3, .m4a, .wav, .flac, .ogg, .opus, .aiff: .audio
        case .pdf, .docx: .document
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

    /// QuickTime/ISO-BMFF family (exiftool can write these).
    var isQuickTimeFamily: Bool {
        [.mp4, .mov, .m4v, .m4a, .threeGP].contains(self)
    }

    /// Formats where ffprobe adds useful container/stream tags on top of exiftool.
    var usesFFprobeForReading: Bool {
        [.mkv, .webm, .avi, .mp3, .wav, .flac, .ogg, .opus, .aiff].contains(self)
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
