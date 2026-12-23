import Foundation

/// Converts video and audio with the bundled ffmpeg. Streams that the new format can hold are copied
/// without any loss; the rest is encoded (H.264 and HEVC on the video chip of the Mac).
struct VideoConverter: Sendable {
    let tools: Tools

    enum Subtitles: Sendable { case none, quickTime, matroska, webVTT }

    /// What one container can hold.
    struct Container: Sendable {
        let muxer: String
        /// Offered codecs; the first one is used when nothing is chosen.
        let codecs: [VideoCodec]
        let copiesVideo: Set<String>
        let audio: ConvertTarget
        let copiesAudio: Set<String>
        var severalAudio = true
        var subtitles = Subtitles.none
        var keepsRotation = false
        var fixedFrameRate = false
    }

    static func container(_ target: ConvertTarget) -> Container? {
        switch target {
        case .mp4, .m4v:
            Container(muxer: "mp4", codecs: target == .mp4 ? [.h264, .hevc, .av1] : [.h264, .hevc], copiesVideo: ["h264", "hevc", "av1"],
                      audio: .m4a, copiesAudio: ["aac", "ac3", "eac3", "alac", "mp3"], subtitles: .quickTime, keepsRotation: true)
        case .mov:
            Container(muxer: "mov", codecs: [.h264, .hevc, .prores], copiesVideo: ["h264", "hevc", "prores"], audio: .m4a,
                      copiesAudio: ["aac", "ac3", "eac3", "alac", "mp3", "pcm_s16le", "pcm_s16be", "pcm_s24le", "pcm_s24be", "pcm_f32le"],
                      subtitles: .quickTime, keepsRotation: true)
        case .mkv:
            Container(muxer: "matroska", codecs: [.h264, .hevc, .av1, .vp9],
                      copiesVideo: ["h264", "hevc", "av1", "vp8", "vp9", "mpeg4", "mpeg2video", "mpeg1video", "prores", "theora", "ffv1"],
                      audio: .m4a, copiesAudio: ["aac", "mp3", "mp2", "ac3", "eac3", "dts", "truehd", "flac", "opus", "vorbis", "alac",
                                                 "pcm_s16le", "pcm_s24le"], subtitles: .matroska, keepsRotation: true)
        case .webm:
            Container(muxer: "webm", codecs: [.vp9, .av1], copiesVideo: ["vp8", "vp9", "av1"], audio: .opus,
                      copiesAudio: ["opus", "vorbis"], subtitles: .webVTT)
        case .avi:
            Container(muxer: "avi", codecs: [.mpeg4], copiesVideo: ["mpeg4", "mjpeg", "msmpeg4v3", "msmpeg4v2"], audio: .mp3,
                      copiesAudio: ["mp3", "ac3", "mp2", "pcm_s16le"], fixedFrameRate: true)
        case .wmv:
            Container(muxer: "asf", codecs: [.wmv2], copiesVideo: ["wmv1", "wmv2", "wmv3", "vc1"], audio: .wma,
                      copiesAudio: ["wmav1", "wmav2", "wmapro"], fixedFrameRate: true)
        case .flv:
            Container(muxer: "flv", codecs: [.h264], copiesVideo: ["h264", "flv1"], audio: .m4a, copiesAudio: ["aac", "mp3"], severalAudio: false)
        case .mpeg:
            Container(muxer: "vob", codecs: [.mpeg2], copiesVideo: ["mpeg2video", "mpeg1video"], audio: .mp2, copiesAudio: ["mp2", "ac3"],
                      fixedFrameRate: true)
        case .ts:
            Container(muxer: "mpegts", codecs: [.h264], copiesVideo: ["h264", "hevc", "mpeg2video"], audio: .m4a,
                      copiesAudio: ["aac", "ac3", "eac3", "mp2", "mp3"])
        case .ogv:
            Container(muxer: "ogv", codecs: [.theora], copiesVideo: ["theora"], audio: .ogg, copiesAudio: ["vorbis", "flac"])
        case .threeGP:
            Container(muxer: "3gp", codecs: [.h264], copiesVideo: ["h264", "h263"], audio: .m4a, copiesAudio: ["aac", "amr_nb", "amr_wb"],
                      severalAudio: false, keepsRotation: true)
        case .mxf:
            Container(muxer: "mxf", codecs: [.mpeg2], copiesVideo: ["mpeg2video"], audio: .wav, copiesAudio: ["pcm_s16le"], fixedFrameRate: true)
        default: nil
        }
    }

