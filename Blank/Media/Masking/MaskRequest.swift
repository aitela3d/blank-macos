import Foundation

/// Masking settings for one run.
struct MaskRequest: Sendable {
    var level: MaskLevel
    var includeVideo: Bool
}

/// Builds the masking step for the safe pipeline (photo or video).
enum MaskTransform {
    static func make(params: MaskParams, tools: Tools, onProgress: @escaping @Sendable (Double) -> Void) -> MediaCleaner.Transform {
        { file, format, work in
            if format.kind == .video {
                try await VideoMasker.apply(params, file: file, format: format, tools: tools, work: work, progress: onProgress)
                try await VideoMasker.verifyDecodes(file, tools: tools)
                return MediaCleaner.TransformResult(contentChanged: true, notes: [Phrase("mask.note.video")])
            }
            _ = try await ImageMasker.apply(params, file: file, format: format, tools: tools, work: work)
            var notes = [Phrase("mask.note.done", Phrase(params.level.titleKey))]
            if format == .webp { notes.append(Phrase("mask.note.webp")) }
            return MediaCleaner.TransformResult(contentChanged: true, notes: notes)
        }
    }
}
