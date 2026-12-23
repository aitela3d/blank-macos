import Foundation

enum MetadataReadError: Error, LocalizedError, Sendable {
    case toolsUnavailable
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .toolsUnavailable: "Built-in tools are unavailable"
        case let .failed(details): details
        }
    }
}

/// Reads metadata with exiftool (all groups, duplicates kept), adds ffprobe container/stream
/// tags for MKV/WebM/AVI/MP3, own DOCX inspection and macOS extended attributes.
struct MetadataReader: Sendable {
    let tools: Tools

    /// Files per exiftool process for still images/documents.
    static let batchSize = 40

    static let exiftoolReadArgs = [
        "-j", "-a", "-G1", "-s", "-c", "%+.6f", "-api", "LargeFileSupport=1", "-charset", "filename=utf8",
    ]

    /// Reads many files, a few exiftool processes in parallel.
    func read(_ urls: [URL], maxParallel: Int = 3) async -> [URL: Result<FileMetadata, MetadataReadError>] {
        // Videos get embedded-data extraction (-ee) and run alone; the rest are batched.
        let videos = urls.filter { MediaFormat(url: $0)?.kind == .video }
        let others = urls.filter { MediaFormat(url: $0)?.kind != .video }
        var batches: [[URL]] = stride(from: 0, to: others.count, by: Self.batchSize).map {
            Array(others[$0..<min($0 + Self.batchSize, others.count)])
        }
        batches += videos.map { [$0] }

        var results: [URL: Result<FileMetadata, MetadataReadError>] = [:]
        await withTaskGroup(of: [URL: Result<FileMetadata, MetadataReadError>].self) { group in
            var next = 0
            func addNext() {
                guard next < batches.count else { return }
                let batch = batches[next]
                next += 1
                group.addTask { await readBatch(batch) }
            }
            for _ in 0..<max(1, maxParallel) { addNext() }
            for await partial in group {
                results.merge(partial) { $1 }
                addNext()
            }
        }
        return results
    }

    func read(_ url: URL) async throws -> FileMetadata {
        let results = await read([url], maxParallel: 1)
        switch results[url] {
        case let .success(metadata)?: return metadata
        case let .failure(error)?: throw error
        case nil: throw MetadataReadError.failed("no result")
        }
    }

    private func readBatch(_ urls: [URL]) async -> [URL: Result<FileMetadata, MetadataReadError>] {
        guard !urls.isEmpty else { return [:] }
        var args = Self.exiftoolReadArgs
        if urls.contains(where: { MediaFormat(url: $0)?.kind == .video }) { args.append("-ee") }
        args += urls.map(\.path)
        let result: ProcessResult
        do {
            result = try await tools.exiftool(args, timeout: 600)
        } catch {
            // One bad file must not take the whole batch down with it.
            if urls.count > 1, !Task.isCancelled { return await readOneByOne(urls) }
            return Dictionary(uniqueKeysWithValues: urls.map { ($0, .failure(MetadataReadError.failed(error.localizedDescription))) })
        }
        let parsed = Self.parseExiftoolJSON(result.stdout)
        if parsed.isEmpty, urls.count > 1, !Task.isCancelled { return await readOneByOne(urls) }
        var out: [URL: Result<FileMetadata, MetadataReadError>] = [:]
        for url in urls {
            guard let raw = parsed[url.path] ?? unreadable(url) else {
                let details = result.stderrString.isEmpty ? "exiftool returned no data" : result.stderrString
                out[url] = .failure(.failed(details))
                continue
            }
            var rawFields = raw.fields
            var warnings = raw.warnings
            if let format = MediaFormat(url: url) {
                if format.usesFFprobeForReading {
                    let probe = await probeFields(url)
                    rawFields += probe.fields
                    warnings += probe.warnings
                }
                if format.isOffice, let items = try? ZipPackage.read(url) {
                    let own = OfficeInspector.fields(items, format: format.label)
                        .map { RawField(source: .office, group: $0.group, name: $0.name, value: $0.value) }
                    // Properties that both know are shown once: the own reading keeps the exact names, needed to edit them.
                    let known = Set(own.filter { $0.group.hasSuffix("-Core") || $0.group.hasSuffix("-App") }.map { $0.name.lowercased() })
                    func key(_ field: RawField) -> String { field.name.lowercased().filter { $0.isLetter || $0.isNumber } + "=" + field.value }
                    let custom = Set(own.filter { $0.group.hasSuffix("-Custom") }.map(key))
                    rawFields.removeAll { ($0.group == "XML" || $0.group.hasPrefix("XMP")) && (known.contains($0.name.lowercased()) || custom.contains(key($0))) }
                    rawFields += own
                    rawFields += await recordingFields(items, group: format.label + "-Media")
                }
                if format == .pdf {
                    rawFields += PDFInspector.fields(url).map { RawField(source: .embedded, group: $0.group, name: $0.name, value: $0.value) }
                }
                if format == .svg, let data = try? Data(contentsOf: url) {
                    rawFields += JPEGMetadata.summary(DataURIImages.find(in: data).map(\.data), group: "SVG-Images")
                        .map { RawField(source: .embedded, group: $0.group, name: $0.name, value: $0.value) }
                }
            }
            let isRaw = MediaFormat(url: url)?.kind == .raw
            out[url] = .success(Self.assemble(rawFields: rawFields, xattrs: XAttr.entries(url), warnings: warnings, isRaw: isRaw))
        }
        return out
    }