    /// ffmpeg muxer and the codecs an audio file of this format holds as they are.
    private static func audioContainer(_ target: ConvertTarget) -> (muxer: String, copies: Set<String>)? {
        switch target {
        case .mp3: ("mp3", ["mp3"])
        case .m4a: ("ipod", ["aac"])
        case .alac: ("ipod", ["alac"])
        case .aac: ("adts", ["aac"])
        case .ogg: ("ogg", ["vorbis"])
        case .opus: ("opus", ["opus"])
        case .flac: ("flac", ["flac"])
        case .wav: ("wav", [])
        case .aiff: ("aiff", [])
        case .caf: ("caf", [])
        case .au: ("au", [])
        case .wma: ("asf", ["wmav2"])
        case .ac3: ("ac3", ["ac3"])
        case .mp2: ("mp2", ["mp2"])
        case .tta: ("tta", ["tta"])
        default: nil
        }
    }

    struct Job: Sendable {
        let input: URL
        let output: URL
        let target: ConvertTarget
        let quality: ConvertQuality
        let codec: VideoCodec
        let removeMetadata: Bool
        let sameExtension: Bool
        let work: WorkArea
        let progress: @Sendable (Double) -> Void
    }

    enum Outcome: Sendable {
        case converted(notes: [Phrase])
        /// The file already is what was asked for.
        case alreadyThere
    }

    // MARK: - Entry points

    func convert(_ job: Job) async throws -> Outcome {
        let probe = try await MediaProbe.read(job.input, tools: tools)
        guard probe.video != nil || !probe.audio.isEmpty else { throw CleanError(Phrase("clean.error.media.nostreams")) }
        if ConvertTarget.animations.contains(job.target) {
            guard let video = probe.video else { throw CleanError(Phrase("convert.error.novideo")) }
            guard probe.duration <= 300 else { throw CleanError(Phrase("convert.error.gif.long")) }
            let filters = Self.filters(video, tenBit: false, maxSide: nil, format: nil)
            try await makeAnimation(job, input: ["-i", job.input.path], filters: filters, width: Int(Double(video.width) * video.pixelAspect),
                                    height: video.height, frameRate: video.frameRate, duration: probe.duration, hasAlpha: false)
            return .converted(notes: probe.audio.isEmpty ? [] : [Phrase("convert.note.nosound")])
        }
        if let audio = Self.audioContainer(job.target) {
            return try await convertAudio(job, probe: probe, muxer: audio.muxer, copies: audio.copies)
        }
        guard let container = Self.container(job.target) else { throw CleanError(Phrase("clean.error.unsupported")) }
        guard let video = probe.video else { throw CleanError(Phrase("convert.error.novideo")) }
        return try await convertVideo(job, probe: probe, video: video, container: container)
    }

