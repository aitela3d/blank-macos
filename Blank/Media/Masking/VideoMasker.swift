import Foundation

/// Video masking: the same kinds of changes as photos, done with ffmpeg filters and re-encoded with
/// VideoToolbox (H.264/HEVC) at a high bitrate; audio and subtitles are copied unchanged.
enum VideoMasker {
    struct Probe: Sendable {
        let codec: String
        let pixelFormat: String
        let bitRate: Int
        let duration: Double
    }

    static func probe(_ url: URL, tools: Tools) async throws -> Probe {
        let result = try await tools.ffprobe(["-v", "error", "-select_streams", "V:0", "-print_format", "json",
                                              "-show_entries", "stream=codec_name,pix_fmt,bit_rate:format=bit_rate,duration", url.path])
        guard result.succeeded,
              let root = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any],
              let stream = (root["streams"] as? [[String: Any]])?.first else {
            throw CleanError(Phrase("mask.error.video.probe"), details: result.stderrString)
        }
        let format = root["format"] as? [String: Any]
        let streamRate = Int(stream["bit_rate"] as? String ?? "") ?? 0
        let formatRate = Int(format?["bit_rate"] as? String ?? "") ?? 0
        return Probe(
            codec: stream["codec_name"] as? String ?? "",
            pixelFormat: stream["pix_fmt"] as? String ?? "yuv420p",
            bitRate: streamRate > 0 ? streamRate : Int(Double(formatRate) * 0.9),
            duration: Double(format?["duration"] as? String ?? "") ?? 0
        )
    }

    /// The ffmpeg filter chain for `params` (expressions keep sizes even and work for any input size).
    static func filterChain(_ params: MaskParams, tenBit: Bool) -> String {
        let theta = params.rotation * .pi / 180
        let c = abs(cos(theta)), s = abs(sin(theta))
        func n(_ v: Double) -> String { String(format: "%.6f", v) }
        let fit = "min(iw/(iw*\(n(c))+ih*\(n(s))),ih/(iw*\(n(s))+ih*\(n(c))))"
        var filters: [String] = []
        filters.append("rotate=angle=\(n(theta)):ow=iw:oh=ih:fillcolor=black")
        let w = "trunc(iw*\(fit)*\(n(1 - params.cropLeft - params.cropRight))/2)*2"
        let h = "trunc(ih*\(fit)*\(n(1 - params.cropTop - params.cropBottom))/2)*2"
        let x = "(iw-iw*\(fit))/2+iw*\(fit)*\(n(params.cropLeft))"
        let y = "(ih-ih*\(fit))/2+ih*\(fit)*\(n(params.cropTop))"
        filters.append("crop=w='\(w)':h='\(h)':x='\(x)':y='\(y)'")
        filters.append("scale=w='trunc(iw*\(n(params.scale))/2)*2':h='trunc(ih*\(n(params.scale))/2)*2':flags=lanczos")
        filters.append("eq=brightness=\(n(params.brightness)):contrast=\(n(1 + params.contrast)):saturation=\(n(1 + params.saturation)):gamma=\(n(1 + params.gamma))")
        // Order matters for speed: everything that works on YUV comes first, the RGB-only colour
        // temperature last (an RGB frame in the middle makes every later filter several times slower).
        // A slight blur is a negative 3×3 unsharp: same effect as a tiny Gaussian, much faster at 4K.
        if params.blurRadius > 0 { filters.append("unsharp=3:3:\(n(-params.blurRadius * 0.8)):3:3:0") }
        if params.sharpenAmount > 0 { filters.append("unsharp=5:5:\(n(params.sharpenAmount)):5:5:0") }
        if params.vignette > 0 { filters.append("vignette=angle=\(n(params.vignette * 2))") }
        // ffmpeg noise strength ≈ uniform amplitude in 8-bit levels: σ·255·√3.
        let luma = params.noise * 255 * 3.0.squareRoot()
        let chroma = luma * params.colorNoise
        filters.append("noise=c0s=\(Int(luma.rounded())):c0f=t+u:c1s=\(max(1, Int(chroma.rounded()))):c1f=t+u:c2s=\(max(1, Int(chroma.rounded()))):c2f=t+u")
        if params.temperature != 0 {
            filters.append("colortemperature=temperature=\(n(6500 + params.temperature))")
        }
        filters.append("format=\(tenBit ? "p010le" : "yuv420p")")
        return filters.joined(separator: ",")
    }

    static func encoderArgs(probe: Probe, format: MediaFormat) -> [String] {
        let tenBit = probe.pixelFormat.contains("10")
        let target = max(probe.bitRate * 3 / 2, 4_000_000)
        let rate = ["-b:v", "\(target)", "-maxrate", "\(target * 2)", "-bufsize", "\(target * 2)"]
        if format == .mpeg {
            // MPEG program stream: MPEG-2 video at high constant quality (VideoToolbox has no MPEG-2).
            return ["-c:v", "mpeg2video", "-q:v", "3", "-maxrate", "\(max(target * 2, 15_000_000))", "-bufsize", "1835008"]
        }
        if format == .threeGP {
            return ["-c:v", "h264_videotoolbox"] + rate
        }
        if format == .webm {
            // The bundled VP9 encoder makes 8-bit video only.
            if tenBit { return ["-c:v", "libsvtav1", "-preset", "8", "-crf", "20"] }
            return ["-c:v", "libvpx-vp9", "-crf", "18", "-b:v", "0", "-row-mt", "1", "-deadline", "good", "-cpu-used", "4"]
        }
        if probe.codec == "h264" && !tenBit {
            return ["-c:v", "h264_videotoolbox"] + rate
        }
        var args = ["-c:v", "hevc_videotoolbox"] + rate + (tenBit ? ["-profile:v", "main10"] : [])
        if format.isQuickTimeFamily { args += ["-tag:v", "hvc1"] }
        return args
    }

    /// Masks the video at `file` in place (work copy). `progress` gets 0…1.
    static func apply(_ params: MaskParams, file: URL, format: MediaFormat, tools: Tools, work: WorkArea,
                      progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let muxer = FFmpegCleaner.muxer(for: format), format.kind == .video else { throw CleanError(Phrase("mask.skip.format")) }
        let info = try await probe(file, tools: tools)
        let tenBit = info.pixelFormat.contains("10")
        let output = work.url("masked.\(file.pathExtension)")
        var args = ["-v", "error", "-i", file.path, "-map", "0:V:0", "-map", "0:a?"]
        if format != .avi && format != .mpeg { args += ["-map", "0:s?", "-c:s", "copy"] }
        args += ["-vf", filterChain(params, tenBit: tenBit)]
        args += encoderArgs(probe: info, format: format)
        args += ["-c:a", "copy", "-map_metadata", "-1", "-map_chapters", "-1"]
        args += ["-progress", "pipe:1", "-nostats", "-f", muxer, "-y", output.path]
        let duration = max(info.duration, 0.001)
        let result = try await tools.ffmpeg(args, timeout: 6 * 3600) { line in
            if line.hasPrefix("out_time_us="), let micros = Double(line.dropFirst("out_time_us=".count)) {
                progress(min(1, max(0, micros / 1_000_000 / duration)))
            }
        }
        guard result.succeeded, SafeWriter.fileSize(output) > 0 else {
            throw CleanError(Phrase("mask.error.video.encode"), details: result.stderrString)
        }
        _ = try FileManager.default.replaceItemAt(file, withItemAt: output, backupItemName: nil, options: [.usingNewMetadataOnly])
    }

    /// The result must decode.
    static func verifyDecodes(_ url: URL, tools: Tools) async throws {
        let result = try await tools.ffmpeg(["-v", "error", "-i", url.path, "-map", "0:V:0?", "-map", "0:a:0?",
                                             "-t", "2", "-f", "null", "-"])
        guard result.succeeded, result.stderrString.isEmpty else {
            throw CleanError(Phrase("clean.error.verify"), details: result.stderrString)
        }
    }
}
