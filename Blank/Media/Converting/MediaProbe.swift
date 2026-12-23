import Foundation

/// What is inside a video or audio file (from ffprobe).
struct MediaProbe: Sendable {
    struct Video: Sendable {
        var codec = ""
        var pixelFormat = ""
        /// Size as shown on screen (rotation applied).
        var width = 0
        var height = 0
        var frameRate = 0.0
        var isRotated = false
        var isInterlaced = false
        /// Width of one pixel relative to its height (DV, DVD).
        var pixelAspect = 1.0
        var transfer = ""

        var isHDR: Bool { transfer == "smpte2084" || transfer == "arib-std-b67" }
        var isDeep: Bool { pixelFormat.contains("10") || pixelFormat.contains("12") || pixelFormat.contains("16") }
    }

    struct Audio: Sendable {
        var codec = ""
        var channels = 2
        var sampleRate = 48_000
        var bits = 16
        var isFloat = false
        var bitRate = 0
        var language: String?
    }

    struct Subtitle: Sendable {
        var codec = ""
        var language: String?

        var isText: Bool { ["subrip", "ass", "ssa", "mov_text", "webvtt", "text", "srt"].contains(codec) }
    }

    var video: Video?
    var audio: [Audio] = []
    var subtitles: [Subtitle] = []
    var hasCover = false
    var duration = 0.0

    static func read(_ url: URL, tools: Tools) async throws -> MediaProbe {
        let result = try await tools.ffprobe(["-v", "error", "-print_format", "json", "-show_streams", "-show_format", url.path])
        guard result.succeeded, let root = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any],
              let streams = root["streams"] as? [[String: Any]] else {
            throw CleanError(Phrase("clean.error.media.open"), details: result.stderrString)
        }
        var probe = MediaProbe()
        probe.duration = number((root["format"] as? [String: Any])?["duration"])
        for stream in streams {
            let language = ((stream["tags"] as? [String: Any])?["language"] as? String).flatMap { $0 == "und" ? nil : $0 }
            let codec = stream["codec_name"] as? String ?? ""
            switch stream["codec_type"] as? String {
            case "video":
                if ((stream["disposition"] as? [String: Any])?["attached_pic"] as? NSNumber)?.intValue == 1 {
                    probe.hasCover = true
                } else if probe.video == nil {
                    probe.video = video(stream, codec: codec)
                }
            case "audio":
                let format = stream["sample_fmt"] as? String ?? ""
                let raw = Int(number(stream["bits_per_raw_sample"])), stored = Int(number(stream["bits_per_sample"]))
                let isPCM = codec.hasPrefix("pcm_") || ["flac", "alac", "wavpack", "tta", "ape", "truehd", "mlp"].contains(codec)
                probe.audio.append(Audio(codec: codec, channels: max(1, Int(number(stream["channels"]))),
                                         sampleRate: Int(number(stream["sample_rate"])),
                                         bits: isPCM ? max(raw, stored, format.hasPrefix("s32") && raw == 0 ? 24 : 16) : 16,
                                         isFloat: codec.hasPrefix("pcm_f") || codec.hasPrefix("dsd"), bitRate: Int(number(stream["bit_rate"])),
                                         language: language))
            case "subtitle":
                probe.subtitles.append(Subtitle(codec: codec, language: language))
            default: break
            }
        }
        return probe
    }

    private static func video(_ stream: [String: Any], codec: String) -> Video {
        var video = Video()
        video.codec = codec
        video.pixelFormat = stream["pix_fmt"] as? String ?? ""
        video.width = Int(number(stream["width"]))
        video.height = Int(number(stream["height"]))
        let average = ratio(stream["avg_frame_rate"]), nominal = ratio(stream["r_frame_rate"])
        video.frameRate = average > 0 ? average : nominal
        video.isInterlaced = ["tt", "bb", "tb", "bt"].contains(stream["field_order"] as? String ?? "")
        video.transfer = stream["color_transfer"] as? String ?? ""
        let aspect = ratio((stream["sample_aspect_ratio"] as? String)?.replacingOccurrences(of: ":", with: "/"))
        if aspect > 0 { video.pixelAspect = aspect }
        for data in stream["side_data_list"] as? [[String: Any]] ?? [] {
            let rotation = Int(number(data["rotation"]))
            guard rotation % 360 != 0 else { continue }
            video.isRotated = true
            if abs(rotation) % 180 == 90 { swap(&video.width, &video.height) }
        }
        return video
    }

    private static func number(_ value: Any?) -> Double {
        if let number = value as? NSNumber { return number.doubleValue }
        let parsed = (value as? String).flatMap(Double.init) ?? 0
        return parsed.isFinite ? parsed : 0
    }

    private static func ratio(_ value: Any?) -> Double {
        let parts = (value as? String)?.split(separator: "/").compactMap { Double($0) } ?? []
        guard parts.count == 2, parts[1] > 0 else { return 0 }
        return parts[0] / parts[1]
    }
}