    /// GIF, WebP and other moving pictures → a new animation or a video.
    func convertAnimation(_ job: Job) async throws -> Outcome {
        let isVideo = ConvertTarget.video.contains(job.target)
        let frames = try Animation.extract(job.input, opaque: isVideo, work: job.work)
        guard let size = ContentVerifier.imageDecodes(frames.list.deletingLastPathComponent().appendingPathComponent("0.png")) else {
            throw CleanError(Phrase("clean.error.decode.original"))
        }
        let input = ["-f", "concat", "-safe", "0", "-i", frames.list.path]
        guard isVideo, let container = Self.container(job.target) else {
            try await makeAnimation(job, input: input, filters: [], width: size.width, height: size.height, frameRate: 0,
                                    duration: frames.duration, hasAlpha: frames.hasAlpha)
            return .converted(notes: [])
        }
        var video = MediaProbe.Video()
        video.width = size.width
        video.height = size.height
        video.frameRate = 25
        let codec = container.codecs.contains(job.codec) ? job.codec : container.codecs[0]
        var filters = Self.filters(video, tenBit: false, maxSide: job.quality == .compact ? 1080 : nil, format: nil)
        filters.append("scale=out_color_matrix=bt709:out_range=tv,format=\(Self.pixelFormat(codec, tenBit: false))")
        try await encode(job, duration: frames.duration, codec: codec, tenBit: false) { encoder in
            var args = input + ["-map", "0:v:0", "-vf", filters.joined(separator: ",")] + encoder
            args += ["-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709"]
            if container.fixedFrameRate { args += ["-r", "25"] }
            return args + Self.muxerArgs(container.muxer, removeMetadata: true)
        }
        try await verify(job.output, duration: frames.duration, wantsVideo: true, audioCount: 0)
        return .converted(notes: [])
    }

    // MARK: - Video

    private func convertVideo(_ job: Job, probe: MediaProbe, video: MediaProbe.Video, container: Container) async throws -> Outcome {
        var notes: [Phrase] = []
        let wanted = container.codecs.contains(job.codec) ? job.codec : .auto
        let sameCodec = wanted == .auto || Self.codecName(wanted) == video.codec
        let copiesVideo = job.quality == .high && sameCodec && container.copiesVideo.contains(video.codec)
            && (!video.isRotated || container.keepsRotation)
        var tracks = probe.audio
        if !container.severalAudio, tracks.count > 1 {
            notes.append(Phrase("convert.note.first.track", tracks.count))
            tracks = [tracks[0]]
        }
        let copiesAudio = tracks.map { job.quality == .high && container.copiesAudio.contains($0.codec) }
        if job.sameExtension, copiesVideo, copiesAudio.allSatisfy({ $0 }) { return .alreadyThere }

        // Picture.
        let keepsHDR = video.isHDR && (wanted == .auto ? container.codecs.contains(where: Self.holdsHDR) : Self.holdsHDR(wanted))
        var codec = wanted == .auto ? container.codecs[0] : wanted
        if wanted == .auto, keepsHDR, let deep = container.codecs.first(where: Self.holdsHDR) { codec = deep }
        let tenBit = (keepsHDR || video.isDeep) && Self.holdsHDR(codec)
        let filters = Self.filters(video, tenBit: tenBit, toneMap: video.isHDR && !keepsHDR, maxSide: job.quality == .compact ? 1080 : nil,
                                   format: Self.pixelFormat(codec, tenBit: tenBit, alpha: video.pixelFormat.hasPrefix("yuva")))
        if !copiesVideo, video.isHDR, !keepsHDR { notes.append(Phrase("clean.note.hdr.lost")) }

        // Sound and subtitles.
        var streams = ["-map", "0:V:0"]
        for index in tracks.indices { streams += ["-map", "0:a:\(index)"] }
        var settings: [String] = []
        for (index, track) in tracks.enumerated() {
            settings += copiesAudio[index] ? ["-c:a:\(index)", "copy"]
                : Self.audioArgs(container.audio, track: track, quality: job.quality, stream: index)
            if let language = track.language { settings += ["-metadata:s:a:\(index)", "language=\(language)"] }
        }
        var subtitleIndex = 0
        for (index, subtitle) in probe.subtitles.enumerated() {
            guard let codec = Self.subtitleCodec(subtitle, container.subtitles) else { continue }
            streams += ["-map", "0:s:\(index)"]
            settings += ["-c:s:\(subtitleIndex)", codec]
            if let language = subtitle.language { settings += ["-metadata:s:s:\(subtitleIndex)", "language=\(language)"] }
            subtitleIndex += 1
        }
        if subtitleIndex < probe.subtitles.count { notes.append(Phrase("convert.note.subtitles")) }

        let finish = settings + Self.muxerArgs(container.muxer, removeMetadata: job.removeMetadata)
        var copied = false
        if copiesVideo {
            var args = ["-i", job.input.path] + streams + ["-c:v", "copy"]
            if video.codec == "hevc", ["mp4", "mov"].contains(container.muxer) { args += ["-tag:v", "hvc1"] }
            do {
                try await run(args + finish, job: job, duration: probe.duration)
                try await verify(job.output, duration: probe.duration, wantsVideo: true, audioCount: tracks.count)
                copied = true
            } catch let error as CleanError where !error.isCancellation && !error.isFullDisk {
                // Some files cannot be repacked as they are: then the video is encoded again.
            }
        }
        if !copied {
            let rate = Self.frameRate(video.frameRate, container: container, codec: codec)
            try await encode(job, duration: probe.duration, codec: codec, tenBit: tenBit) { encoder in
                var args = ["-i", job.input.path] + streams + ["-vf", filters.joined(separator: ",")] + encoder
                if codec == .hevc, ["mp4", "mov"].contains(container.muxer) { args += ["-tag:v", "hvc1"] }
                if let rate { args += ["-r", rate] }
                return args + finish
            }
            try await verify(job.output, duration: probe.duration, wantsVideo: true, audioCount: tracks.count)
        }
        if copied { notes.append(Phrase("convert.note.copied")) }
        return .converted(notes: notes)
    }