    /// Place, date, camera and author of videos and sounds inserted into a document.
    private func recordingFields(_ items: [ZipItem], group: String) async -> [RawField] {
        let paths = Set(OfficeCleaner.recordingPaths(items).prefix(20))
        guard !paths.isEmpty, let work = try? WorkArea(savingIn: FileManager.default.temporaryDirectory) else { return [] }
        defer { work.cleanup() }
        var files: [String] = []
        for (index, item) in items.filter({ paths.contains($0.path) }).enumerated() {
            let file = work.url("media-\(index).\((item.path as NSString).pathExtension)")
            if (try? item.data.write(to: file)) != nil { files.append(file.path) }
        }
        let tags = ["GPSPosition", "CreationDate", "DateTimeOriginal", "Make", "Model", "Artist", "Author", "Title", "Comment"]
        guard let result = try? await tools.exiftool(["-j", "-G1", "-s", "-c", "%+.6f"] + tags.map { "-\($0)" } + files, timeout: 600) else { return [] }
        var values: [String: [String]] = [:]
        for file in Self.parseExiftoolJSON(result.stdout).values {
            for field in file.fields where !(values[field.name] ?? []).contains(field.value) { values[field.name, default: []].append(field.value) }
        }
        return tags.flatMap { name -> [RawField] in
            let list = values[name] ?? []
            // Every place on its own line, so that the map link works.
            let lines = name == "GPSPosition" ? Array(list) : list.isEmpty ? [] : [list.joined(separator: "; ")]
            return lines.map { RawField(source: .embedded, group: group, name: name, value: $0) }
        }
    }

    /// exiftool does not know every format that can be converted: that is not an error.
    private func unreadable(_ url: URL) -> ParsedFile? {
        guard MediaFormat(url: url)?.isConvertOnly == true, FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        return ParsedFile(fields: [], warnings: [])
    }

    private func readOneByOne(_ urls: [URL]) async -> [URL: Result<FileMetadata, MetadataReadError>] {
        var out: [URL: Result<FileMetadata, MetadataReadError>] = [:]
        for url in urls { out.merge(await readBatch([url])) { $1 } }
        return out
    }

    // MARK: - Assembly

    struct RawField: Sendable, Equatable {
        let source: FieldSource
        let group: String
        let name: String
        let value: String
    }

