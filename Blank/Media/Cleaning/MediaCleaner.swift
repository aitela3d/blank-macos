import Foundation

/// The safe per-file pipeline used by Boom, presets, editing and masking:
/// copy to a temp folder → process the copy → verify content and metadata → atomic replace →
/// original to Trash (or deleted) → remove xattrs, reset dates, optional random name → re-read.
/// Any error leaves the original untouched.
struct MediaCleaner: Sendable {
    enum Stage: Sendable {
        case preparing, processing, verifying, saving
    }

    let tools: Tools

    var reader: MetadataReader { MetadataReader(tools: tools) }

    /// A content transformation that runs before metadata cleaning (masking, editing).
    typealias Transform = @Sendable (_ workFile: URL, _ format: MediaFormat, _ workArea: WorkArea) async throws -> TransformResult

    struct TransformResult: Sendable {
        /// Pixels/streams changed on purpose: skip byte-identical content verification.
        var contentChanged: Bool
        var notes: [Phrase] = []
    }

    func process(
        url: URL,
        format: MediaFormat,
        options: CleanOptions,
        before: FileMetadata?,
        transform: Transform? = nil,
        cleanMetadata: Bool = true,
        stage: @escaping @Sendable (Stage) -> Void = { _ in }
    ) async -> FileJobResult {
        if format.isConvertOnly { return .skipped(Phrase("convert.only")) }
        let work: WorkArea
        do {
            work = try WorkArea(for: url)
        } catch {
            return .failed(CleanError.from(error))
        }
        defer { work.cleanup() }

        var reservedName: String?
        defer {
            if let reservedName { RandomName.release(reservedName, in: url.deletingLastPathComponent()) }
        }

        do {
            stage(.preparing)
            let metadata: FileMetadata
            if let before {
                metadata = before
            } else {
                metadata = try await reader.read(url)
            }
            let ext = url.pathExtension.lowercased()
            let reference = try work.copyOriginal(url, as: "reference.\(ext)")
            let result = try work.copyOriginal(url, as: "result.\(ext)")
            let fingerprint = try await contentFingerprint(reference, format: format)
            let isHDR = format.kind == .photo && format != .svg && GainMap.exists(reference)
            try Task.checkCancellation()

            stage(.processing)
            var notes: [Phrase] = []
            var contentChanged = false
            if let transform {
                let transformed = try await transform(result, format, work)
                contentChanged = transformed.contentChanged
                notes += transformed.notes
            }
            if cleanMetadata {
                let outcome = try await clean(result: result, reference: reference, format: format,
                                              preset: options.preset, metadata: metadata, work: work)
                switch outcome {
                case let .skipped(reason):
                    return .skipped(reason)
                case let .cleaned(cleanNotes):
                    notes += cleanNotes
                }
            }
            try Task.checkCancellation()

            stage(.verifying)
            if contentChanged {
                try verifyDecodes(result, format: format)
                if format.kind == .video || format.kind == .audio {
                    try await VideoMasker.verifyDecodes(result, tools: tools)
                }
            } else {
                try await verifySameContent(result, format: format, fingerprint: fingerprint)
                if isHDR, abs(GainMap.headroom(result) - GainMap.headroom(reference)) > 0.05 {
                    notes.append(Phrase("clean.note.hdr.lost"))
                }
            }
            if cleanMetadata { _ = XAttr.removeAll(from: result) }
            try Task.checkCancellation()

            stage(.saving)
            var newName: String?
            if options.rename {
                let name = RandomName.reserve(in: url.deletingLastPathComponent(), extension: ext)
                reservedName = name
                newName = name
            }
            let commit = try SafeWriter.commit(original: url, processed: result, handling: options.handling, newName: newName)
            let final = commit.finalURL
            if cleanMetadata {
                _ = XAttr.removeAll(from: final)
                try? SafeWriter.resetDates(final)
            }
            notes += commit.warnings
            let remaining = try? await reader.read(final)
            return FileJobResult(status: .done, finalURL: final, phrase: nil, details: nil, notes: notes,
                                 remaining: remaining, trashedOriginal: commit.trashedOriginal)
        } catch {
            return .failed(CleanError.from(error))
        }
    }

    // MARK: - Cleaning by format

    enum CleanOutcome {
        case cleaned([Phrase])
        case skipped(Phrase)
    }