    /// Encodes on the video chip; when it refuses (unusual size, very old or future Mac), in software.
    private func encode(_ job: Job, duration: Double, codec: VideoCodec, tenBit: Bool, arguments: ([String]) -> [String]) async throws {
        do {
            try await run(arguments(Self.videoArgs(codec, quality: job.quality, tenBit: tenBit, software: false)), job: job, duration: duration)
        } catch let error as CleanError where !error.isCancellation && !error.isFullDisk && Self.usesChip(codec) {
            try await run(arguments(Self.videoArgs(codec, quality: job.quality, tenBit: tenBit, software: true)), job: job, duration: duration)
        }
    }

    private static func usesChip(_ codec: VideoCodec) -> Bool { [.h264, .hevc, .prores].contains(codec) }

    /// The bundled VP9 encoder makes 8-bit video only.
    private static func holdsHDR(_ codec: VideoCodec) -> Bool { [.hevc, .av1, .prores].contains(codec) }

    private static func codecName(_ codec: VideoCodec) -> String { codec == .mpeg2 ? "mpeg2video" : codec.rawValue }

    static func videoArgs(_ codec: VideoCodec, quality: ConvertQuality, tenBit: Bool, software: Bool) -> [String] {
        switch codec {
        case .auto, .h264:
            software ? ["-c:v", "libx264", "-preset", "medium", "-crf", quality.pick("18", "22", "27")]
                : ["-c:v", "h264_videotoolbox", "-profile:v", "high", "-q:v", quality.pick("72", "58", "45")]
        case .hevc:
            (software ? ["-c:v", "libx265", "-preset", "medium", "-crf", quality.pick("19", "24", "29"), "-x265-params", "log-level=error"]
                : ["-c:v", "hevc_videotoolbox", "-q:v", quality.pick("68", "55", "42")] + (tenBit ? ["-profile:v", "main10"] : []))
        case .av1:
            ["-c:v", "libsvtav1", "-preset", "8", "-crf", quality.pick("22", "32", "42")]
        case .vp9:
            ["-c:v", "libvpx-vp9", "-b:v", "0", "-crf", quality.pick("20", "30", "38"), "-row-mt", "1", "-deadline", "good", "-cpu-used", "4"]
        case .prores:
            software ? ["-c:v", "prores_ks", "-profile:v", quality.pick("3", "2", "1"), "-vendor", "apl0"]
                : ["-c:v", "prores_videotoolbox", "-profile:v", quality.pick("hq", "standard", "lt")]
        case .mpeg4: ["-c:v", "mpeg4", "-vtag", "xvid", "-q:v", quality.pick("2", "4", "8")]
        case .mpeg2: ["-c:v", "mpeg2video", "-q:v", quality.pick("2", "4", "8"), "-maxrate", "60M", "-bufsize", "8M"]
        case .wmv2: ["-c:v", "wmv2", "-q:v", quality.pick("2", "4", "8")]
        case .theora: ["-c:v", "libtheora", "-q:v", quality.pick("9", "7", "5")]
        }
    }

