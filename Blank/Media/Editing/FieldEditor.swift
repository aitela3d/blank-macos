import Foundation
import PDFKit

/// Manual editing of single metadata fields ("delete this line" / "change this value").
/// Every edit runs through `MediaCleaner` (safe copy → edit → verify → replace) and is checked:
/// if the field did not actually change, the edit fails and the original stays untouched.
enum FieldEditor {
    enum Action: Sendable, Equatable {
        case delete
        case set(String)
    }

    struct Capability: Equatable {
        var canDelete: Bool
        var canEdit: Bool
        static let none = Capability(canDelete: false, canEdit: false)
    }

    /// exiftool groups that are never written field by field.
    private static let readOnlyGroups = ["File", "ZIP", "Composite", "ExifTool", "System", "ICC", "Adobe", "JFIF"]

    static func capability(of field: MetadataField, format: MediaFormat) -> Capability {
        guard field.category != .technical else { return .none }
        let shortText = field.value.count <= 2000 && !field.value.hasPrefix("(Binary data")
        if readOnlyGroups.contains(where: { field.group.hasPrefix($0) }) { return .none }
        if format.editsWithFFmpeg {
            guard ffmpegKey(for: field) != nil else { return .none }
            return Capability(canDelete: true, canEdit: shortText)
        }
        switch format {
        case .bmp, .svg, .mpeg:
            return .none
        case .docx, .xlsx, .pptx:
            if field.source == .office {
                if ["-Core", "-App", "-Custom"].contains(where: field.group.hasSuffix) {
                    return Capability(canDelete: true, canEdit: shortText)
                }
                let names = format == .docx ? docxInspectorFields.union(["LinkedFiles", "Printer", "SensitivityLabel", "SharePointProperties"]) : OfficeRules.fieldNames
                return Capability(canDelete: names.contains(field.name), canEdit: false)
            }
            return docxElement(for: field) != nil ? Capability(canDelete: true, canEdit: shortText) : .none
        case .pdf:
            if field.group == "PDF", pdfAttribute(for: field.name) != nil {
                let editable: Set<String> = ["Title", "Author", "Subject", "Keywords", "Creator"]
                return Capability(canDelete: true, canEdit: shortText && editable.contains(field.name))
            }
            if field.group.hasPrefix("XMP") { return Capability(canDelete: true, canEdit: false) }
            return .none
        default:
            guard field.source == .exiftool else { return .none }
            return Capability(canDelete: true, canEdit: shortText)
        }
    }

    /// Builds the transform for `MediaCleaner.process`.
    static func transform(field: MetadataField, action: Action, tools: Tools) -> MediaCleaner.Transform {
        { file, format, work in
            switch format {
            case _ where format.editsWithFFmpeg:
                try await ffmpegEdit(file: file, format: format, field: field, action: action, tools: tools, work: work)
            case .docx, .xlsx, .pptx:
                try officeEdit(file: file, field: field, action: action)
            case .pdf:
                try pdfEdit(file: file, field: field, action: action)
            default:
                let arg = "-\(field.group):\(field.name)=" + (action.value ?? "")
                let result = try await tools.exiftool(["-overwrite_original", "-m", arg, file.path])
                if !result.succeeded {
                    throw CleanError(Phrase("edit.error.failed"), details: result.stderrString)
                }
            }
            try await verifyChanged(file: file, field: field, action: action, tools: tools)
            return MediaCleaner.TransformResult(contentChanged: false)
        }
    }

    /// The edited field must be gone (delete) or carry the new value (set).
    private static func verifyChanged(file: URL, field: MetadataField, action: Action, tools: Tools) async throws {
        let after = try await MetadataReader(tools: tools).read(file)
        let sameName = after.fields.filter { $0.name.caseInsensitiveCompare(field.name) == .orderedSame }
        switch action {
        case .delete:
            if sameName.contains(where: { $0.group == field.group && $0.value == field.value }) {
                throw CleanError(Phrase("edit.error.unchanged"), details: "\(field.tagKey) is still present")
            }
        case let .set(value):
            let expected = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sameName.contains(where: { $0.value == expected || $0.value.contains(expected) }) {
                throw CleanError(Phrase("edit.error.unchanged"), details: "\(field.tagKey) does not read back as \"\(expected)\"")
            }
        }
    }

    // MARK: - ffmpeg formats

    /// Container / stream tag key for MKV, WebM, AVI and MP3 fields.
    static func ffmpegKey(for field: MetadataField) -> (stream: Int?, key: String)? {
        let stream: Int?
        if field.group.hasPrefix("Track"), let n = Int(field.group.dropFirst("Track".count)) {
            stream = n - 1
        } else if field.group.hasPrefix("Stream"), let n = Int(field.group.dropFirst("Stream".count)) {
            stream = n
        } else if ["Matroska", "Info", "RIFF", "Container", "AIFF"].contains(field.group) || field.group.hasPrefix("ID3") || field.group == "Vorbis" {
            stream = nil
        } else {
            return nil
        }
        let map: [String: String] = [
            "year": "date", "datecreated": "date", "recordingtime": "date", "software": "encoder",
            "encodedby": "encoded_by", "albumartist": "album_artist", "track": "track", "contentcreatedate": "date",
        ]
        if field.group == "AIFF" {
            let aiff = ["name": "title", "annotation": "comment", "author": "author", "copyright": "copyright"]
            guard let key = aiff[field.name.lowercased()] else { return nil }
            return (nil, key)
        }
        let lname = field.name.lowercased()
        return (stream, map[lname] ?? lname)
    }

