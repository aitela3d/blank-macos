import Foundation

/// Every format the converter can write.
enum ConvertTarget: String, CaseIterable, Identifiable, Sendable {
    // Pictures
    case jpeg, png, heic, webp, avif, tiff, gif, pdf
    case apng, bmp, jp2, psd, tga, exr, ico, icns, ppm, pcx, sgi, qoi
    // Video
    case mp4, mov, mkv, webm, m4v, avi, wmv, flv, mpeg, ts, ogv, mxf
    case threeGP = "3gp"
    // Audio
    case mp3, m4a, wav, flac, aac, ogg, opus, aiff, alac, wma, ac3, caf, mp2, au, tta

    var id: String { rawValue }

    static let mainPhoto: [ConvertTarget] = [.jpeg, .png, .heic, .webp, .avif, .tiff, .gif, .pdf]
    static let morePhoto: [ConvertTarget] = [.apng, .bmp, .jp2, .psd, .tga, .exr, .ico, .icns, .ppm, .pcx, .sgi, .qoi]
    static let mainVideo: [ConvertTarget] = [.mp4, .mov, .mkv, .webm, .avi]
    static let moreVideo: [ConvertTarget] = [.m4v, .wmv, .flv, .mpeg, .ts, .ogv, .mxf, .threeGP]
    /// Moving pictures that a video can become.
    static let animations: [ConvertTarget] = [.gif, .webp, .apng]
    static let mainAudio: [ConvertTarget] = [.mp3, .m4a, .wav, .flac, .ogg, .opus, .aac]
    static let moreAudio: [ConvertTarget] = [.alac, .aiff, .wma, .ac3, .caf, .mp2, .au, .tta]

    static let photo = mainPhoto + morePhoto
    static let video = mainVideo + moreVideo
    static let audio = mainAudio + moreAudio

    var label: String {
        switch self {
        case .webp: "WebP"
        case .webm: "WebM"
        case .jp2: "JPEG 2000"
        case .m4a: "M4A (AAC)"
        case .alac: "ALAC (M4A)"
        case .ts: "MPEG-TS"
        default: rawValue.uppercased()
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .tiff: "tif"
        case .apng: "png"
        case .mpeg: "mpg"
        case .aiff: "aif"
        case .alac: "m4a"
        default: rawValue
        }
    }

    /// Extensions of files that already are in this format.
    var sameFormatExtensions: Set<String> {
        switch self {
        case .jpeg: ["jpg", "jpeg", "jpe", "jfif"]
        case .tiff: ["tif", "tiff"]
        case .heic: ["heic", "heif", "hif"]
        case .bmp: ["bmp", "dib"]
        case .jp2: ["jp2", "j2k", "jpf", "jpx"]
        case .mpeg: ["mpg", "mpeg", "mpe"]
        case .ts: ["ts", "mts", "m2ts", "m2t"]
        case .aiff: ["aif", "aiff", "aifc"]
        case .wav: ["wav", "wave"]
        case .ogg: ["ogg", "oga"]
        case .au: ["au", "snd"]
        default: [fileExtension]
        }
    }

    /// Nothing is lost in the sound or picture, so there is no quality to choose.
    var isLossless: Bool {
        [.png, .apng, .tiff, .bmp, .psd, .tga, .exr, .ico, .icns, .ppm, .pcx, .sgi, .qoi,
         .wav, .flac, .aiff, .alac, .caf, .au, .tta].contains(self)
    }
}

enum ConvertQuality: String, CaseIterable, Identifiable, Sendable {
    case high, medium, compact

    var id: String { rawValue }
    var titleKey: String { "convert.quality.\(rawValue)" }
    var hintKey: String { "convert.quality.\(rawValue).hint" }

    /// Picks one of three values.
    func pick<Value>(_ high: Value, _ medium: Value, _ compact: Value) -> Value {
        switch self {
        case .high: high
        case .medium: medium
        case .compact: compact
        }
    }
}

/// How the picture inside a video file is packed.
enum VideoCodec: String, CaseIterable, Identifiable, Sendable {
    /// Copies the video as it is when the container allows it, otherwise picks the best fit.
    case auto
    case h264, hevc, av1, vp9, prores
    /// Used only by the older containers, never offered as a choice.
    case mpeg4, mpeg2, wmv2, theora

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: L("convert.codec.auto")
        case .h264: "H.264"
        case .hevc: "HEVC (H.265)"
        case .av1: "AV1"
        case .vp9: "VP9"
        case .prores: "ProRes"
        case .mpeg4: "MPEG-4"
        case .mpeg2: "MPEG-2"
        case .wmv2: "WMV"
        case .theora: "Theora"
        }
    }
}

/// What to do with the chosen files.
struct ConvertRequest: Sendable {
    var photo: ConvertTarget = .jpeg
    var video: ConvertTarget = .mp4
    var audio: ConvertTarget = .mp3
    var codec: VideoCodec = .auto
    var quality: ConvertQuality = .high
    var removeMetadata = true
    /// Nil: next to the original.
    var folder: URL?

    func target(for kind: MediaKind) -> ConvertTarget? {
        switch kind {
        case .photo, .raw: photo
        case .video: video
        case .audio: audio
        case .document: nil
        }
    }
}