    private static func pixelFormat(_ codec: VideoCodec, tenBit: Bool, alpha: Bool = false) -> String {
        switch codec {
        case .prores: "yuv422p10le"
        case .hevc: tenBit ? "p010le" : "yuv420p"
        case .av1: tenBit ? "yuv420p10le" : "yuv420p"
        default: "yuv420p"
        }
    }

    /// Deinterlacing, HDR → ordinary colors, even size, at most `maxSide` on the short side.
    private static func filters(_ video: MediaProbe.Video, tenBit: Bool, toneMap: Bool? = nil, maxSide: Int?, format: String?) -> [String] {
        var filters: [String] = []
        if video.isInterlaced { filters.append("bwdif=mode=send_frame:deint=interlaced") }
        if toneMap ?? video.isHDR {
            filters.append("zscale=tin=\(video.transfer):min=bt2020nc:pin=bt2020:rin=tv:t=linear:npl=100,format=gbrpf32le,zscale=p=bt709,"
                + "tonemap=tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv,format=yuv420p")
        }
        var scale = 1.0
        if let maxSide, min(video.width, video.height) > maxSide { scale = Double(maxSide) / Double(min(video.width, video.height)) }
        if scale < 1 {
            filters.append("scale=\(even(Double(video.width) * scale)):\(even(Double(video.height) * scale)):flags=lanczos")
        } else {
            // Most codecs need an even number of pixels.
            filters.append("scale=trunc(iw/2)*2:trunc(ih/2)*2")
        }
        if let format { filters.append("format=\(format)") }
        return filters
    }

    private static func even(_ value: Double) -> Int { max(2, Int((value / 2).rounded()) * 2) }

    /// MPEG-2 knows only a few frame rates; the other old containers need a steady one.
    private static func frameRate(_ rate: Double, container: Container, codec: VideoCodec) -> String? {
        guard container.fixedFrameRate else { return nil }
        let known: [(Double, String)] = [(23.976, "24000/1001"), (24, "24"), (25, "25"), (29.97, "30000/1001"), (30, "30"), (50, "50"),
                                         (59.94, "60000/1001"), (60, "60")]
        let nearest = known.min { abs($0.0 - rate) < abs($1.0 - rate) }
        if let nearest, codec == .mpeg2 || abs(nearest.0 - rate) < 0.02 { return nearest.1 }
        return rate >= 1 && rate <= 120 ? String(format: "%.3f", rate) : "30"
    }

    private static func subtitleCodec(_ subtitle: MediaProbe.Subtitle, _ mode: Subtitles) -> String? {
        switch mode {
        case .none: nil
        case .quickTime: subtitle.isText ? "mov_text" : nil
        case .webVTT: subtitle.isText ? "webvtt" : nil
        case .matroska:
            subtitle.codec == "mov_text" ? "srt"
                : (subtitle.isText || ["hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle"].contains(subtitle.codec) ? "copy" : nil)
        }
    }