    /// Classifies, de-duplicates (same name + value from different sources) and sorts fields; finds GPS.
    static func assemble(rawFields: [RawField], xattrs: [XAttrEntry], warnings: [String], isRaw: Bool = false) -> FileMetadata {
        var fields: [MetadataField] = []
        var allFields: [MetadataField] = []
        var seenKeys: [String: Int] = [:]
        var seenNameValue = Set<String>()
        for raw in rawFields {
            guard !FieldClassifier.ignoredGroups.contains(raw.group) else { continue }
            let value = raw.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            let normalizedName = raw.name.lowercased().replacingOccurrences(of: "_", with: "")
            let nameValue = "\(normalizedName)=\(value)"
            if raw.source != .exiftool, seenNameValue.contains(nameValue) { continue }
            seenNameValue.insert(nameValue)
            let key = "\(raw.source.rawValue):\(raw.group):\(raw.name)"
            let index = seenKeys[key, default: 0]
            seenKeys[key] = index + 1
            let classification = FieldClassifier.classify(group: raw.group, name: raw.name, value: value, isRaw: isRaw)
            let field = MetadataField(
                source: raw.source, group: raw.group, name: raw.name, value: value,
                category: classification.category, priority: classification.priority,
                isAI: classification.isAI, index: index
            )
            allFields.append(field)
            // Composite tags are computed by exiftool from other tags, not stored in the file.
            if raw.group != "Composite" { fields.append(field) }
        }
        // Stable sort: category, then priority, then original order.
        let ordered = fields.enumerated().sorted { a, b in
            if a.element.category != b.element.category { return a.element.category < b.element.category }
            if a.element.priority != b.element.priority { return a.element.priority < b.element.priority }
            return a.offset < b.offset
        }.map(\.element)
        return FileMetadata(fields: ordered, xattrs: xattrs, gps: findGPS(in: allFields), warnings: warnings)
    }

    // MARK: - exiftool JSON

    struct ParsedFile: Sendable {
        var fields: [RawField]
        var warnings: [String]
    }

    /// Parses `exiftool -j -G1` output into ordered fields per SourceFile.
    static func parseExiftoolJSON(_ data: Data) -> [String: ParsedFile] {
        guard !data.isEmpty else { return [:] }
        guard let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
            ?? (try? JSONSerialization.jsonObject(with: quotingNumbers(data))) as? [[String: Any]] else { return [:] }
        // JSONSerialization loses key order; recover it with one linear pass over the text
        // (exiftool prints one "key": value per line, objects in the same order as the array).
        let orders = keyOrders(String(decoding: data, as: UTF8.self))
        var out: [String: ParsedFile] = [:]
        for (objectIndex, object) in array.enumerated() {
            guard let source = object["SourceFile"] as? String else { continue }
            var parsed = ParsedFile(fields: [], warnings: [])
            var keys = objectIndex < orders.count ? orders[objectIndex].filter { object[$0] != nil } : []
            let known = Set(keys)
            keys += object.keys.filter { !known.contains($0) }.sorted()
            for key in keys where key != "SourceFile" {
                guard let value = object[key] else { continue }
                let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
                let group = parts.count == 2 ? parts[0] : ""
                let name = parts.count == 2 ? parts[1] : key
                let string = stringify(value)
                if group == "ExifTool", name == "Warning" || name == "Error" {
                    parsed.warnings.append(string)
                    continue
                }
                parsed.fields.append(RawField(source: .exiftool, group: group, name: name, value: string))
            }
            out[source] = parsed
        }
        return out
    }

    /// exiftool prints any number-like text without quotes, so a comment "1e999" becomes a number that
    /// JSON parsers refuse. Turns bare exponent numbers into strings.
    static func quotingNumbers(_ data: Data) -> Data {
        let text = String(decoding: data, as: UTF8.self)
        guard let regex = try? NSRegularExpression(pattern: #"(?m)^(\s*"[^"\n]*": )(-?\d[\d.]*[eE][-+]?\d+)(,?)$"#) else { return data }
        let quoted = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: #"$1"$2"$3"#)
        return Data(quoted.utf8)
    }

    /// Key order of each top-level object, from lines like `  "Group:Tag": value,`.
    static func keyOrders(_ text: String) -> [[String]] {
        var orders: [[String]] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.drop { $0 == " " || $0 == "\t" || $0 == "[" || $0 == "{" }
            guard trimmed.first == "\"", let close = trimmed.dropFirst().firstIndex(of: "\"") else { continue }
            let key = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            let rest = trimmed[trimmed.index(after: close)...]
            guard rest.first == ":" else { continue }
            if key == "SourceFile" {
                orders.append([key])
            } else if !orders.isEmpty {
                orders[orders.count - 1].append(key)
            }
        }
        return orders
    }