    private static func ffmpegEdit(file: URL, format: MediaFormat, field: MetadataField, action: Action,
                                   tools: Tools, work: WorkArea) async throws {
        guard let target = ffmpegKey(for: field), let muxer = FFmpegCleaner.muxer(for: format) else {
            throw CleanError(Phrase("edit.error.unsupported"))
        }
        let output = work.url("edited.\(file.pathExtension)")
        var args = ["-v", "error", "-i", file.path, "-map", "0", "-c", "copy", "-map_metadata", "0", "-map_chapters", "0"]
        args += FFmpegCleaner.tagArguments(key: target.key, value: action.value ?? "", stream: target.stream, format: format)
        if format == .aiff { args += ["-write_id3v2", "1"] }
        args += ["-f", muxer, "-y", output.path]
        let result = try await tools.ffmpeg(args)
        guard result.succeeded, SafeWriter.fileSize(output) > 0 else {
            throw CleanError(Phrase("edit.error.failed"), details: result.stderrString)
        }
        _ = try FileManager.default.replaceItemAt(file, withItemAt: output, backupItemName: nil, options: [.usingNewMetadataOnly])
    }

    // MARK: - Office files

    static let docxInspectorFields: Set<String> = ["CommentAuthors", "RevisionAuthors", "RevisionDates", "EditSessionIDs", "People", "TemplatePath"]

    /// exiftool / inspector field → (part, element) in docProps.
    static func docxElement(for field: MetadataField) -> (part: String, element: String)? {
        let core: [String: String] = [
            "creator": "dc:creator", "lastmodifiedby": "cp:lastModifiedBy", "revisionnumber": "cp:revision",
            "createdate": "dcterms:created", "modifydate": "dcterms:modified", "lastprinted": "cp:lastPrinted",
            "title": "dc:title", "subject": "dc:subject", "description": "dc:description", "keywords": "cp:keywords",
            "category": "cp:category", "contentstatus": "cp:contentStatus",
        ]
        let app: [String: String] = [
            "company": "Company", "manager": "Manager", "application": "Application", "appversion": "AppVersion",
            "template": "Template", "totaledittime": "TotalTime", "hyperlinkbase": "HyperlinkBase",
        ]
        let lname = field.name.lowercased()
        if field.group.hasSuffix("-App") || field.group == "XML", let element = app[lname] { return ("docProps/app.xml", element) }
        if field.group.hasSuffix("-Core") || field.group.hasPrefix("XMP"), let element = core[lname] { return ("docProps/core.xml", element) }
        return nil
    }