    private func clean(result: URL, reference: URL, format: MediaFormat, preset: CleanPreset,
                       metadata: FileMetadata, work: WorkArea) async throws -> CleanOutcome {
        switch format.kind {
        case .photo:
            return try await cleanPhoto(result, format: format, preset: preset, metadata: metadata, work: work)
        case .raw:
            try await exiftool(ExifToolArgs.raw(preset: preset, metadata: metadata), file: result)
            try await sweepKeepingPixels(result, preset: preset, work: work)
            return .cleaned([])
        case .video, .audio:
            if format.hasNoEmbeddedMetadata { return .cleaned([Phrase("clean.note.mpeg")]) }
            return try await cleanMedia(result: result, reference: reference, format: format, preset: preset,
                                        metadata: metadata, work: work)
        case .document:
            if format == .pdf {
                if preset == .gpsOnly {
                    return .cleaned([Phrase(try PDFCleaner.removePhotoLocations(result) ? "clean.note.pdf.photos" : "clean.note.nogps")])
                }
                switch try PDFCleaner.clean(result, keepCreationDate: preset == .keepEssentials) {
                case let .cleaned(notes): return .cleaned(notes)
                case let .skipped(reason): return .skipped(reason)
                }
            }
            return try await cleanOffice(result, preset: preset, work: work)
        }
    }

    private func cleanPhoto(_ file: URL, format: MediaFormat, preset: CleanPreset, metadata: FileMetadata, work: WorkArea) async throws -> CleanOutcome {
        if format == .bmp {
            return .cleaned([Phrase("clean.note.bmp")])
        }
        if format == .svg {
            // The drawing itself has no location data, but photos placed on it may.
            let original = try Data(contentsOf: file)
            if preset == .gpsOnly, !metadata.fields.contains(where: FieldClassifier.isLocation) {
                return .cleaned([Phrase("clean.note.nogps")])
            }
            var cleaned = preset == .gpsOnly ? original : try SVGCleaner.clean(original)
            let pictures = DataURIImages.find(in: cleaned)
            if !pictures.isEmpty {
                let replacements = await cleanPictures(pictures.map { ($0.data, $0.fileExtension) }, preset: preset, work: work)
                cleaned = DataURIImages.replace(pictures, with: replacements, in: cleaned)
            }
            guard ContentVerifier.isWellFormedXML(cleaned) else {
                throw CleanError(Phrase("clean.error.verify"), details: "cleaned SVG is not well-formed XML")
            }
            try cleaned.write(to: file, options: .atomic)
            return .cleaned([])
        }
        let keep = ExifToolArgs.keepFlags(metadata)
        switch preset {
        case .gpsOnly:
            let args = ExifToolArgs.gpsOnly(metadata: metadata)
            try await exiftool(args, file: file)
        case .boom, .keepEssentials:
            var args = ExifToolArgs.image(preset: preset, keepOrientation: keep.orientation, keepICC: keep.icc)
            // Android writes its own description of the gain map, which macOS does not always recognise.
            let isHDR = GainMap.exists(file) || (format == .jpeg && metadata.fields.contains { $0.group == "XMP-hdrgm" })
            if isHDR { args = try hdrArguments(args, format: format, metadata: metadata, work: work) }
            try await exiftool(args, file: file)
            if isHDR, format == .jpeg {
                try JPEGMetadata.cleanTrailer(try Data(contentsOf: file)).write(to: file, options: .atomic)
            }
            if format == .png {
                try PNGChunkFilter.filterFile(file, keepICC: keep.icc, keepExifAndXMP: preset == .keepEssentials)
            }
        }
        try await sweep(file, preset: preset)
        return .cleaned([])
    }

