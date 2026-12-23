import Foundation

/// One place where Office programs keep personal data inside a part of the package.
/// The group `v` of `find` is the value shown to the user, `put` is what stays instead of the match.
struct OfficeRule: Sendable {
    let field: String
    let part: NSRegularExpression?
    let find: NSRegularExpression?
    let put: String
    /// Cleaned together with the field, but not worth a line of its own.
    let hidden: Bool

    init(_ field: String, in part: String, find: String, put: String, hidden: Bool = false) {
        self.field = field
        self.part = try? NSRegularExpression(pattern: part, options: .caseInsensitive)
        self.find = try? NSRegularExpression(pattern: find, options: .caseInsensitive)
        self.put = put
        self.hidden = hidden
    }

    func applies(to path: String) -> Bool {
        part?.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
    }
}

/// Where Excel and PowerPoint (and SharePoint in any Office file) keep personal data, as a table: the same rows
/// show a field, delete it and clean the whole file. The phone version takes this table too
/// (web/scripts/prepare.mjs reads the rows), so every row stays on one line in this form.
///
/// "Author", "A" and "None" are what Office itself writes when it removes personal information.
enum OfficeRules {
    static let rows: [OfficeRule] = [
        // Excel: the folder where the file was saved, the id that survives every "Save as", who opened it.
        .init("FilePath", in: #"^xl/workbook[^/]*\.xml$"#, find: #"<mc:AlternateContent\b[^>]*>\s*<mc:Choice\b[^>]*>\s*<x15ac:absPath\b[^>]*?\surl="(?<v>[^"]*)"[^>]*?(?:/>|></x15ac:absPath>)\s*</mc:Choice>\s*</mc:AlternateContent>"#, put: #""#),
        .init("FilePath", in: #"^xl/workbook[^/]*\.xml$"#, find: #"<x15ac:absPath\b[^>]*?\surl="(?<v>[^"]*)"[^>]*?(?:/>|></x15ac:absPath>)"#, put: #""#),
        .init("DocumentID", in: #"^xl/workbook[^/]*\.xml$"#, find: #"<xr:revisionPtr\b[^>]*?\sdocumentId="(?<v>[^"]*)"[^>]*?(?:/>|></xr:revisionPtr>)"#, put: #""#),
        .init("LastEditor", in: #"^xl/workbook[^/]*\.xml$"#, find: #"(<(?:\w+:)?fileSharing\b[^>]*?)\suserName="(?<v>[^"]*)""#, put: #"$1"#),
        .init("SharedUsers", in: #"^xl/workbook[^/]*\.xml$"#, find: #"(<(?:\w+:)?customWorkbookView\b[^>]*?\sname=")(?<v>[^"]*)("[^>]*?\sguid="\{)([0-9A-F]{8})"#, put: #"$1View $4$3$4"#),
        .init("SharedUsers", in: #"^xl/revisions/"#, find: #"(\suserName=")(?<v>[^"]*)(?=")"#, put: #"$1Author"#),
        .init("SharedUsers", in: #"^xl/revisions/"#, find: #"(<(?:\w+:)?userInfo\b[^>]*?\sname=")(?<v>[^"]*)(?=")"#, put: #"$1Author"#),
        .init("SharedUsers", in: #"^xl/revisions/"#, find: #"(<(?:\w+:)?rcmt\b[^>]*?\sauthor=")(?<v>[^"]*)(?=")"#, put: #"$1Author"#),
        .init("SharedUsers", in: #"^xl/revisions/"#, find: #"(\sdateTime=)"(?<v>[^"]*)""#, put: #"$1"2000-01-01T00:00:00""#, hidden: true),
        // Excel: notes and comments. "tc={…}" is not a name, it ties a note to its discussion.
        .init("CommentAuthors", in: #"^xl/(?!threadedComments/|persons/)(?:.*/)?comments?[^/]*\.xml$"#, find: #"(<(?:\w+:)?author(?:\s[^>]*)?>)(?<v>(?!tc=\{)[^<]+)(?=</)"#, put: #"$1Author"#),
        .init("CommentAuthors", in: #"^xl/persons/"#, find: #"(\sdisplayName=")(?<v>[^"]*)(?=")"#, put: #"$1Author"#),
        .init("People", in: #"^xl/persons/"#, find: #"\suserId="(?<v>[^"]*)""#, put: #""#),
        .init("People", in: #"^xl/persons/"#, find: #"\sproviderId="(?<v>[^"]*)""#, put: #""#, hidden: true),
        .init("CommentDates", in: #"^xl/threadedComments/"#, find: #"\sdT="(?<v>[^"]*)""#, put: #""#),
        // Excel: who made a scenario ("Created by … on …") and who refreshed a pivot table.
        .init("ScenarioAuthors", in: #"^xl/worksheets/[^/]+\.xml$"#, find: #"(<(?:\w+:)?scenario\b[^>]*?)\suser="(?<v>[^"]+)"([^>]*?)\scomment="[^"]*\2[^"]*""#, put: #"$1$3"#),
        .init("ScenarioAuthors", in: #"^xl/worksheets/[^/]+\.xml$"#, find: #"(<(?:\w+:)?scenario\b[^>]*?)\suser="(?<v>[^"]*)""#, put: #"$1"#),
        .init("PivotRefreshedBy", in: #"^xl/pivotCache/pivotCacheDefinition[^/]*\.xml$"#, find: #"\srefreshedBy="(?<v>[^"]*)""#, put: #""#),
        .init("PivotRefreshedBy", in: #"^xl/pivotCache/pivotCacheDefinition[^/]*\.xml$"#, find: #"\srefreshedDate(?:Iso)?="(?<v>[^"]*)""#, put: #""#, hidden: true),
        // The printer settings themselves are a part that is removed: nothing may point to it any more.
        .init("Printer", in: #"^xl/(?:worksheets|chartsheets|dialogsheets)/[^/]+\.xml$"#, find: #"(<(?:\w+:)?pageSetup\b[^>]*?)\s\w+:id="(?<v>[^"]*)""#, put: #"$1"#, hidden: true),
        .init("Printer", in: #"^word/[^/]+\.xml$"#, find: #"<w:printerSettings\b[^>]*?\s\w+:id="(?<v>[^"]*)"[^>]*?/>"#, put: #""#, hidden: true),
        // PowerPoint: notes of both kinds.
        .init("CommentAuthors", in: #"^ppt/(?:commentAuthors|authors)[^/]*\.xml$"#, find: #"(<(?:\w+:)?(?:cmAuthor|author)\b[^>]*?\sname=")(?<v>[^"]*)(?=")"#, put: #"$1Author"#),
        .init("CommentAuthors", in: #"^ppt/(?:commentAuthors|authors)[^/]*\.xml$"#, find: #"(<(?:\w+:)?(?:cmAuthor|author)\b[^>]*?\sinitials=")(?<v>[^"]*)(?=")"#, put: #"$1A"#, hidden: true),
        .init("People", in: #"^ppt/(?:commentAuthors|authors)[^/]*\.xml$"#, find: #"(\suserId=")(?<v>[^"]*)(?=")"#, put: #"$1Author"#),
        .init("People", in: #"^ppt/(?:commentAuthors|authors)[^/]*\.xml$"#, find: #"(\sproviderId=")(?<v>[^"]*)(?=")"#, put: #"$1None"#, hidden: true),
        .init("CommentDates", in: #"^ppt/comments/"#, find: #"(<(?:\w+:)?cm\b[^>]*?)\sdt="(?<v>[^"]*)""#, put: #"$1"#),
        .init("CommentDates", in: #"^ppt/comments/"#, find: #"(\s(?:created|time)=)"(?<v>[^"]*)""#, put: #"$1"2000-01-01T00:00:00.000""#),
        .init("CommentDates", in: #"^ppt/comments/"#, find: #"\stimeZoneBias="(?<v>[^"]*)""#, put: #""#, hidden: true),
        // Names of inserted pictures and videos: often a full path on the author's computer.
        .init("PictureFileNames", in: #"^(?:xl/drawings|ppt)/.*\.xml$"#, find: #"(<(?:\w+:)?cNvPr\b[^>]*?\sname=")(?<v>(?:[A-Z]:\\|\\\\|/Users/|/home/|file:)[^"]*|[^"]*\.(?:jpe?g|png|gif|tiff?|heic|webp|bmp|svg|emf|wmf|pdf|mp4|mov|m4v|avi|wmv|mp3|m4a|wav))(?=")"#, put: #"$1Picture"#),
        .init("PictureFileNames", in: #"^(?:xl/drawings|ppt)/.*\.xml$"#, find: #"(<(?:\w+:)?cNvPr\b[^>]*?\sdescr=")(?<v>(?:[A-Z]:\\|\\\\|/Users/|/home/|file:)[^"]*|[^"]*\.(?:jpe?g|png|gif|tiff?|heic|webp|bmp|svg|emf|wmf|pdf|mp4|mov|m4v|avi|wmv|mp3|m4a|wav))(?=")"#, put: #"$1"#),
        .init("PictureFileNames", in: #"^(?:xl|ppt)/.*\.vml$"#, find: #"(<v:imagedata\b[^>]*?\so:title=")(?<v>[^"]+)(?=")"#, put: #"$1"#),
        // Links to other files: Office also finds them next to the document, so the name is enough.
        .init("LinkedFiles", in: #"\.rels$"#, find: #"(<(?:\w+:)?Relationship\b(?=[^>]*/(?:image|video|audio|media|oleObject|externalLinkPath|externalLinkLongPath)")[^>]*?\sTarget=")(?<v>(?:file:|[A-Z]:|\\\\|/(?:Users|home|Volumes)/)[^"]*[\\/]([^"\\/]*))(?=")"#, put: #"$1$3"#),
        .init("LinkedFiles", in: #"^xl/externalLinks/.*\.rels$"#, find: #"(<(?:\w+:)?Relationship\b[^>]*?\sTarget=")(?<v>https://[^"/]*(?:-my\.sharepoint\.com|docs\.live\.net)/[^"]*/([^"/]*))(?=")"#, put: #"$1$3"#),
        .init("LinkedFiles", in: #"^xl/externalLinks/[^/]+\.xml$"#, find: #"\s(?:driveId|itemId)="(?<v>[^"]*)""#, put: #""#, hidden: true),
        .init("LinkedFiles", in: #"^xl/(?:connections\.xml$|queryTables/)"#, find: #"(["'=;])(?<v>(?:[A-Z]:\\|\\\\|file:|/Users/|/home/|/Volumes/)(?:[^"&;<>|]|&amp;)*[\\/]((?:[^"&;<>|\\/]|&amp;)*))"#, put: #"$1$3"#),
        // SharePoint: department, owner, approvals.
        .init("SharePointProperties", in: #"^customXml/item\d*\.xml$"#, find: #"(<(?:\w+:)?documentManagement\b[^>/]*>)(?<v>[\s\S]+?)(?=</(?:\w+:)?documentManagement>)"#, put: #"$1"#),
    ]

    /// Parts that are personal as a whole: name of the printer, who changed what and when, company label.
    static let removedParts: [OfficeRule] = [
        .init("Printer", in: #"^(?:word|xl|ppt)/(?:.*/)?printerSettings/"#, find: #""#, put: #""#),
        .init("ChangeHistory", in: #"^ppt/(?:changesInfos/|revisionInfo\.xml$)"#, find: #"\sname="(?<v>[^"]*)""#, put: #""#),
        .init("SensitivityLabel", in: #"^docMetadata/"#, find: #"\ssiteId="(?<v>[^"]*)""#, put: #""#),
    ]

    static let fieldNames = Set((rows + removedParts).map(\.field))

    // MARK: - Cleaning

    /// Rows for one part; `field` limits them to one field.
    private static func rows(for path: String, field: String?) -> [OfficeRule] {
        rows.filter { (field == nil || $0.field == field) && $0.applies(to: path) }
    }

    static func touches(_ path: String) -> Bool { rows.contains { $0.applies(to: path) } }

    static func isRemoved(_ path: String, field: String? = nil) -> Bool {
        removedParts.contains { (field == nil || $0.field == field) && $0.applies(to: path) }
    }

    /// The part without personal data. When there is nothing to change, exactly the same bytes come back.
    static func clean(_ data: Data, path: String, field: String? = nil) -> Data {
        let rows = rows(for: path, field: field)
        guard !rows.isEmpty else { return data }
        let sheet = SheetParts(data, path: path)
        guard let head = String(data: sheet.head, encoding: .utf8), let tail = String(data: sheet.tail, encoding: .utf8) else { return data }
        func apply(_ xml: String) -> String {
            guard !xml.isEmpty else { return xml }
            let named = rows.contains { $0.field == "CommentAuthors" } ? withoutNamesInNotes(xml) : xml
            return rows.reduce(named) { text, row in
                row.find?.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: row.put) ?? text
            }
        }
        let (newHead, newTail) = (apply(head), apply(tail))
        return newHead == head && newTail == tail ? data : Data(newHead.utf8) + sheet.cells + Data(newTail.utf8)
    }

    /// Excel starts the text of a note with the name of its author: "Ivan Petrov:".
    private static func withoutNamesInNotes(_ xml: String) -> String {
        guard xml.contains("commentList"), let row = rows.first(where: { $0.field == "CommentAuthors" }) else { return xml }
        return Set(values(of: row, in: xml)).reduce(xml) { text, name in
            OfficeCleaner.replace(text, #"(<(?:\w+:)?text>(?:\s|<(?!(?:\w+:)?t[\s>/])[^>]*>)*<(?:\w+:)?t(?:\s[^>]*)?>)"#
                + NSRegularExpression.escapedPattern(for: name) + "(?=:)", with: "$1Author")
        }
    }

    // MARK: - Reading

    /// What Office writes instead of removed data: not information.
    private static func isNeutral(_ value: String) -> Bool {
        value.isEmpty || ["Author", "A", "None"].contains(value) || value.hasPrefix("2000-01-01T00:00:00")
            || value.range(of: #"^View [0-9A-Fa-f]{8}$"#, options: .regularExpression) != nil
    }

    private static func values(of row: OfficeRule, in xml: String) -> [String] {
        (row.find?.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)) ?? []).compactMap { match in
            Range(match.range(withName: "v"), in: xml).map { String(xml[$0]) }
        }.filter { !isNeutral($0) }
    }

    /// Fields of the whole package, one line per name.
    static func fields(_ items: [ZipItem]) -> [(name: String, value: String)] {
        var found: [String: [String]] = [:]
        func add(_ field: String, _ values: [String]) {
            for value in values {
                let text = OfficeInspector.decodeEntities(OfficeCleaner.replace(value, #"(?:\s|<[^>]*>)+"#, with: " "))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty, !(found[field] ?? []).contains(text) { found[field, default: []].append(text) }
            }
        }
        for item in items where !item.isDirectory {
            for row in removedParts where row.applies(to: item.path) {
                let name = item.path.hasSuffix(".bin") ? printerName(item.data).map { [$0] } : values(of: row, in: String(decoding: item.data, as: UTF8.self))
                add(row.field, name.flatMap { $0.isEmpty ? nil : $0 } ?? [(item.path as NSString).lastPathComponent])
            }
            let rows = rows(for: item.path, field: nil).filter { !$0.hidden }
            guard !rows.isEmpty else { continue }
            let sheet = SheetParts(item.data, path: item.path)
            let xml = String(decoding: sheet.head, as: UTF8.self) + String(decoding: sheet.tail, as: UTF8.self)
            for row in rows { add(row.field, values(of: row, in: xml)) }
        }
        var seen = Set<String>()
        return (rows + removedParts).map(\.field).filter { seen.insert($0).inserted }.compactMap { name in
            guard let list = found[name] else { return nil }
            return (name, list.prefix(10).joined(separator: "; ") + (list.count > 10 ? "; +\(list.count - 10)" : ""))
        }
    }

    /// Windows printer settings start with the name of the printer (32 UTF-16 characters); macOS stores a property list.
    private static func printerName(_ data: Data) -> String? {
        if data.starts(with: Data("<?xml".utf8)) { return "macOS" }
        let units = stride(from: 0, to: min(64, data.count - 1), by: 2).map { offset in
            UInt16(data[data.startIndex + offset]) | UInt16(data[data.startIndex + offset + 1]) << 8
        }
        let name = String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
        return name.isEmpty || name.unicodeScalars.contains { $0.value < 32 || $0.value == 0xFFFD } ? nil : name
    }
}

/// A sheet in three pieces. The cells are never changed, and not even decoded: there can be hundreds of megabytes
/// of them. Every other part is all "head".
struct SheetParts {
    let head: Data
    let cells: Data
    let tail: Data

    init(_ data: Data, path: String) {
        let marker = Data("sheetData".utf8)
        guard path.hasPrefix("xl/worksheets/"), path.hasSuffix(".xml"),
              let first = data.range(of: marker), let last = data.range(of: marker, options: .backwards),
              let start = data[..<first.lowerBound].lastIndex(of: UInt8(ascii: "<")),
              let end = data[last.upperBound...].firstIndex(of: UInt8(ascii: ">")) else {
            (head, cells, tail) = (data, Data(), Data())
            return
        }
        (head, cells, tail) = (Data(data[..<start]), Data(data[start...end]), Data(data[(end + 1)...]))
    }
}
