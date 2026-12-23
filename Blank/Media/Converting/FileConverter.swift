import Foundation

/// Makes a converted copy of one file: convert in a temporary folder → check the result → save it under
/// a free name. The original is only read, never changed, moved or deleted.
struct FileConverter: Sendable {
    let tools: Tools

    func convert(_ url: URL, format: MediaFormat, request: ConvertRequest, stage: @escaping @Sendable (MediaCleaner.Stage) -> Void = { _ in },
                 progress: @escaping @Sendable (Double) -> Void = { _ in }) async -> FileJobResult {
        guard let target = request.target(for: format.kind) else { return .skipped(Phrase("convert.skip.document")) }
        let folder = request.folder ?? url.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: folder.path) else {
            return .failed(CleanError(Phrase("convert.error.folder"), details: folder.path))
        }
        let work: WorkArea
        do {
            work = try WorkArea(savingIn: folder)
        } catch {
            return .failed(CleanError.from(error))
        }
        defer { work.cleanup() }

        do {
            stage(.processing)
            let output = work.url("result.\(target.fileExtension)")
            let sameExtension = target.sameFormatExtensions.contains(url.pathExtension.lowercased())
            var notes: [Phrase]
            if format.kind == .photo || format.kind == .raw {
                let result = try await convertPicture(url, format: format, target: target, request: request, sameExtension: sameExtension,
                                                      output: output, work: work, progress: progress)
                guard let result else { return .skipped(Phrase("convert.skip.same")) }
                notes = result
            } else {
                let job = VideoConverter.Job(input: url, output: output, target: target, quality: request.quality, codec: request.codec,
                                             removeMetadata: request.removeMetadata, sameExtension: sameExtension, work: work, progress: progress)
                guard case let .converted(result) = try await VideoConverter(tools: tools).convert(job) else {
                    return .skipped(Phrase("convert.skip.same"))
                }
                notes = result
            }
            try Task.checkCancellation()
            // Recompressing an already small file would only make it larger and worse.
            if sameExtension, request.quality != .high, !target.isLossless, request.codec == .auto || format.kind != .video,
               SafeWriter.fileSize(output) >= SafeWriter.fileSize(url) {
                return .skipped(Phrase("convert.skip.small"))
            }

            stage(.saving)
            _ = XAttr.removeAll(from: output)
            if !request.removeMetadata { copyDates(from: url, to: output) }
            let name = url.deletingPathExtension().lastPathComponent
            let saved = try SafeWriter.place(output, in: folder, name: name, extension: target.fileExtension)
            return .converted(to: saved, notes: notes)
        } catch {
            return .failed(CleanError.from(error))
        }
    }

    /// Nil when the file already is what was asked for.
    private func convertPicture(_ url: URL, format: MediaFormat, target: ConvertTarget, request: ConvertRequest, sameExtension: Bool,
                                output: URL, work: WorkArea, progress: @escaping @Sendable (Double) -> Void) async throws -> [Phrase]? {
        let toVideo = ConvertTarget.video.contains(target)
        let animated = toVideo || ConvertTarget.animations.contains(target) ? Animation.isAnimated(url) : false
        if toVideo, !animated { throw CleanError(Phrase("convert.error.still")) }
        if sameExtension, request.quality == .high || target.isLossless, target != .apng || animated { return nil }
        if animated {
            let job = VideoConverter.Job(input: url, output: output, target: target, quality: request.quality, codec: request.codec,
                                         removeMetadata: request.removeMetadata, sameExtension: sameExtension, work: work, progress: progress)
            guard case let .converted(notes) = try await VideoConverter(tools: tools).convertAnimation(job) else { return nil }
            return notes
        }
        var notes = try await ImageConverter.convert(url, format: format, to: target, quality: request.quality, output: output,
                                                     tools: tools, work: work)
        if target == .pdf, request.removeMetadata {
            // The system PDF writer adds its name and the date.
            _ = try PDFCleaner.clean(output, keepCreationDate: false)
        } else if request.removeMetadata, let written = Self.cleanable[target] {
            await MediaCleaner(tools: tools).removeSystemFields(output, format: written, work: work)
        }
        if !request.removeMetadata, format != .svg, try await !copyMetadata(from: url, to: output, target: target) {
            notes.append(Phrase("convert.note.metadata"))
        }
        return notes
    }

    private static let cleanable: [ConvertTarget: MediaFormat] = [.jpeg: .jpeg, .png: .png, .heic: .heic, .avif: .avif, .webp: .webp, .tiff: .tiff]

    /// Formats that can hold EXIF or XMP.
    private static let holdsMetadata: Set<ConvertTarget> = [.jpeg, .png, .heic, .webp, .avif, .tiff, .gif, .psd, .jp2, .pdf]

    /// Copies EXIF, XMP and IPTC. The picture is already upright, so the old rotation mark must not come along.
    private func copyMetadata(from url: URL, to output: URL, target: ConvertTarget) async throws -> Bool {
        guard Self.holdsMetadata.contains(target) else { return false }
        let before = ContentVerifier.imageDecodes(output)
        let safe = output.appendingPathExtension("before")
        try FileManager.default.copyItem(at: output, to: safe)
        let result = try await tools.exiftool(["-q", "-q", "-m", "-overwrite_original", "-tagsfromfile", url.path, "-EXIF:all", "-GPS:all",
                                               "-XMP:all", "-IPTC:all", "--Orientation", "--ThumbnailImage", "--PreviewImage", "--IFD1:all",
                                               "--ColorSpace", "--ExifImageWidth", "--ExifImageHeight", "--XMP-hdrgm:all",
                                               "--XMP-GContainer:all", output.path])
        let after = ContentVerifier.imageDecodes(output)
        if result.succeeded, target == .pdf || (before?.width == after?.width && before?.height == after?.height && after != nil) { return true }
        try? FileManager.default.removeItem(at: output)
        try FileManager.default.moveItem(at: safe, to: output)
        return false
    }

    private func copyDates(from url: URL, to output: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return }
        var dates: [FileAttributeKey: Any] = [:]
        dates[.creationDate] = attributes[.creationDate]
        dates[.modificationDate] = attributes[.modificationDate]
        try? FileManager.default.setAttributes(dates, ofItemAtPath: output.path)
    }
}