    private func cleanMedia(result: URL, reference: URL, format: MediaFormat, preset: CleanPreset,
                            metadata: FileMetadata, work: WorkArea) async throws -> CleanOutcome {
        let ext = result.pathExtension
        let remuxed = work.url("remuxed.\(ext)")
        switch preset {
        case .boom, .keepEssentials:
            var extra: [String: String] = [:]
            if preset == .keepEssentials, !format.isQuickTimeFamily {
                for field in metadata.fields where field.source == .ffprobe && field.group == "Container" {
                    if ["creation_time", "date"].contains(field.name.lowercased()) { extra[field.name.lowercased()] = field.value }
                }
            }
            try await FFmpegCleaner.stripAll(input: result, output: remuxed, format: format, tools: tools, extraMetadata: extra)
            try replace(result, with: remuxed)
            if format.isQuickTimeFamily {
                if preset == .keepEssentials {
                    try await exiftool(["-all="] + ExifToolArgs.quickTimeEssentials(from: reference), file: result)
                } else {
                    let after = try await reader.read(result)
                    if after.informativeCount > 0 { try await exiftool(["-all="], file: result) }
                }
            }
        case .gpsOnly:
            let location = metadata.fields.filter(FieldClassifier.isLocation)
            if location.isEmpty { return .cleaned([Phrase("clean.note.nogps")]) }
            if format.isQuickTimeFamily {
                try await exiftool(ExifToolArgs.gpsOnly(metadata: metadata), file: result)
                let after = try await reader.read(result)
                let leftover = after.fields.filter(FieldClassifier.isLocation)
                if !leftover.isEmpty {
                    // Tags exiftool cannot delete (ffmpeg "location" keys, 3GPP loci) or timed-metadata
                    // tracks: remux keeping other tags, without location keys and data streams.
                    var keys = ["location", "location-eng", "com.apple.quicktime.location.ISO6709"]
                    keys += leftover.map { $0.name.lowercased() }
                    try await FFmpegCleaner.removeTags(input: result, output: remuxed, format: format, tools: tools,
                                                       globalKeys: Array(Set(keys)).sorted(), streamKeys: [], dropData: true)
                    try replace(result, with: remuxed)
                    let again = try await reader.read(result)
                    if again.fields.contains(where: FieldClassifier.isLocation) {
                        try? await exiftool(ExifToolArgs.gpsOnly(metadata: again), file: result)
                    }
                }
            } else {
                var global: [String] = []
                var perStream: [(stream: Int, key: String)] = []
                for field in location {
                    guard let target = FieldEditor.ffmpegKey(for: field) else { continue }
                    if let stream = target.stream {
                        perStream.append((stream, target.key))
                    } else {
                        global.append(target.key)
                    }
                }
                try await FFmpegCleaner.removeTags(input: result, output: remuxed, format: format, tools: tools,
                                                   globalKeys: global, streamKeys: perStream, dropData: false)
                try replace(result, with: remuxed)
            }
        }
        return .cleaned([])
    }

    private func cleanOffice(_ file: URL, preset: CleanPreset, work: WorkArea) async throws -> CleanOutcome {
        let items: [ZipItem]
        do {
            items = try ZipPackage.read(file)
        } catch {
            throw CleanError(Phrase("clean.error.docx.open"), details: error.localizedDescription)
        }
        let cleaned = await cleanPackage(items, preset: preset, work: work, depth: 0)
        do {
            try ZipPackage.write(cleaned, to: file)
        } catch {
            throw CleanError(Phrase("clean.error.docx.write"), details: error.localizedDescription)
        }
        let hasLinks = preset != .gpsOnly && OfficeRules.fields(items).contains { $0.name == "LinkedFiles" }
        return .cleaned(hasLinks ? [Phrase("clean.note.links")] : [])
    }

    /// Cleans the parts of an Office package: document properties, pictures, videos and inserted Office files.
    private func cleanPackage(_ items: [ZipItem], preset: CleanPreset, work: WorkArea, depth: Int) async -> [ZipItem] {
        var output = preset == .gpsOnly
            ? OfficeCleaner.Output(items: items, mediaPaths: OfficeCleaner.picturePaths(items))
            : OfficeCleaner.clean(items, keepCreated: preset == .keepEssentials)
        let pictures = output.mediaPaths.compactMap { path in output.items.firstIndex { $0.path == path } }
        let replacements = await cleanPictures(pictures.map { (output.items[$0].data, (output.items[$0].path as NSString).pathExtension) },
                                               preset: preset, work: work)
        for (position, data) in replacements { output.items[pictures[position]].data = data }
        for path in OfficeCleaner.recordingPaths(output.items) {
            guard let index = output.items.firstIndex(where: { $0.path == path }),
                  let data = try? await cleanRecording(output.items[index].data, name: (path as NSString).lastPathComponent, preset: preset, work: work) else { continue }
            output.items[index].data = data
        }
        guard depth < 2 else { return output.items }
        for path in OfficeCleaner.embeddedPackagePaths(output.items) {
            guard let index = output.items.firstIndex(where: { $0.path == path }) else { continue }
            let temp = work.url("package-\(UUID().uuidString).zip")
            defer { try? FileManager.default.removeItem(at: temp) }
            // Best effort: an object that is not a readable package stays as it is.
            guard (try? output.items[index].data.write(to: temp)) != nil, let inner = try? ZipPackage.read(temp) else { continue }
            let cleanedInner = await cleanPackage(inner, preset: preset, work: work, depth: depth + 1)
            guard (try? ZipPackage.write(cleanedInner, to: temp)) != nil, let data = try? Data(contentsOf: temp), !data.isEmpty else { continue }
            output.items[index].data = data
        }
        return output.items
    }

