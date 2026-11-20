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
        var notes: [String] = []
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
            try Task.checkCancellation()

            stage(.processing)
            var notes: [String] = []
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
            return FileJobResult(status: .done, finalURL: final, message: nil, details: nil, notes: notes,
                                 remaining: remaining, trashedOriginal: commit.trashedOriginal)
        } catch {
            return .failed(CleanError.from(error))
        }
    }

    // MARK: - Cleaning by format

    enum CleanOutcome {
        case cleaned([String])
        case skipped(String)
    }

    private func clean(result: URL, reference: URL, format: MediaFormat, preset: CleanPreset,
                       metadata: FileMetadata, work: WorkArea) async throws -> CleanOutcome {
        switch format.kind {
        case .photo:
            return try await cleanPhoto(result, format: format, preset: preset, metadata: metadata)
        case .raw:
            try await exiftool(ExifToolArgs.raw(preset: preset, metadata: metadata), file: result)
            try await sweepKeepingPixels(result, preset: preset, work: work)
            return .cleaned([])
        case .video, .audio:
            if format.hasNoEmbeddedMetadata { return .cleaned([L("clean.note.mpeg")]) }
            return try await cleanMedia(result: result, reference: reference, format: format, preset: preset,
                                        metadata: metadata, work: work)
        case .document:
            if format == .pdf {
                if preset == .gpsOnly { return .cleaned([L("clean.note.nogps")]) }
                switch try PDFCleaner.clean(result, keepCreationDate: preset == .keepEssentials) {
                case let .cleaned(notes): return .cleaned(notes)
                case let .skipped(reason): return .skipped(reason)
                }
            }
            return try await cleanDocx(result, preset: preset, work: work)
        }
    }

    private func cleanPhoto(_ file: URL, format: MediaFormat, preset: CleanPreset, metadata: FileMetadata) async throws -> CleanOutcome {
        if format == .bmp {
            return .cleaned([L("clean.note.bmp")])
        }
        if format == .svg {
            // SVG has no location data; Boom and "keep essentials" remove editor data and descriptions.
            if preset == .gpsOnly { return .cleaned([L("clean.note.nogps")]) }
            let cleaned = try SVGCleaner.clean(try Data(contentsOf: file))
            guard ContentVerifier.isWellFormedXML(cleaned) else {
                throw CleanError(L("clean.error.verify"), details: "cleaned SVG is not well-formed XML")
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
            try await exiftool(ExifToolArgs.image(preset: preset, keepOrientation: keep.orientation, keepICC: keep.icc), file: file)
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
            if location.isEmpty { return .cleaned([L("clean.note.nogps")]) }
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

    private func cleanDocx(_ file: URL, preset: CleanPreset, work: WorkArea) async throws -> CleanOutcome {
        let items: [ZipItem]
        do {
            items = try ZipPackage.read(file)
        } catch {
            throw CleanError(L("clean.error.docx.open"), details: error.localizedDescription)
        }
        var output: DocxCleaner.Output
        if preset == .gpsOnly {
            output = DocxCleaner.Output(items: items, mediaPaths: items.filter {
                !$0.isDirectory && $0.path.hasPrefix("word/media/")
                    && DocxCleaner.imageExtensions.contains(($0.path as NSString).pathExtension.lowercased())
            }.map(\.path))
        } else {
            output = DocxCleaner.clean(items, keepCreated: preset == .keepEssentials)
        }
        // Clean embedded images with exiftool (via temp files).
        for path in output.mediaPaths {
            guard let index = output.items.firstIndex(where: { $0.path == path }) else { continue }
            let ext = (path as NSString).pathExtension.lowercased()
            let temp = work.url("media-\(UUID().uuidString).\(ext)")
            try output.items[index].data.write(to: temp)
            let args = preset == .gpsOnly
                ? ["-GPS:all=", "-XMP:GPS*="]
                : ExifToolArgs.image(preset: .boom, keepOrientation: true, keepICC: true)
            try? await exiftool(args, file: temp)
            if ext == "png", preset != .gpsOnly { try? PNGChunkFilter.filterFile(temp, keepICC: true, keepExifAndXMP: false) }
            if let cleaned = try? Data(contentsOf: temp), !cleaned.isEmpty, ContentVerifier.imageDecodes(temp) != nil {
                output.items[index].data = cleaned
            }
            try? FileManager.default.removeItem(at: temp)
        }
        do {
            try ZipPackage.write(output.items, to: file)
        } catch {
            throw CleanError(L("clean.error.docx.write"), details: error.localizedDescription)
        }
        return .cleaned([])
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
            throw CleanError(L("clean.error.exiftool"), details: errorText.isEmpty ? result.stdoutString : errorText)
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
        case docx(String)
    }

    private func contentFingerprint(_ url: URL, format: MediaFormat) async throws -> Fingerprint {
        if format == .svg {
            return .rendered(try await renderSVG(url, original: true))
        }
        switch format.kind {
        case .photo, .raw:
            guard let print = ContentVerifier.imageFingerprint(url) else {
                throw CleanError(L("clean.error.decode.original"))
            }
            return .image(print)
        case .video, .audio:
            return .streams(try await FFmpegCleaner.streamHashes(url, format: format, tools: tools))
        case .document:
            if format == .pdf {
                guard let print = ContentVerifier.pdfFingerprint(url) else { throw CleanError(L("clean.error.pdf.open")) }
                return .pdf(print)
            }
            guard let text = ContentVerifier.docxText(url) else { throw CleanError(L("clean.error.docx.open")) }
            return .docx(text)
        }
    }

    private func verifySameContent(_ url: URL, format: MediaFormat, fingerprint: Fingerprint) async throws {
        guard SafeWriter.fileSize(url) > 0 else { throw CleanError(L("clean.error.verify"), details: "empty result") }
        switch fingerprint {
        case let .image(expected):
            guard let actual = ContentVerifier.imageFingerprint(url) else {
                throw CleanError(L("clean.error.verify"), details: "result does not decode")
            }
            guard actual == expected else {
                throw CleanError(L("clean.error.verify"), details: "decoded pixels differ (\(expected.width)x\(expected.height) → \(actual.width)x\(actual.height))")
            }
        case let .rendered(expected):
            let actual = try await renderSVG(url, original: false)
            guard actual == expected else {
                throw CleanError(L("clean.error.verify"), details: "rendered SVG differs")
            }
        case let .streams(expected):
            let actual = try await FFmpegCleaner.streamHashes(url, format: format, tools: tools)
            guard actual == expected else {
                throw CleanError(L("clean.error.verify"), details: "stream packets differ:\n\(expected)\n\(actual)")
            }
        case let .pdf(expected):
            guard let actual = ContentVerifier.pdfFingerprint(url) else {
                throw CleanError(L("clean.error.verify"), details: "result PDF does not open")
            }
            guard actual == expected else {
                throw CleanError(L("clean.error.verify"), details: "PDF pages or text differ")
            }
        case let .docx(expected):
            guard let actual = ContentVerifier.docxText(url) else {
                throw CleanError(L("clean.error.verify"), details: "result DOCX is not well-formed")
            }
            guard actual == expected else {
                throw CleanError(L("clean.error.verify"), details: "DOCX text differs")
            }
        }
    }

    private func renderSVG(_ url: URL, original: Bool) async throws -> ContentVerifier.ImageFingerprint {
        let data = try Data(contentsOf: url)
        guard let print = await MainActor.run(body: { ContentVerifier.svgFingerprint(data) }) else {
            throw original ? CleanError(L("clean.error.decode.original"))
                : CleanError(L("clean.error.verify"), details: "result SVG does not render")
        }
        return print
    }

    /// For intentional content changes: the file must still decode / play.
    private func verifyDecodes(_ url: URL, format: MediaFormat) throws {
        guard SafeWriter.fileSize(url) > 0 else { throw CleanError(L("clean.error.verify"), details: "empty result") }
        if format.kind == .photo || format.kind == .raw {
            guard ContentVerifier.imageDecodes(url) != nil else {
                throw CleanError(L("clean.error.verify"), details: "result does not decode")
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
