import Foundation

/// Links between the parts of an Office package (".rels" files and "[Content_Types].xml").
/// Word, Excel and PowerPoint refuse to open a file where a link leads nowhere.
enum OfficeLinks {
    struct Link {
        let id: String
        let type: String
        let target: String
        let isExternal: Bool
        let xml: String
    }

    static let contentTypes = "[Content_Types].xml"
    private static let linkPattern = #"<(?:\w+:)?Relationship\b[^>]*?(?:/>|>\s*</(?:\w+:)?Relationship>)"#
    private static let overridePattern = #"<(?:\w+:)?Override\b[^>]*?(?:/>|>\s*</(?:\w+:)?Override>)"#

    static func links(_ xml: String) -> [Link] {
        matches(linkPattern, in: xml).map { element in
            Link(id: attribute("Id", element), type: attribute("Type", element), target: attribute("Target", element),
                 isExternal: attribute("TargetMode", element) == "External", xml: element)
        }
    }

    /// Full path of a link's target: "xl/worksheets/_rels/sheet1.xml.rels" + "../media/a.png" → "xl/media/a.png".
    static func resolve(_ target: String, from relsPath: String) -> String {
        let path = String(target.prefix { $0 != "#" })
        var folders = path.hasPrefix("/") ? [] : relsPath.components(separatedBy: "/").dropLast(2).map(\.self)
        for piece in (path.removingPercentEncoding ?? path).components(separatedBy: "/") where !piece.isEmpty && piece != "." {
            if piece == ".." { _ = folders.popLast() } else { folders.append(piece) }
        }
        return folders.joined(separator: "/")
    }

    /// "xl/workbook.xml" → "xl/_rels/workbook.xml.rels"
    static func relsPath(of part: String) -> String {
        let path = part as NSString
        let folder = path.deletingLastPathComponent
        return (folder.isEmpty ? "" : folder + "/") + "_rels/" + path.lastPathComponent + ".rels"
    }

    /// Removes parts together with everything that points to them.
    static func remove(_ parts: Set<String>, from items: inout [ZipItem]) {
        guard !parts.isEmpty else { return }
        let gone = Set(parts.map { $0.lowercased() })
        let theirLinks = Set(parts.map { relsPath(of: $0).lowercased() })
        items.removeAll { gone.contains($0.path.lowercased()) || theirLinks.contains($0.path.lowercased()) }
        for index in items.indices where !items[index].isDirectory {
            let path = items[index].path
            guard path.hasSuffix(".rels") || path == contentTypes, let xml = String(data: items[index].data, encoding: .utf8) else { continue }
            var out = xml
            if path == contentTypes {
                for element in matches(overridePattern, in: xml) where gone.contains(resolve(attribute("PartName", element), from: "").lowercased()) {
                    out = out.replacingOccurrences(of: element, with: "")
                }
            } else {
                for link in links(xml) where !link.isExternal && gone.contains(resolve(link.target, from: path).lowercased()) {
                    out = out.replacingOccurrences(of: link.xml, with: "")
                }
            }
            if out != xml { items[index].data = Data(out.utf8) }
        }
    }

    /// Everything that points to nothing, in words for the technical details. Empty for a healthy package.
    static func broken(_ items: [ZipItem]) -> Set<String> {
        let files = items.filter { !$0.isDirectory }
        let paths = Set(files.map { $0.path.lowercased() })
        var out = Set<String>()
        var ids: [String: Set<String>] = [:]
        for file in files where file.path.hasSuffix(".rels") {
            let list = links(String(decoding: file.data, as: UTF8.self))
            ids[file.path.lowercased()] = Set(list.map(\.id))
            for link in list where !link.isExternal && !link.target.hasPrefix("#") {
                if !paths.contains(resolve(link.target, from: file.path).lowercased()) { out.insert("\(file.path) → \(link.target)") }
            }
        }
        if let types = files.first(where: { $0.path == contentTypes }).map({ String(decoding: $0.data, as: UTF8.self) }) {
            let overrides = Set(matches(overridePattern, in: types).map { resolve(attribute("PartName", $0), from: "").lowercased() })
            for part in overrides.subtracting(paths) { out.insert("\(contentTypes) → \(part)") }
            let extensions = Set(matches(#"<(?:\w+:)?Default\b[^>]*>"#, in: types).map { attribute("Extension", $0).lowercased() })
            for file in files where file.path != contentTypes && !overrides.contains(file.path.lowercased())
                && !extensions.contains(file.path.split(separator: ".").last?.lowercased() ?? "") {
                out.insert("\(file.path): no content type")
            }
        }
        for file in files where file.path.hasSuffix(".xml") && file.path != contentTypes {
            let sheet = SheetParts(file.data, path: file.path)
            let data = sheet.head + sheet.tail
            guard data.range(of: Data("/relationships\"".utf8)) != nil else { continue }
            let xml = String(decoding: data, as: UTF8.self)
            let known = ids[relsPath(of: file.path).lowercased()] ?? []
            for prefix in Set(groups(#"xmlns:(\w+)="[^"]*officeDocument[^"]*/relationships""#, in: xml)) {
                for id in groups("\\s\(prefix):\\w+=\"([^\"]+)\"", in: xml) where !known.contains(id) { out.insert("\(file.path): \(id)") }
            }
        }
        return out
    }

    // MARK: - Helpers

    static func attribute(_ name: String, _ element: String) -> String {
        OfficeInspector.decodeEntities(groups("\\s\(name)=\"([^\"]*)\"", in: element).first ?? "")
    }

    private static func matches(_ pattern: String, in xml: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)).compactMap { Range($0.range, in: xml).map { String(xml[$0]) } }
    }

    private static func groups(_ pattern: String, in xml: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)).compactMap { Range($0.range(at: 1), in: xml).map { String(xml[$0]) } }
    }
}