    /// A video or sound inserted into a document. nil = nothing to remove; an error means that it stays as it is.
    private func cleanRecording(_ data: Data, name: String, preset: CleanPreset, work: WorkArea) async throws -> Data? {
        let original = work.url("original-\(UUID().uuidString)-\(name)")
        let copy = work.url("copy-\(UUID().uuidString)-\(name)")
        defer { for file in [original, copy] { try? FileManager.default.removeItem(at: file) } }
        try data.write(to: original)
        try data.write(to: copy)
        guard let format = MediaFormat(url: original) else { return nil }
        let metadata = try await reader.read(original)
        guard metadata.informativeCount > 0 else { return nil }
        let fingerprint = try await contentFingerprint(original, format: format)
        guard case .cleaned = try await cleanMedia(result: copy, reference: original, format: format, preset: preset,
                                                   metadata: metadata, work: work) else { return nil }
        try await verifySameContent(copy, format: format, fingerprint: fingerprint)
        return try Data(contentsOf: copy)
    }

    /// Cleans pictures stored inside a document, all in one exiftool run. Returns the new data by
    /// position; a picture that could not be cleaned without changing its pixels is left out.
    private func cleanPictures(_ pictures: [(data: Data, ext: String)], preset: CleanPreset, work: WorkArea) async -> [Int: Data] {
        guard !pictures.isEmpty else { return [:] }
        var files: [(position: Int, url: URL, ext: String)] = []
        defer { for file in files { try? FileManager.default.removeItem(at: file.url) } }
        for (position, picture) in pictures.enumerated() {
            let ext = picture.ext.lowercased()
            let url = work.url("picture-\(UUID().uuidString).\(ext)")
            if (try? picture.data.write(to: url)) != nil { files.append((position, url, ext)) }
        }
        let args = preset == .gpsOnly
            ? ["-GPS:all=", "-XMP:GPS*="]
            : ExifToolArgs.image(preset: .boom, keepOrientation: true, keepICC: true)
        for start in stride(from: 0, to: files.count, by: 50) {
            let batch = files[start..<min(start + 50, files.count)].map(\.url.path)
            // One unreadable picture gives a non-zero exit code, the others are still cleaned.
            _ = try? await tools.exiftool(["-overwrite_original", "-m"] + args + batch)
        }
        var out: [Int: Data] = [:]
        for file in files {
            if file.ext == "png", preset != .gpsOnly { try? PNGChunkFilter.filterFile(file.url, keepICC: true, keepExifAndXMP: false) }
            if file.ext.hasPrefix("tif") { try? await sweep(file.url, preset: preset) }
            guard let cleaned = try? Data(contentsOf: file.url), !cleaned.isEmpty, cleaned != pictures[file.position].data else { continue }
            let reference = work.url("reference-\(UUID().uuidString).\(file.ext)")
            defer { try? FileManager.default.removeItem(at: reference) }
            guard (try? pictures[file.position].data.write(to: reference)) != nil,
                  let before = ContentVerifier.imageFingerprint(reference), ContentVerifier.imageFingerprint(file.url) == before else { continue }
            out[file.position] = cleaned
        }
        return out
    }

    /// For a picture that the converter has just written: macOS adds a thumbnail and a few fields of its own.
    /// Nothing personal is among them, so a picture that cannot be cleaned without changes stays as it is.
    func removeSystemFields(_ file: URL, format: MediaFormat, work: WorkArea) async {
        guard let metadata = try? await reader.read(file), metadata.informativeCount > 0,
              let before = ContentVerifier.imageFingerprint(file) else { return }
        let trial = work.url("plain.\(file.pathExtension)")
        do {
            try FileManager.default.copyItem(at: file, to: trial)
            _ = try await cleanPhoto(trial, format: format, preset: .boom, metadata: metadata, work: work)
            guard ContentVerifier.imageFingerprint(trial) == before,
                  abs(GainMap.headroom(trial) - GainMap.headroom(file)) <= 0.05 else { return }
            try replace(file, with: trial)
        } catch {}
    }

