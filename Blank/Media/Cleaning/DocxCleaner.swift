import Foundation

/// Removes personal metadata from a DOCX while keeping the document working:
/// core/app properties emptied, custom properties and people.xml removed (with their
/// relationships and content types), comment/revision authors blanked, dates and editing-session
/// IDs (rsid) removed, attached template path and document IDs removed. Embedded images are
/// returned for separate cleaning with exiftool.
enum DocxCleaner {
    struct Output {
        var items: [ZipItem]
        /// Paths of embedded images (word/media/…) that should be cleaned by exiftool.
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
        var removedParts = Set<String>()

        for index in items.indices where !items[index].isDirectory {
            let path = items[index].path
            switch path {
            case "docProps/core.xml":
                var core = emptyCore
                if keepCreated, let created = createdElement(in: items[index].data) {
                    core = core.replacingOccurrences(of: "></cp:coreProperties>", with: ">\(created)</cp:coreProperties>")
                }
                items[index].data = Data(core.utf8)
            case "docProps/app.xml":
                items[index].data = Data(emptyApp.utf8)
            case "docProps/custom.xml", "word/people.xml":
                removedParts.insert(path)
            default:
                if path.hasPrefix("word/"), path.hasSuffix(".xml") {
                    items[index].data = Data(cleanWordXML(String(decoding: items[index].data, as: UTF8.self), path: path).utf8)
                }
            }
        }

        items.removeAll { removedParts.contains($0.path) }

        // Drop relationships and content-type overrides of removed parts; drop the attached-template link.
        for index in items.indices where !items[index].isDirectory {
            let path = items[index].path
            if path.hasSuffix(".rels") || path == "[Content_Types].xml" {
                var xml = String(decoding: items[index].data, as: UTF8.self)
                for removed in removedParts {
                    let fileName = (removed as NSString).lastPathComponent
                    xml = removeElements(xml, tag: "Relationship", containing: "Target=\"\(fileName)\"")
                    xml = removeElements(xml, tag: "Relationship", containing: "Target=\"/\(removed)\"")
                    xml = removeElements(xml, tag: "Relationship", containing: "Target=\"\(removed)\"")
                    xml = removeElements(xml, tag: "Override", containing: "PartName=\"/\(removed)\"")
                }
                if path == "word/_rels/settings.xml.rels" {
                    xml = removeElements(xml, tag: "Relationship", containing: "attachedTemplate")
                }
                items[index].data = Data(xml.utf8)
            }
        }

        let media = items.filter {
            !$0.isDirectory && $0.path.hasPrefix("word/media/")
                && imageExtensions.contains(($0.path as NSString).pathExtension.lowercased())
        }.map(\.path)
        return Output(items: items, mediaPaths: media)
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
