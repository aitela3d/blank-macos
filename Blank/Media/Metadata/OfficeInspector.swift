import Foundation

/// Reads metadata of Word, Excel and PowerPoint files that exiftool does not report: comment and revision
/// authors, editing-session IDs (rsid), people.xml, attached template path, custom properties and
/// everything listed in `OfficeRules`.
enum OfficeInspector {
    struct RawField: Sendable, Equatable {
        let group: String
        let name: String
        let value: String
    }

    /// - Parameter format: "DOCX", "XLSX" or "PPTX", the beginning of the group names.
    static func fields(_ items: [ZipItem], format: String) -> [RawField] {
        // Only parts of Word files: the cells of a big sheet must not become one more copy in memory.
        var byPath: [String: String] = [:]
        for item in items where !item.isDirectory && item.path.hasPrefix("word/") && (item.path.hasSuffix(".xml") || item.path.hasSuffix(".rels")) {
            byPath[item.path] = String(decoding: item.data, as: UTF8.self)
        }
        let properties = OfficeCleaner.PropertyParts(items)
        func first(_ paths: [String]) -> String? {
            items.first { paths.contains($0.path) }.map { String(decoding: $0.data, as: UTF8.self) }
        }
        var out: [RawField] = []

        // Core and app properties (also read by exiftool; kept here so the format works on its own).
        if let core = first(properties.core) {
            for (tag, name) in [("dc:creator", "Creator"), ("cp:lastModifiedBy", "LastModifiedBy"),
                                ("dcterms:created", "CreateDate"), ("dcterms:modified", "ModifyDate"),
                                ("cp:lastPrinted", "LastPrinted"), ("cp:revision", "RevisionNumber"),
                                ("dc:title", "Title"), ("dc:subject", "Subject"), ("dc:description", "Description"),
                                ("cp:keywords", "Keywords"), ("cp:category", "Category"), ("cp:contentStatus", "ContentStatus")] {
                if let value = elementText(core, tag: tag), !value.isEmpty {
                    out.append(RawField(group: "\(format)-Core", name: name, value: value))
                }
            }
        }
        if let app = first(properties.app) {
            for (tag, name) in [("Application", "Application"), ("AppVersion", "AppVersion"), ("Company", "Company"),
                                ("Manager", "Manager"), ("Template", "Template"), ("TotalTime", "TotalEditTime"),
                                ("HyperlinkBase", "HyperlinkBase")] {
                if let value = elementText(app, tag: tag), !value.isEmpty {
                    out.append(RawField(group: "\(format)-App", name: name, value: value))
                }
            }
        }
        if let custom = first(properties.custom) {
            for (name, value) in customProperties(custom) {
                out.append(RawField(group: "\(format)-Custom", name: name, value: value))
            }
        }
        var commentAuthors = Set<String>()
        for (path, xml) in byPath where path.hasPrefix("word/comments") {
            commentAuthors.formUnion(attributeValues(xml, attribute: "w:author"))
            commentAuthors.formUnion(attributeValues(xml, attribute: "w:initials"))
        }
        if !commentAuthors.isEmpty {
            out.append(RawField(group: format, name: "CommentAuthors", value: commentAuthors.sorted().joined(separator: ", ")))
        }
        var revisionAuthors = Set<String>()
        var revisionDates = 0
        var rsidCount = 0
        for (path, xml) in byPath where path.hasPrefix("word/") && !path.hasPrefix("word/comments") {
            revisionAuthors.formUnion(attributeValues(xml, attribute: "w:author"))
            revisionDates += count(xml, pattern: #"\bw:date=""#)
            rsidCount += count(xml, pattern: #"\bw:rsid[A-Za-z]*=""#)
        }
        if !revisionAuthors.isEmpty {
            out.append(RawField(group: format, name: "RevisionAuthors", value: revisionAuthors.sorted().joined(separator: ", ")))
        }
        if revisionDates > 0 {
            out.append(RawField(group: format, name: "RevisionDates", value: "\(revisionDates)"))
        }
        if let settings = byPath["word/settings.xml"] {
            rsidCount += count(settings, pattern: #"<w:rsid "#)
        }
        if rsidCount > 0 {
            out.append(RawField(group: format, name: "EditSessionIDs", value: "\(rsidCount) rsid"))
        }
        if let people = byPath["word/people.xml"] {
            let persons = attributeValues(people, attribute: "w15:author")
                .union(attributeValues(people, attribute: "w:author"))
                .union(attributeValues(people, attribute: "w15:userId"))
            if !persons.isEmpty {
                out.append(RawField(group: format, name: "People", value: persons.sorted().joined(separator: ", ")))
            }
        }
        var pictureNames = Set<String>()
        for (path, xml) in byPath where path.hasPrefix("word/") && path.hasSuffix(".xml") {
            for pattern in [OfficeCleaner.pictureNamePattern, OfficeCleaner.picturePathAltPattern, OfficeCleaner.vmlPictureTitlePattern] {
                pictureNames.formUnion(secondGroup(xml, pattern: pattern))
            }
        }
        if !pictureNames.isEmpty {
            let sorted = pictureNames.sorted()
            out.append(RawField(group: format, name: "PictureFileNames",
                                value: sorted.prefix(10).joined(separator: "; ") + (sorted.count > 10 ? "; +\(sorted.count - 10)" : "")))
        }
        let picturePaths = Set(OfficeCleaner.picturePaths(items))
        out += JPEGMetadata.summary(items.filter { picturePaths.contains($0.path) }.map(\.data), group: "\(format)-Images")
            .map { RawField(group: $0.group, name: $0.name, value: $0.value) }
        if let rels = byPath["word/_rels/settings.xml.rels"] {
            for target in attributeValues(rels, attribute: "Target") where !target.isEmpty {
                out.append(RawField(group: format, name: "TemplatePath", value: target))
            }
        }
        out += OfficeRules.fields(items).map { RawField(group: format, name: $0.name, value: $0.value) }
        return out
    }

    // MARK: - Tiny XML helpers (inspection only; never used to write)

    static func elementText(_ xml: String, tag: String, isPattern: Bool = false) -> String? {
        let escaped = isPattern ? tag : NSRegularExpression.escapedPattern(for: tag)
        guard let regex = try? NSRegularExpression(pattern: "<\(escaped)(?:\\s[^>]*)?>([\\s\\S]*?)</\(escaped)>"),
              let match = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
              let range = Range(match.range(at: 1), in: xml) else { return nil }
        return decodeEntities(String(xml[range])).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func attributeValues(_ xml: String, attribute: String) -> Set<String> {
        let escaped = NSRegularExpression.escapedPattern(for: attribute)
        guard let regex = try? NSRegularExpression(pattern: "\\s\(escaped)=\"([^\"]*)\"") else { return [] }
        var out = Set<String>()
        for match in regex.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)) {
            if let range = Range(match.range(at: 1), in: xml) {
                let value = decodeEntities(String(xml[range]))
                if !value.isEmpty { out.insert(value) }
            }
        }
        return out
    }

    private static func secondGroup(_ xml: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)).compactMap {
            Range($0.range(at: 2), in: xml).map { decodeEntities(String(xml[$0])) }
        }.filter { !$0.isEmpty }
    }

    static func count(_ text: String, pattern: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return 0 }
        return regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func customProperties(_ xml: String) -> [(String, String)] {
        guard let regex = try? NSRegularExpression(pattern: #"<property\b[^>]*\bname="([^"]*)"[^>]*>([\s\S]*?)</property>"#) else { return [] }
        var out: [(String, String)] = []
        for match in regex.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)) {
            guard let nameRange = Range(match.range(at: 1), in: xml),
                  let bodyRange = Range(match.range(at: 2), in: xml) else { continue }
            let body = String(xml[bodyRange]).replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            out.append((decodeEntities(String(xml[nameRange])), decodeEntities(body).trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return out
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return s.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