    /// exiftool arguments that also keep what links the HDR gain map to the photo.
    private func hdrArguments(_ base: [String], format: MediaFormat, metadata: FileMetadata, work: WorkArea) throws -> [String] {
        var args = base
        if format == .jpeg {
            // The gain map is a second JPEG after the photo; its own metadata is removed afterwards.
            args.insert(contentsOf: ["--MPF:all", "--Trailer:all"], at: 1)
            args += ["-tagsfromfile", "@", "-XMP-hdrgm:all", "-XMP-GContainer:all"]
        }
        func number(_ name: String) -> Double? {
            metadata.fields.first { $0.group == "Apple" && $0.name == name }.flatMap { Double($0.value) }
        }
        if let headroom = number("HDRHeadroom"), let gain = number("HDRGain"),
           let donor = GainMap.appleNoteDonor(headroom: headroom, gain: gain) {
            let url = work.url("hdr-note.jpg")
            try donor.write(to: url)
            args += ["-tagsfromfile", url.path, "-MakerNotes"]
        }
        return args
    }

    // MARK: - Helpers

    /// Second pass: delete, field by field, whatever informative exiftool data survived the group-level
    /// deletion (e.g. TIFF IFD0 tags, IFD1 dates, maker notes). Maker-note serials cannot be deleted and
    /// are set to 0. Fields that still cannot be removed are reported by the post-check.
    /// RAW: the sweep may touch maker notes; keep it only if the developed picture is unchanged.
    private func sweepKeepingPixels(_ file: URL, preset: CleanPreset, work: WorkArea) async throws {
        guard let before = ContentVerifier.imageFingerprint(file) else { return }
        let trial = work.url("sweep-\(UUID().uuidString).\(file.pathExtension)")
        try FileManager.default.copyItem(at: file, to: trial)
        defer { try? FileManager.default.removeItem(at: trial) }
        try await sweep(trial, preset: preset)
        if ContentVerifier.imageFingerprint(trial) == before {
            try replace(file, with: trial)
        }
    }

    private func sweep(_ file: URL, preset: CleanPreset) async throws {
        let after = try await reader.read(file)
        let kept: Set<String> = preset == .keepEssentials
            ? ["datetimeoriginal", "createdate", "offsettimeoriginal", "make", "model", "lensmake", "lensmodel"]
            : []
        let targets = after.fields.filter { field in
            field.source == .exiftool && field.isInformative
                && (preset != .gpsOnly || FieldClassifier.isLocation(field))
                && !kept.contains(field.name.lowercased())
        }
        guard !targets.isEmpty else { return }
        var args: [String] = []
        var seen = Set<String>()
        for field in targets {
            let lname = field.name.lowercased()
            // Maker notes have fixed structures: neutral values instead of deletion.
            let value: String = switch lname {
            case _ where lname.contains("serial"): "0"
            case "imageuniqueid": String(repeating: "0", count: 32)
            case "timezone": "+00:00"
            case "timezonecity": "n/a"
            default: ""
            }
            let arg = "-\(field.group):\(field.name)=\(value)"
            if seen.insert(arg).inserted { args.append(arg) }
        }
        // Best effort: some fields are read-only; the result is still verified and the rest reported.
        try? await exiftool(args, file: file)

        // Maker-note dates (Olympus, Panasonic…) have fixed slots and cannot be deleted: write a
        // zero date in raw form (the printed form rejects month 00). Pixels are verified afterwards.
        guard preset != .gpsOnly, let remaining = try? await reader.read(file) else { return }
        var zeroArgs: [String] = []
        for field in remaining.fields where field.source == .exiftool && field.isInformative
            && FieldClassifier.isDate(field.name.lowercased()) && !kept.contains(field.name.lowercased()) {
            let arg = "-\(field.group):\(field.name)#=0000:00:00 00:00:00"
            if !zeroArgs.contains(arg) { zeroArgs.append(arg) }
        }
        if !zeroArgs.isEmpty { try? await exiftool(zeroArgs, file: file) }
    }

