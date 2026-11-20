import Foundation

/// Reads DOCX metadata that exiftool does not report: comment and revision authors, editing-session
/// IDs (rsid), people.xml, attached template path, custom properties.
enum DocxInspector {
    struct RawField: Sendable, Equatable {
        let group: String
        let name: String
        let value: String
    }

    static func fields(_ url: URL) -> [RawField] {
        guard let items = try? ZipPackage.read(url) else { return [] }
        var byPath: [String: String] = [:]
        for item in items where !item.isDirectory && item.path.hasSuffix(".xml") || item.path.hasSuffix(".rels") {
            byPath[item.path] = String(decoding: item.data, as: UTF8.self)
        }
        var out: [RawField] = []

        // docProps/core.xml and app.xml (also read by exiftool; kept here so DOCX works on its own).
        if let core = byPath["docProps/core.xml"] {
            for (tag, name) in [("dc:creator", "Creator"), ("cp:lastModifiedBy", "LastModifiedBy"),
                                ("dcterms:created", "CreateDate"), ("dcterms:modified", "ModifyDate"),
                                ("cp:lastPrinted", "LastPrinted"), ("cp:revision", "RevisionNumber"),
                                ("dc:title", "Title"), ("dc:subject", "Subject"), ("dc:description", "Description"),
                                ("cp:keywords", "Keywords"), ("cp:category", "Category"), ("cp:contentStatus", "ContentStatus")] {
                if let value = elementText(core, tag: tag), !value.isEmpty {
                    out.append(RawField(group: "DOCX-Core", name: name, value: value))
                }
            }
        }
        if let app = byPath["docProps/app.xml"] {
            for (tag, name) in [("Application", "Application"), ("AppVersion", "AppVersion"), ("Company", "Company"),
                                ("Manager", "Manager"), ("Template", "Template"), ("TotalTime", "TotalEditTime"),
                                ("HyperlinkBase", "HyperlinkBase")] {
                if let value = elementText(app, tag: tag), !value.isEmpty {
                    out.append(RawField(group: "DOCX-App", name: name, value: value))
                }
            }
        }
        if let custom = byPath["docProps/custom.xml"] {
            for (name, value) in customProperties(custom) {
                out.append(RawField(group: "DOCX-Custom", name: name, value: value))
            }
        }
        var commentAuthors = Set<String>()
        for (path, xml) in byPath where path.hasPrefix("word/comments") {
            commentAuthors.formUnion(attributeValues(xml, attribute: "w:author"))
            commentAuthors.formUnion(attributeValues(xml, attribute: "w:initials"))
        }
        if !commentAuthors.isEmpty {
            out.append(RawField(group: "DOCX", name: "CommentAuthors", value: commentAuthors.sorted().joined(separator: ", ")))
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
            out.append(RawField(group: "DOCX", name: "RevisionAuthors", value: revisionAuthors.sorted().joined(separator: ", ")))
        }
        if revisionDates > 0 {
            out.append(RawField(group: "DOCX", name: "RevisionDates", value: "\(revisionDates)"))
        }
        if let settings = byPath["word/settings.xml"] {
            rsidCount += count(settings, pattern: #"<w:rsid "#)
        }
        if rsidCount > 0 {
            out.append(RawField(group: "DOCX", name: "EditSessionIDs", value: "\(rsidCount) rsid"))
        }
        if let people = byPath["word/people.xml"] {
            let persons = attributeValues(people, attribute: "w15:author")
                .union(attributeValues(people, attribute: "w:author"))
                .union(attributeValues(people, attribute: "w15:userId"))
            if !persons.isEmpty {
                out.append(RawField(group: "DOCX", name: "People", value: persons.sorted().joined(separator: ", ")))
            }
        }
        if let rels = byPath["word/_rels/settings.xml.rels"] {
            for target in attributeValues(rels, attribute: "Target") where !target.isEmpty {
                out.append(RawField(group: "DOCX", name: "TemplatePath", value: target))
            }
        }
        return out
    }

    // MARK: - Tiny XML helpers (inspection only; never used to write)

    static func elementText(_ xml: String, tag: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: tag)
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