    private static func officeEdit(file: URL, field: MetadataField, action: Action) throws {
        var items = try ZipPackage.read(file)
        let properties = OfficeCleaner.PropertyParts(items)
        func update(_ path: String, _ change: (String) -> String) {
            let paths = [properties.core, properties.app, properties.custom].first { $0.contains(path) } ?? [path]
            for index in items.indices where paths.contains(items[index].path) {
                items[index].data = Data(change(String(decoding: items[index].data, as: UTF8.self)).utf8)
            }
        }
        if field.group.hasSuffix("-Custom") {
            update("docProps/custom.xml") { xml in
                let name = NSRegularExpression.escapedPattern(for: field.name)
                switch action {
                case .delete:
                    return OfficeCleaner.replace(xml, #"<property\b[^>]*\bname=""# + name + #""[^>]*>[\s\S]*?</property>"#, with: "")
                case let .set(value):
                    return OfficeCleaner.replace(xml, #"(<property\b[^>]*\bname=""# + name + #""[^>]*>\s*<vt:[a-z0-9]+>)[^<]*(</vt:)"#,
                                               with: "$1" + NSRegularExpression.escapedTemplate(for: xmlEscape(value)) + "$2")
                }
            }
        } else if let target = docxElement(for: field) {
            update(target.part) { xml in
                let tag = NSRegularExpression.escapedPattern(for: target.element)
                switch action {
                case .delete:
                    return OfficeCleaner.replace(xml, "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)>|<\(tag)\\b[^>]*/>", with: "")
                case let .set(value):
                    let escaped = NSRegularExpression.escapedTemplate(for: xmlEscape(value))
                    return OfficeCleaner.replace(xml, "(<\(tag)\\b[^>]*>)[\\s\\S]*?(</\(tag)>)", with: "$1\(escaped)$2")
                }
            }
        } else if case .delete = action {
            OfficeLinks.remove(Set(items.map(\.path).filter { OfficeRules.isRemoved($0, field: field.name) }), from: &items)
            for index in items.indices where !items[index].isDirectory {
                items[index].data = OfficeRules.clean(items[index].data, path: items[index].path, field: field.name)
            }
            for index in items.indices where items[index].path.hasPrefix("word/") && items[index].path.hasSuffix(".xml") {
                var xml = String(decoding: items[index].data, as: UTF8.self)
                switch field.name {
                case "CommentAuthors", "RevisionAuthors":
                    xml = OfficeCleaner.replace(xml, #"(\sw:author=")[^"]*(")"#, with: "$1$2")
                    xml = OfficeCleaner.replace(xml, #"(\sw:initials=")[^"]*(")"#, with: "$1$2")
                case "RevisionDates":
                    xml = OfficeCleaner.replace(xml, #"\s+w:date="[^"]*""#, with: "")
                    xml = OfficeCleaner.replace(xml, #"\s+w16du:dateUtc="[^"]*""#, with: "")
                case "EditSessionIDs":
                    xml = OfficeCleaner.replace(xml, #"\s+w:rsid[A-Za-z]*="[^"]*""#, with: "")
                    xml = OfficeCleaner.replace(xml, #"<w:rsids>[\s\S]*?</w:rsids>"#, with: "")
                case "People":
                    xml = OfficeCleaner.replace(xml, #"(\sw15:author=")[^"]*(")"#, with: "$1$2")
                    xml = OfficeCleaner.replace(xml, #"(\sw15:userId=")[^"]*(")"#, with: "$1$2")
                case "TemplatePath":
                    xml = OfficeCleaner.replace(xml, #"<w:attachedTemplate\b[^>]*/>"#, with: "")
                default:
                    break
                }
                items[index].data = Data(xml.utf8)
            }
            if field.name == "TemplatePath" {
                update("word/_rels/settings.xml.rels") { OfficeCleaner.replace($0, #"<Relationship\b[^>]*attachedTemplate[^>]*/>"#, with: "") }
            }
        } else {
            throw CleanError(Phrase("edit.error.unsupported"))
        }
        try ZipPackage.write(items, to: file)
    }

    static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - PDF (rebuild; exiftool's PDF edits keep the old values in the file)

    static func pdfAttribute(for name: String) -> PDFDocumentAttribute? {
        switch name {
        case "Title": .titleAttribute
        case "Author": .authorAttribute
        case "Subject": .subjectAttribute
        case "Keywords": .keywordsAttribute
        case "Creator": .creatorAttribute
        case "Producer": .producerAttribute
        case "CreateDate": .creationDateAttribute
        case "ModifyDate": .modificationDateAttribute
        default: nil
        }
    }

    private static func pdfKey(_ attribute: PDFDocumentAttribute) -> String? {
        switch attribute {
        case .titleAttribute: "/Title"
        case .authorAttribute: "/Author"
        case .subjectAttribute: "/Subject"
        case .keywordsAttribute: "/Keywords"
        case .creatorAttribute: "/Creator"
        case .creationDateAttribute: "/CreationDate"
        default: nil
        }
    }

    private static func pdfEdit(file: URL, field: MetadataField, action: Action) throws {
        let data = try Data(contentsOf: file)
        guard let document = PDFDocument(data: data), !document.isLocked else { throw CleanError(Phrase("clean.error.pdf.open")) }
        if PDFCleaner.isSigned(data) { throw CleanError(Phrase("clean.skip.pdf.signed")) }
        var attributes: [PDFDocumentAttribute: Any] = [:]
        for (key, value) in document.documentAttributes ?? [:] {
            if let name = key as? String { attributes[PDFDocumentAttribute(rawValue: name)] = value }
            if let attribute = key as? PDFDocumentAttribute { attributes[attribute] = value }
        }
        attributes[.producerAttribute] = nil
        attributes[.modificationDateAttribute] = nil
        if let attribute = pdfAttribute(for: field.name) {
            switch action {
            case .delete:
                attributes[attribute] = nil
            case let .set(value):
                attributes[attribute] = attribute == .keywordsAttribute
                    ? value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    : value
            }
        }
        document.documentAttributes = Dictionary(uniqueKeysWithValues: attributes.map { ($0.key as AnyHashable, $0.value) })
        guard var rebuilt = document.dataRepresentation() else { throw CleanError(Phrase("clean.error.pdf.write")) }
        let keep = Set(attributes.keys.compactMap(pdfKey))
        rebuilt = PDFCleaner.blankInfoDictionaries(rebuilt, keepKeys: keep)
        rebuilt = PDFCleaner.blankXMPStreams(rebuilt)
        if !PDFCleaner.sameContent(data, rebuilt) {
            // A rebuild would change the text (fonts): only deletions can be done in place.
            guard case .delete = action, let patched = PDFCleaner.patchInPlace(data, keepKeys: keep) else {
                throw CleanError(Phrase("edit.error.pdf.rebuild"))
            }
            rebuilt = patched
        }
        try rebuilt.write(to: file, options: .atomic)
    }
}

extension FieldEditor.Action {
    var value: String? {
        if case let .set(value) = self { return value }
        return nil
    }
}