    private static func muxerArgs(_ muxer: String, removeMetadata: Bool) -> [String] {
        var args = removeMetadata
            ? ["-map_metadata", "-1", "-map_chapters", "-1", "-fflags", "+bitexact", "-flags:v", "+bitexact", "-flags:a", "+bitexact"]
            : ["-map_metadata", "0"]
        if ["mp4", "mov", "3gp", "ipod"].contains(muxer) {
            args += ["-movflags", removeMetadata ? "+faststart" : "+faststart+use_metadata_tags", "-strict", "unofficial"]
        }
        // "Too many packets buffered" on files where sound starts much later than the picture.
        return args + ["-max_muxing_queue_size", "4096", "-f", muxer]
    }

    // MARK: - Audio

    private func convertAudio(_ job: Job, probe: MediaProbe, muxer: String, copies: Set<String>) async throws -> Outcome {
        guard let track = probe.audio.first else { throw CleanError(Phrase("convert.error.noaudio")) }
        let copy = (job.quality == .high || job.target.isLossless) && copies.contains(track.codec)
        if job.sameExtension, copy || job.target.isLossless { return .alreadyThere }
        let holdsCover = [.mp3, .m4a, .alac, .flac].contains(job.target) && probe.hasCover && !job.removeMetadata
        var args = ["-i", job.input.path, "-map", "0:a:0"]
        if holdsCover { args += ["-map", "0:v:disp:attached_pic?", "-c:v", "copy", "-disposition:v", "attached_pic"] }
        let encoder = copy ? ["-c:a", "copy"] : Self.audioArgs(job.target, track: track, quality: job.quality, stream: nil)
        var finish = Self.muxerArgs(muxer, removeMetadata: job.removeMetadata)
        if job.target == .mp3 { finish = ["-id3v2_version", job.removeMetadata ? "0" : "3", "-write_id3v1", "0"] + finish }
        try await run(args + encoder + finish, job: job, duration: probe.duration)
        try await verify(job.output, duration: probe.duration, wantsVideo: false, audioCount: 1)
        var notes: [Phrase] = []
        if probe.audio.count > 1 { notes.append(Phrase("convert.note.first.track", probe.audio.count)) }
        if copy { notes.append(Phrase("convert.note.copied")) }
        return .converted(notes: notes)
    }

    /// Encoder settings for one audio track. `stream`: its number inside a video, nil in an audio file.
    static func audioArgs(_ target: ConvertTarget, track: MediaProbe.Audio, quality: ConvertQuality, stream: Int?) -> [String] {
        let s = stream.map { ":a:\($0)" } ?? ":a"
        func rate(_ perChannel: Int, limit: Int) -> [String] { ["-b\(s)", "\(min(limit, perChannel * min(track.channels, 8)))k"] }
        func option(_ name: String, _ value: String) -> [String] { ["\(name)\(s)", value] }
        let deep = track.bits > 16 || track.isFloat
        let stereo = track.channels > 2 ? option("-ac", "2") : []
        let layouts = ["-filter\(s)", "aformat=channel_layouts=7.1|5.1|stereo|mono"]
        // Studio and DSD files above 192 kHz.
        let calm = track.sampleRate > 192_000 ? option("-ar", "96000") : []
        switch target {
        case .mp3: return option("-c", "libmp3lame") + option("-q", quality.pick("0", "2", "5")) + stereo
        case .m4a, .aac: return option("-c", "aac_at") + rate(quality.pick(128, 80, 56), limit: 640) + (track.sampleRate > 48_000 ? option("-ar", "48000") : [])
        case .ogg: return option("-c", "libvorbis") + option("-q", quality.pick("8", "6", "3")) + layouts + calm
        case .opus: return option("-c", "libopus") + rate(quality.pick(96, 64, 48), limit: 510) + layouts
        case .wma: return option("-c", "wmav2") + option("-b", quality.pick("192k", "160k", "96k")) + option("-ar", "44100") + option("-ac", "2")
        case .ac3:
            return option("-c", "ac3") + option("-b", track.channels > 2 ? quality.pick("640k", "448k", "384k") : quality.pick("256k", "192k", "128k"))
        case .mp2: return option("-c", "mp2") + option("-b", quality.pick("320k", "256k", "192k")) + option("-ar", "48000") + option("-ac", "2")
        case .flac: return option("-c", "flac") + (deep ? option("-sample_fmt", "s32") : option("-sample_fmt", "s16")) + calm
        case .alac: return option("-c", "alac") + option("-sample_fmt", deep ? "s32p" : "s16p") + calm
        case .tta: return option("-c", "tta") + option("-sample_fmt", deep ? "s32" : "s16") + calm
        case .aiff: return option("-c", deep ? "pcm_s24be" : "pcm_s16be") + calm
        case .au: return option("-c", deep ? "pcm_s24be" : "pcm_s16be") + calm
        default:
            // WAV, CAF and the sound of MXF.
            let pcm = stream != nil ? "pcm_s16le" : (track.isFloat && track.sampleRate <= 192_000 ? "pcm_f32le" : (deep ? "pcm_s24le" : "pcm_s16le"))
            return option("-c", pcm) + (stream != nil ? option("-ar", "48000") : calm)
        }
    }

