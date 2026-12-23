import Foundation

/// Removes personal metadata from a Word, Excel or PowerPoint file while keeping it working:
/// core/app properties emptied, custom properties, thumbnail and people.xml removed (with their
/// relationships and content types). In Word files comment/revision authors are blanked, dates and
/// editing-session IDs (rsid), attached template path and document IDs removed; places of Excel and
/// PowerPoint are listed in `OfficeRules`. Embedded pictures and videos are cleaned separately.
enum OfficeCleaner {
    struct Output {
        var items: [ZipItem]
        /// Paths of embedded images (word/media/…, xl/media/…) that should be cleaned by exiftool.
        var mediaPaths: [String]
    }

    static let emptyCore = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:dcmitype="http://purl.org/dc/dcmitype/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"></cp:coreProperties>
    """

    static let emptyApp = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties" xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes"></Properties>
    """

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "tif", "tiff", "gif", "webp", "heic"]

    /// - Parameter keepCreated: keep `dcterms:created` (the "keep essentials" preset).
    static func clean(_ input: [ZipItem], keepCreated: Bool) -> Output {
        var items = input
        let properties = PropertyParts(items)
        // The thumbnail is a picture of the first page as it looked when the file was last saved.
        var removed = Set(items.filter { !$0.isDirectory && OfficeRules.isRemoved($0.path) }.map(\.path) + properties.thumbnails + properties.custom)
        removed.insert("word/people.xml")
        OfficeLinks.remove(removed, from: &items)

        for index in items.indices where !items[index].isDirectory {
            let path = items[index].path
            if properties.core.contains(path) {
                var core = emptyCore
                if keepCreated, let created = createdElement(in: items[index].data) {
                    core = core.replacingOccurrences(of: "></cp:coreProperties>", with: ">\(created)</cp:coreProperties>")
                }
                items[index].data = Data(core.utf8)
            } else if properties.app.contains(path) {
                items[index].data = Data(emptyApp.utf8)
            } else if path.hasPrefix("word/"), path.hasSuffix(".xml") {
                items[index].data = Data(cleanWordXML(String(decoding: items[index].data, as: UTF8.self), path: path).utf8)
            } else if path == "word/_rels/settings.xml.rels" {
                let xml = String(decoding: items[index].data, as: UTF8.self)
                items[index].data = Data(removeElements(xml, tag: "Relationship", containing: "attachedTemplate").utf8)
            }
            items[index].data = OfficeRules.clean(items[index].data, path: path)
        }
        return Output(items: items, mediaPaths: picturePaths(items))
    }

    /// Where a package keeps its properties. Office uses docProps/, other programs choose their own names:
    /// the links in "_rels/.rels" tell.
    struct PropertyParts {
        var core = ["docProps/core.xml"]
        var app = ["docProps/app.xml"]
        var custom = ["docProps/custom.xml"]
        var thumbnails: [String]

        init(_ items: [ZipItem]) {
            thumbnails = items.map(\.path).filter { $0.hasPrefix("docProps/thumbnail") }
            guard let rels = items.first(where: { $0.path == "_rels/.rels" }) else { return }
            for link in OfficeLinks.links(String(decoding: rels.data, as: UTF8.self)) where !link.isExternal {
                let path = OfficeLinks.resolve(link.target, from: rels.path)
                if link.type.hasSuffix("/core-properties") { core.append(path) }
                if link.type.hasSuffix("/extended-properties") || link.type.hasSuffix("/extendedProperties") { app.append(path) }
                if link.type.hasSuffix("/custom-properties") || link.type.hasSuffix("/customProperties") { custom.append(path) }
                if link.type.hasSuffix("/thumbnail") { thumbnails.append(path) }
            }
        }
    }

    /// Pictures of a Word, Excel or PowerPoint package (word/media/…, xl/media/…, ppt/media/…).
    static func picturePaths(_ items: [ZipItem]) -> [String] {
        items.filter { !$0.isDirectory && $0.path.contains("/media/")
            && imageExtensions.contains(($0.path as NSString).pathExtension.lowercased())
        }.map(\.path)
    }

    /// Office files inserted into the document as objects; they carry their own author and company.
    static func embeddedPackagePaths(_ items: [ZipItem]) -> [String] {
        let extensions: Set<String> = ["docx", "docm", "xlsx", "xlsm", "pptx", "pptm"]
        return items.filter { !$0.isDirectory && $0.path.contains("/embeddings/")
            && extensions.contains(($0.path as NSString).pathExtension.lowercased())
        }.map(\.path)
    }

    /// File names of pictures that Word stores next to them (they often are full paths).
    static let pictureNamePattern = #"(<(?:pic:cNvPr|wp:docPr)\b[^>]*?\sname=")([^"]*(?:[\\/]|\.(?i:jpe?g|png|gif|tiff?|heic|webp|bmp|svg|emf|wmf|pdf))[^"]*)(")"#
    /// Alt text that is just the path of the inserted file.
    static let picturePathAltPattern = #"(\sdescr=")((?:[A-Za-z]:\\|\\\\|/Users/|/home/|file:)[^"]*)(")"#
    /// The same in the older VML pictures.
    static let vmlPictureTitlePattern = #"(<v:imagedata\b[^>]*?\so:title=")([^"]+)(")"#

    /// Videos and sounds inserted into the document (usual in presentations).
    static func recordingPaths(_ items: [ZipItem]) -> [String] {
        items.filter { item in
            guard !item.isDirectory, item.path.contains("/media/"), let format = MediaFormat(url: URL(fileURLWithPath: item.path)) else { return false }
            return (format.kind == .video || format.kind == .audio) && !format.isConvertOnly && !format.hasNoEmbeddedMetadata
        }.map(\.path)
    }

    /// Cleans one XML part under word/.
    static func cleanWordXML(_ xml: String, path: String) -> String {
        var out = xml
        // Editing-session IDs.
        out = replace(out, #"\s+w:rsid[A-Za-z]*="[^"]*""#, with: "")
        out = replace(out, #"<w:rsids>[\s\S]*?</w:rsids>"#, with: "")
        out = replace(out, #"<w:rsids/>"#, with: "")
        // Authors of comments and tracked changes (attribute is required → keep it empty).
        out = replace(out, #"(\sw:author=")[^"]*(")"#, with: "$1$2")
        out = replace(out, #"(\sw:initials=")[^"]*(")"#, with: "$1$2")
        out = replace(out, #"(\sw15:author=")[^"]*(")"#, with: "$1$2")
        // Dates of comments and tracked changes (optional attributes).
        out = replace(out, #"\s+w:date="[^"]*""#, with: "")
        out = replace(out, #"\s+w16du:dateUtc="[^"]*""#, with: "")
        out = replace(out, pictureNamePattern, with: "$1Picture$3")
        out = replace(out, picturePathAltPattern, with: "$1$3")
        out = replace(out, vmlPictureTitlePattern, with: "$1$3")
        if path == "word/settings.xml" {
            out = replace(out, #"<w:attachedTemplate\b[^>]*/>"#, with: "")
            out = replace(out, #"<w:docVars>[\s\S]*?</w:docVars>"#, with: "")
            out = replace(out, #"<w1[45]:docId\b[^>]*/>"#, with: "")
        }
        return out
    }

    private static func createdElement(in data: Data) -> String? {
        let xml = String(decoding: data, as: UTF8.self)
        guard let regex = try? NSRegularExpression(pattern: #"<dcterms:created\b[^>]*>[^<]*</dcterms:created>"#),
              let match = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
              let range = Range(match.range, in: xml) else { return nil }
        return String(xml[range])
    }

    static func replace(_ text: String, _ pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    /// Removes self-closing or paired elements `<tag …>` whose start tag contains `needle`.
    private static func removeElements(_ xml: String, tag: String, containing needle: String) -> String {
        let escapedNeedle = NSRegularExpression.escapedPattern(for: needle)
        var out = replace(xml, "<\(tag)\\b[^>]*\(escapedNeedle)[^>]*/>", with: "")
        out = replace(out, "<\(tag)\\b[^>]*\(escapedNeedle)[^>]*>[\\s\\S]*?</\(tag)>", with: "")
        return out
    }
}