    static func stringify(_ value: Any) -> String {
        switch value {
        case let string as String: return string
        // exiftool writes yes and no as JSON true and false; as a number they would read "1" and "0".
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): return number.boolValue ? "True" : "False"
        case let number as NSNumber: return number.stringValue
        case let array as [Any]: return array.map(stringify).joined(separator: ", ")
        case let dict as [String: Any]:
            return dict.keys.sorted().map { "\($0): \(stringify(dict[$0] ?? ""))" }.joined(separator: "; ")
        default: return String(describing: value)
        }
    }

    // MARK: - ffprobe

    private func probeFields(_ url: URL) async -> ParsedFile {
        let args = ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", "-show_chapters", url.path]
        guard let result = try? await tools.ffprobe(args, timeout: 120), result.succeeded else {
            return ParsedFile(fields: [], warnings: [])
        }
        return ParsedFile(fields: Self.parseFFprobeJSON(result.stdout), warnings: [])
    }

    static func parseFFprobeJSON(_ data: Data) -> [RawField] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var out: [RawField] = []
        if let format = root["format"] as? [String: Any], let tags = format["tags"] as? [String: Any] {
            for key in tags.keys.sorted() {
                out.append(RawField(source: .ffprobe, group: "Container", name: key, value: stringify(tags[key] ?? "")))
            }
        }
        if let streams = root["streams"] as? [[String: Any]] {
            for stream in streams {
                let index = (stream["index"] as? NSNumber)?.intValue ?? 0
                let group = "Stream\(index)"
                if (stream["codec_type"] as? String) == "attachment" {
                    let tags = stream["tags"] as? [String: Any] ?? [:]
                    let name = stringify(tags["filename"] ?? "attachment")
                    out.append(RawField(source: .ffprobe, group: group, name: "Attachment", value: name))
                    continue
                }
                if let disposition = stream["disposition"] as? [String: Any],
                   (disposition["attached_pic"] as? NSNumber)?.intValue == 1 {
                    out.append(RawField(source: .ffprobe, group: group, name: "CoverArt", value: stringify(stream["codec_name"] ?? "image")))
                }
                if let tags = stream["tags"] as? [String: Any] {
                    for key in tags.keys.sorted() {
                        out.append(RawField(source: .ffprobe, group: group, name: key, value: stringify(tags[key] ?? "")))
                    }
                }
            }
        }
        if let chapters = root["chapters"] as? [[String: Any]] {
            for (i, chapter) in chapters.enumerated() {
                if let tags = chapter["tags"] as? [String: Any], let title = tags["title"] {
                    out.append(RawField(source: .ffprobe, group: "Chapter\(i + 1)", name: "ChapterTitle", value: stringify(title)))
                }
            }
        }
        return out
    }

    // MARK: - GPS

    static func findGPS(in fields: [MetadataField]) -> GPSCoordinate? {
        func number(_ s: String) -> Double? {
            let cleaned = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "+", with: "")
            return Double(cleaned.split(separator: " ").first.map(String.init) ?? cleaned)
        }
        let lat = fields.first { $0.group == "Composite" && $0.name == "GPSLatitude" }.flatMap { number($0.value) }
        let lon = fields.first { $0.group == "Composite" && $0.name == "GPSLongitude" }.flatMap { number($0.value) }
        if let lat, let lon, let gps = GPSCoordinate(latitude: lat, longitude: lon) { return gps }

        for field in fields where ["GPSPosition", "GPSCoordinates"].contains(field.name) {
            let parts = field.value.split(separator: ",").compactMap { number(String($0)) }
            if parts.count >= 2, let gps = GPSCoordinate(latitude: parts[0], longitude: parts[1]) { return gps }
        }
        // ISO 6709 strings such as "+55.7558+037.6173/" (ffprobe "location" tags).
        let iso = try? NSRegularExpression(pattern: #"^([+-]\d{1,2}(?:\.\d+)?)([+-]\d{1,3}(?:\.\d+)?)"#)
        for field in fields where field.name.lowercased().contains("location") || field.name.lowercased().contains("iso6709") {
            let value = field.value
            if let iso, let match = iso.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
               let r1 = Range(match.range(at: 1), in: value), let r2 = Range(match.range(at: 2), in: value),
               let lat = number(String(value[r1])), let lon = number(String(value[r2])),
               let gps = GPSCoordinate(latitude: lat, longitude: lon) {
                return gps
            }
        }
        return nil
    }
}