    // MARK: - Animations

    private func makeAnimation(_ job: Job, input: [String], filters: [String], width: Int, height: Int, frameRate: Double, duration: Double,
                               hasAlpha: Bool) async throws {
        // Every frame of a GIF is a separate picture: full size and speed would make it enormous.
        let fromVideo = frameRate > 0
        let limit = job.target == .gif && fromVideo ? job.quality.pick(960, 640, 480) : job.quality.pick(1920, 1280, 720)
        let scale = min(1, Double(limit) / Double(max(width, height, 1)))
        var chain = filters
        if fromVideo {
            let fps = min(frameRate, job.target == .gif ? job.quality.pick(20, 15, 10) : job.quality.pick(30, 24, 15))
            chain.append("fps=\(String(format: "%.3f", fps))")
        }
        chain.append("scale=\(max(1, Int((Double(width) * scale).rounded()))):\(max(1, Int((Double(height) * scale).rounded()))):flags=lanczos,setsar=1")
        let base = chain.joined(separator: ",")
        let timing = fromVideo ? [] : ["-fps_mode", "passthrough"]
        let clean = ["-map_metadata", "-1", "-fflags", "+bitexact", "-flags:v", "+bitexact"]
        switch job.target {
        case .gif:
            // Two passes: the best 256 colors first, then the animation. (One pass would keep every frame in memory.)
            let palette = job.work.url("palette.png")
            let alpha = hasAlpha ? "reserve_transparent=1" : "reserve_transparent=0"
            let first = try await tools.ffmpeg(["-v", "error"] + input + ["-vf", "\(base),palettegen=stats_mode=diff:\(alpha)", "-update", "1",
                                                                          "-frames:v", "1", "-y", palette.path], timeout: 3600)
            guard first.succeeded else { throw CleanError(Phrase("convert.error.write"), details: first.stderrString) }
            try await run(input + ["-i", palette.path, "-filter_complex",
                                   "[0:v:0]\(base)[v];[v][1:v]paletteuse=dither=sierra2_4a:diff_mode=rectangle\(hasAlpha ? ":alpha_threshold=128" : "")"]
                + timing + clean + ["-loop", "0", "-f", "gif"], job: job, duration: duration)
        case .webp:
            try await run(input + ["-map", "0:v:0", "-vf", base, "-c:v", "libwebp_anim", "-quality", job.quality.pick("88", "75", "55"),
                                   "-compression_level", "3", "-pix_fmt", hasAlpha ? "yuva420p" : "yuv420p"]
                + timing + clean + ["-loop", "0", "-f", "webp"], job: job, duration: duration)
        default:
            try await run(input + ["-map", "0:v:0", "-vf", "\(base),format=\(hasAlpha ? "rgba" : "rgb24")", "-c:v", "apng"]
                + timing + clean + ["-plays", "0", "-f", "apng"], job: job, duration: duration)
        }
        guard Animation.isAnimated(job.output) || duration < 0.2 || ContentVerifier.imageDecodes(job.output) != nil else {
            throw CleanError(Phrase("clean.error.verify"), details: "the animation does not open")
        }
    }

