import Foundation

/// Container-level cleaning with ffmpeg stream copy (`-c copy`, never re-encodes).
enum FFmpegCleaner {
    /// ffmpeg muxer name for each format.
    static func muxer(for format: MediaFormat) -> String? {
        switch format {
        case .mp4, .m4v: "mp4"
        case .m4a: "ipod"
        case .mov: "mov"
        case .mkv: "matroska"
        case .webm: "webm"
        case .avi: "avi"
        case .mpeg: "vob"
        case .threeGP: "3gp"
        case .mp3: "mp3"
        case .wav: "wav"
        case .flac: "flac"
        case .ogg: "ogg"
        case .opus: "opus"
        case .aiff: "aiff"
        default: nil
        }
    }

    /// Streams kept when cleaning: real video (no cover pictures), audio, subtitles.
    /// Data streams (timed GPS/gyro metadata), attachments and cover art are dropped.
    static func streamMaps(for format: MediaFormat) -> [String] {
        switch format.kind {
        case .audio: ["-map", "0:a"]
        default: format == .avi || format == .mpeg ? ["-map", "0:V?", "-map", "0:a?"] : ["-map", "0:V?", "-map", "0:a?", "-map", "0:s?"]
        }
    }

    struct StreamInfo: Sendable {
        let index: Int
        let type: String
        let isAttachedPicture: Bool
        let language: String?
    }

    static func probeStreams(_ url: URL, tools: Tools) async throws -> [StreamInfo] {
        let result = try await tools.ffprobe(["-v", "error", "-print_format", "json", "-show_streams", url.path])
        guard result.succeeded,
              let root = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any],
              let streams = root["streams"] as? [[String: Any]] else {
            throw CleanError(Phrase("clean.error.media.open"), details: result.stderrString)
        }
        return streams.map { stream in
            let disposition = stream["disposition"] as? [String: Any]
            let tags = stream["tags"] as? [String: Any]
            return StreamInfo(
                index: (stream["index"] as? NSNumber)?.intValue ?? 0,
                type: stream["codec_type"] as? String ?? "",
                isAttachedPicture: (disposition?["attached_pic"] as? NSNumber)?.intValue == 1,
                language: (tags?["language"] as? String).flatMap { $0 == "und" ? nil : $0 }
            )
        }
    }

    /// Order in which ffmpeg will output the kept streams (same as the -map order).
    static func keptStreams(_ streams: [StreamInfo], format: MediaFormat) -> [StreamInfo] {
        let video = streams.filter { $0.type == "video" && !$0.isAttachedPicture }
        let audio = streams.filter { $0.type == "audio" }
        let subtitles = streams.filter { $0.type == "subtitle" }
        if format.kind == .audio { return audio }
        if format == .avi || format == .mpeg { return video + audio }
        return video + audio + subtitles
    }

    /// Remux removing all metadata. `extraMetadata` re-adds specific global tags (keep-essentials).
    static func stripAll(input: URL, output: URL, format: MediaFormat, tools: Tools,
                         extraMetadata: [String: String] = [:]) async throws {
        guard let muxer = muxer(for: format) else { throw CleanError(Phrase("clean.error.unsupported")) }
        let streams = try await probeStreams(input, tools: tools)
        let kept = keptStreams(streams, format: format)
        guard !kept.isEmpty else { throw CleanError(Phrase("clean.error.media.nostreams")) }

        var args = ["-v", "error", "-i", input.path]
        args += streamMaps(for: format)
        args += ["-c", "copy", "-map_metadata", "-1", "-map_chapters", "-1",
                 "-fflags", "+bitexact", "-flags:v", "+bitexact", "-flags:a", "+bitexact"]
        for (outIndex, stream) in kept.enumerated() {
            args += ["-map_metadata:s:\(outIndex)", "-1"]
            if let language = stream.language {
                args += ["-metadata:s:\(outIndex)", "language=\(language)"]
            }
        }
        for (key, value) in extraMetadata.sorted(by: { $0.key < $1.key }) {
            args += ["-metadata", "\(key)=\(value)"]
        }
        switch format {
        case .mp3:
            args += extraMetadata.isEmpty ? ["-id3v2_version", "0", "-write_id3v1", "0"] : ["-id3v2_version", "4", "-write_id3v1", "0"]
        case .mp4, .m4v, .mov, .m4a, .threeGP:
            args += ["-strict", "unofficial"]
        case .aiff:
            args += ["-write_id3v2", "0"]
        default:
            break
        }
        args += ["-f", muxer, "-y", output.path]
        let result = try await tools.ffmpeg(args)
        guard result.succeeded, SafeWriter.fileSize(output) > 0 else {
            throw CleanError(Phrase("clean.error.media.remux"), details: result.stderrString)
        }
    }

    /// ffmpeg arguments that set (or, with an empty value, delete) one tag. OGG and Opus have no tags of
    /// their own: what looks like file tags belongs to the first audio stream.
    static func tagArguments(key: String, value: String, stream: Int?, format: MediaFormat) -> [String] {
        let target = stream ?? (format == .ogg || format == .opus ? 0 : nil)
        return [target.map { "-metadata:s:\($0)" } ?? "-metadata", "\(key)=\(value)"]
    }

    /// Remux keeping metadata but deleting given tags (GPS-only for MKV/WebM/AVI/MP3) and dropping
    /// data streams when `dropData` is set.
    static func removeTags(input: URL, output: URL, format: MediaFormat, tools: Tools,
                           globalKeys: [String], streamKeys: [(stream: Int, key: String)], dropData: Bool) async throws {
        guard let muxer = muxer(for: format) else { throw CleanError(Phrase("clean.error.unsupported")) }
        var args = ["-v", "error", "-i", input.path]
        args += dropData ? streamMaps(for: format) : ["-map", "0"]
        args += ["-c", "copy", "-map_metadata", "0", "-map_chapters", "0"]
        if format.isQuickTimeFamily { args += ["-movflags", "+use_metadata_tags", "-strict", "unofficial"] }
        for key in globalKeys { args += tagArguments(key: key, value: "", stream: nil, format: format) }
        for item in streamKeys { args += ["-metadata:s:\(item.stream)", "\(item.key)="] }
        args += ["-f", muxer, "-y", output.path]
        let result = try await tools.ffmpeg(args)
        guard result.succeeded, SafeWriter.fileSize(output) > 0 else {
            throw CleanError(Phrase("clean.error.media.remux"), details: result.stderrString)
        }
    }

    /// Per-stream SHA-256 of packet data (no decoding). Equal hashes = no re-encoding happened.
    static func streamHashes(_ url: URL, format: MediaFormat, tools: Tools) async throws -> [String] {
        var args = ["-v", "error", "-i", url.path]
        args += streamMaps(for: format)
        args += ["-c", "copy", "-f", "streamhash", "-hash", "sha256", "-"]
        let result = try await tools.ffmpeg(args)
        guard result.succeeded else {
            throw CleanError(Phrase("clean.error.media.verify"), details: result.stderrString)
        }
        // "0,v,SHA256=…" → keep type + hash (indices are compared by order).
        return result.stdoutString.split(separator: "\n").map { line in
            let parts = line.split(separator: ",")
            return parts.dropFirst().joined(separator: ",")
        }.filter { !$0.isEmpty }
    }
}