    private func exiftool(_ args: [String], file: URL) async throws {
        let result = try await tools.exiftool(["-overwrite_original", "-m"] + args + [file.path])
        let errorText = result.stderrString
        // exiftool exits 1 on real errors; "0 image files updated" with an error means nothing was written.
        if !result.succeeded || errorText.contains("Error:") {
            throw CleanError(Phrase("clean.error.exiftool"), details: errorText.isEmpty ? result.stdoutString : errorText)
        }
    }

    private func replace(_ target: URL, with source: URL) throws {
        _ = try FileManager.default.replaceItemAt(target, withItemAt: source, backupItemName: nil, options: [.usingNewMetadataOnly])
    }

    // MARK: - Verification

    enum Fingerprint: Sendable {
        case image(ContentVerifier.ImageFingerprint)
        /// SVG: pixels of a rendering.
        case rendered(ContentVerifier.ImageFingerprint)
        case streams([String])
        case pdf(ContentVerifier.PDFFingerprint)
        case office(ContentVerifier.OfficeFingerprint)
    }

    private func contentFingerprint(_ url: URL, format: MediaFormat) async throws -> Fingerprint {
        if format == .svg {
            return .rendered(try await renderSVG(url, original: true))
        }
        switch format.kind {
        case .photo, .raw:
            guard let print = ContentVerifier.imageFingerprint(url) else {
                throw CleanError(Phrase("clean.error.decode.original"))
            }
            return .image(print)
        case .video, .audio:
            return .streams(try await FFmpegCleaner.streamHashes(url, format: format, tools: tools))
        case .document:
            if format == .pdf {
                guard let print = ContentVerifier.pdfFingerprint(url) else { throw CleanError(Phrase("clean.error.pdf.open")) }
                return .pdf(print)
            }
            guard let print = ContentVerifier.officeFingerprint(url, format: format) else { throw CleanError(Phrase("clean.error.docx.open")) }
            return .office(print)
        }
    }

    private func verifySameContent(_ url: URL, format: MediaFormat, fingerprint: Fingerprint) async throws {
        guard SafeWriter.fileSize(url) > 0 else { throw CleanError(Phrase("clean.error.verify"), details: "empty result") }
        switch fingerprint {
        case let .image(expected):
            guard let actual = ContentVerifier.imageFingerprint(url) else {
                throw CleanError(Phrase("clean.error.verify"), details: "result does not decode")
            }
            guard actual == expected else {
                throw CleanError(Phrase("clean.error.verify"), details: "decoded pixels differ (\(expected.width)x\(expected.height) → \(actual.width)x\(actual.height))")
            }
        case let .rendered(expected):
            let actual = try await renderSVG(url, original: false)
            guard actual == expected else {
                throw CleanError(Phrase("clean.error.verify"), details: "rendered SVG differs")
            }
        case let .streams(expected):
            let actual = try await FFmpegCleaner.streamHashes(url, format: format, tools: tools)
            guard actual == expected else {
                throw CleanError(Phrase("clean.error.verify"), details: "stream packets differ:\n\(expected)\n\(actual)")
            }
        case let .pdf(expected):
            guard let actual = ContentVerifier.pdfFingerprint(url) else {
                throw CleanError(Phrase("clean.error.verify"), details: "result PDF does not open")
            }
            guard actual == expected else {
                throw CleanError(Phrase("clean.error.verify"), details: "PDF pages or text differ")
            }
        case let .office(expected):
            guard let actual = ContentVerifier.officeFingerprint(url, format: format) else {
                throw CleanError(Phrase("clean.error.verify"), details: "result is not a well-formed document")
            }
            guard actual.content == expected.content else {
                let changed = zip(expected.content, actual.content).first { $0 != $1 }.map { "\($0.0.prefix(300))\n\($0.1.prefix(300))" }
                throw CleanError(Phrase("clean.error.verify"), details: "document content differs:\n" + (changed ?? "number of parts"))
            }
            let broken = actual.brokenLinks.subtracting(expected.brokenLinks)
            guard broken.isEmpty else {
                throw CleanError(Phrase("clean.error.verify"), details: "links inside the document lead nowhere:\n" + broken.sorted().joined(separator: "\n"))
            }
        }
    }

    private func renderSVG(_ url: URL, original: Bool) async throws -> ContentVerifier.ImageFingerprint {
        let data = try Data(contentsOf: url)
        guard let print = await MainActor.run(body: { ContentVerifier.svgFingerprint(data) }) else {
            throw original ? CleanError(Phrase("clean.error.decode.original"))
                : CleanError(Phrase("clean.error.verify"), details: "result SVG does not render")
        }
        return print
    }