    // MARK: - Running and checking

    private func run(_ arguments: [String], job: Job, duration: Double) async throws {
        let total = max(duration, 0.001)
        let progress = job.progress
        let result = try await tools.ffmpeg(["-v", "error"] + arguments + ["-progress", "pipe:1", "-nostats", "-y", job.output.path],
                                            timeout: 48 * 3600) { line in
            if line.hasPrefix("out_time_us="), let micros = Double(line.dropFirst("out_time_us=".count)) {
                progress(min(1, max(0, micros / 1_000_000 / total)))
            }
        }
        if result.stderrString.contains("No space left on device") { throw CleanError(Phrase("convert.error.space"), details: result.stderrString) }
        guard result.succeeded, SafeWriter.fileSize(job.output) > 0 else {
            throw CleanError(Phrase("convert.error.write"), details: result.stderrString)
        }
        if job.removeMetadata, ["webm", "ogv", "ogg", "opus"].contains(job.output.pathExtension) { try await removeEncoderNames(job) }
    }

    /// These containers get the name of the encoder ("Lavc libopus") for every track. Repacking without
    /// encoding is the only way to leave it out.
    private func removeEncoderNames(_ job: Job) async throws {
        let count = try await FFmpegCleaner.probeStreams(job.output, tools: tools).count
        let plain = job.work.url("plain.\(job.output.pathExtension)")
        var args = ["-v", "error", "-i", job.output.path, "-map", "0", "-c", "copy", "-fflags", "+bitexact"]
        for index in 0..<count { args += ["-metadata:s:\(index)", "encoder="] }
        let muxer = job.output.pathExtension == "ogv" ? "ogg" : job.output.pathExtension
        let result = try await tools.ffmpeg(args + ["-f", muxer, "-y", plain.path])
        guard result.succeeded, SafeWriter.fileSize(plain) > 0 else { return }
        try FileManager.default.removeItem(at: job.output)
        try FileManager.default.moveItem(at: plain, to: job.output)
    }

    /// The new file must open, have the same length and the same tracks, and play at the start and at the end.
    private func verify(_ url: URL, duration: Double, wantsVideo: Bool, audioCount: Int) async throws {
        let probe = try await MediaProbe.read(url, tools: tools)
        guard !wantsVideo || probe.video != nil, probe.audio.count == audioCount else {
            throw CleanError(Phrase("clean.error.verify"), details: "tracks are missing (audio \(probe.audio.count) of \(audioCount))")
        }
        // The length of a raw stream (AAC, H.264) is only an estimate.
        if duration > 0.5, probe.duration > 0, !["aac", "ac3", "mp2"].contains(url.pathExtension) {
            guard abs(probe.duration - duration) <= max(1.5, duration * 0.02) else {
                throw CleanError(Phrase("clean.error.verify"), details: String(format: "length %.1f s → %.1f s", duration, probe.duration))
            }
        }
        let maps = ["-map", "0:V:0?", "-map", "0:a:0?"]
        let start = try await tools.ffmpeg(["-v", "error", "-i", url.path] + maps + ["-t", "2", "-f", "null", "-"], timeout: 600)
        guard start.succeeded else { throw CleanError(Phrase("clean.error.verify"), details: start.stderrString) }
        if probe.duration > 6 {
            let seek = String(format: "%.1f", probe.duration - 3)
            let end = try await tools.ffmpeg(["-v", "error", "-ss", seek, "-i", url.path] + maps + ["-f", "null", "-"], timeout: 600)
            guard end.succeeded else { throw CleanError(Phrase("clean.error.verify"), details: end.stderrString) }
        }
    }
}