    /// For intentional content changes: the file must still decode / play.
    private func verifyDecodes(_ url: URL, format: MediaFormat) throws {
        guard SafeWriter.fileSize(url) > 0 else { throw CleanError(Phrase("clean.error.verify"), details: "empty result") }
        if format.kind == .photo || format.kind == .raw {
            guard ContentVerifier.imageDecodes(url) != nil else {
                throw CleanError(Phrase("clean.error.verify"), details: "result does not decode")
            }
        }
    }
}

/// exiftool argument sets for each preset.
enum ExifToolArgs {
    struct KeepFlags {
        let orientation: Bool
        let icc: Bool
    }

    /// Orientation is kept unless it is normal; the color profile unless it is standard sRGB.
    static func keepFlags(_ metadata: FileMetadata) -> KeepFlags {
        let orientation = metadata.fields.first { $0.name == "Orientation" && $0.source == .exiftool }?.value
        let keepOrientation = orientation.map { !$0.lowercased().hasPrefix("horizontal (normal)") && $0 != "1" } ?? false
        let hasICC = metadata.fields.contains { $0.group.hasPrefix("ICC") }
        let description = metadata.fields.first { $0.group.hasPrefix("ICC") && $0.name == "ProfileDescription" }?.value.lowercased() ?? ""
        let isSRGB = description.contains("srgb")
        return KeepFlags(orientation: keepOrientation, icc: hasICC && !isSRGB)
    }

    static func image(preset: CleanPreset, keepOrientation: Bool, keepICC: Bool) -> [String] {
        var args = ["-all=", "--Adobe:all"]
        var copy: [String] = []
        if preset == .keepEssentials {
            copy += ["-DateTimeOriginal", "-CreateDate", "-OffsetTimeOriginal", "-Make", "-Model", "-LensMake", "-LensModel"]
        }
        if keepOrientation { copy.append("-Orientation") }
        if keepICC { copy.append("-ICC_Profile") }
        if !copy.isEmpty { args += ["-tagsfromfile", "@"] + copy }
        return args
    }

    /// Deletes every location field found in the file, plus the usual GPS groups.
    static func gpsOnly(metadata: FileMetadata) -> [String] {
        var args = ["-GPS:all=", "-XMP:GPS*="]
        var seen = Set<String>()
        for field in metadata.fields where field.source == .exiftool && FieldClassifier.isLocation(field) {
            let arg = "-\(field.group):\(field.name)="
            if seen.insert(arg).inserted { args.append(arg) }
        }
        return args
    }

    /// RAW: remove identifying data only; keep everything needed to develop the file.
    /// The GPS directory is emptied but kept with its version tag: Canon CR3 stops decoding in macOS
    /// when its GPS box disappears.
    static func raw(preset: CleanPreset, metadata: FileMetadata) -> [String] {
        let hasGPSDirectory = metadata.fields.contains { $0.group == "GPS" }
        let gps = hasGPSDirectory ? ["-GPS:all=", "-GPS:GPSVersionID=2.3.0.0", "-XMP:GPS*="] : ["-XMP:GPS*="]
        if preset == .gpsOnly {
            return gps + gpsOnly(metadata: metadata).filter { !$0.hasPrefix("-GPS:") }
        }
        var args = gps + [
            "-XMP:all=", "-IPTC:all=", "-Photoshop:all=",
            "-*Serial*=", "-*Owner*=", "-Artist=", "-Copyright=", "-ImageUniqueID=", "-UserComment=",
            "-ImageDescription=", "-DocumentName=", "-Software=", "-HostComputer=", "-ProcessingSoftware=",
            "-OriginalRawFileName=", "-RawDataUniqueID=", "-*Location*=", "-XPComment=", "-XPAuthor=",
        ]
        if preset == .boom {
            args += ["-*Date*=", "-*OffsetTime*=", "-SubSecTime*=", "-*TimeStamp*="]
        }
        return args
    }

    /// Re-add capture date and device after a full QuickTime strip.
    static func quickTimeEssentials(from reference: URL) -> [String] {
        ["-tagsfromfile", reference.path, "-QuickTime:CreateDate", "-Keys:CreationDate", "-Make", "-Model"]
    }
}
