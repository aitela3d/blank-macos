import Darwin
import Foundation

/// One extended attribute of a file, decoded for display.
struct XAttrEntry: Sendable, Identifiable, Hashable {
    let name: String
    /// The decoded value; nil when it is binary (only its size is shown).
    let text: String?
    let size: Int
    /// Attributes macOS protects and does not let apps remove (e.g. com.apple.provenance).
    let isSystemProtected: Bool
    /// Carries personal/source information (download origin, tags, comments).
    let isInformative: Bool

    var id: String { name }
    var displayName: String { FieldDictionary.shared.knownName(name, language: Localizer.shared.language) ?? name }
    var display: String { text ?? Localized.size(Int64(size)) }
}

/// Extended attributes through the Darwin API (never via /usr/bin/xattr, which is a Python script).
enum XAttr {
    /// Names macOS manages itself; removal is refused or immediately re-added.
    static let protectedNames: Set<String> = ["com.apple.provenance", "com.apple.macl", "com.apple.rootless"]

    /// Attributes that reveal where a file came from or what the user wrote about it.
    static let informativeNames: Set<String> = [
        "com.apple.quarantine",
        "com.apple.metadata:kMDItemWhereFroms",
        "com.apple.metadata:kMDItemDownloadedDate",
        "com.apple.metadata:_kMDItemUserTags",
        "com.apple.metadata:kMDItemFinderComment",
        "com.apple.metadata:kMDItemCreator",
        "com.apple.metadata:kMDItemAuthors",
        "com.apple.TextEncoding",
    ]

    static func names(_ url: URL) -> [String] {
        url.withUnsafeFileSystemRepresentation { path -> [String] in
            guard let path else { return [] }
            let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
            guard size > 0 else { return [] }
            var buffer = [CChar](repeating: 0, count: size)
            let read = listxattr(path, &buffer, size, XATTR_NOFOLLOW)
            guard read > 0 else { return [] }
            return buffer[0..<read]
                .split(separator: 0)
                .map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
        }
    }

    static func value(_ name: String, of url: URL) -> Data? {
        url.withUnsafeFileSystemRepresentation { path -> Data? in
            guard let path else { return nil }
            let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard size >= 0 else { return nil }
            if size == 0 { return Data() }
            var data = Data(count: size)
            let read = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
            guard read >= 0 else { return nil }
            return data.prefix(read)
        }
    }

    @discardableResult
    static func remove(_ name: String, from url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return removexattr(path, name, XATTR_NOFOLLOW) == 0
        }
    }

    static func set(_ name: String, value: Data, on url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return value.withUnsafeBytes { setxattr(path, name, $0.baseAddress, value.count, 0, XATTR_NOFOLLOW) } == 0
        }
    }

    /// Removes every attribute it can. Returns the names that remained afterwards.
    @discardableResult
    static func removeAll(from url: URL) -> [String] {
        for name in names(url) {
            remove(name, from: url)
        }
        return names(url)
    }

    static func entries(_ url: URL) -> [XAttrEntry] {
        names(url).sorted().map { name in
            let data = value(name, of: url) ?? Data()
            return XAttrEntry(
                name: name,
                text: describe(name: name, data: data),
                size: data.count,
                isSystemProtected: protectedNames.contains(name),
                isInformative: informativeNames.contains(name) || name.hasPrefix("com.apple.metadata:kMDItem")
            )
        }
    }

    /// Human-readable value: quarantine fields, binary plists (URLs, dates, tags) or text; nil for other data.
    static func describe(name: String, data: Data) -> String? {
        if name == "com.apple.quarantine", let text = String(data: data, encoding: .utf8) {
            // flags;hex-timestamp;agent;uuid
            let parts = text.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
            var out: [String] = []
            if parts.count > 1, let seconds = UInt64(parts[1], radix: 16) {
                out.append(formatDate(Date(timeIntervalSince1970: TimeInterval(seconds))))
            }
            if parts.count > 2, !parts[2].isEmpty { out.append(parts[2]) }
            return out.isEmpty ? text : out.joined(separator: " · ")
        }
        if name == "com.apple.lastuseddate#PS", data.count >= 8 {
            // struct timespec: little-endian seconds first.
            let seconds = data.prefix(8).enumerated().reduce(Int64(0)) { $0 | (Int64($1.element) << (8 * Int64($1.offset))) }
            return formatDate(Date(timeIntervalSince1970: TimeInterval(seconds)))
        }
        if data.starts(with: Data("bplist".utf8)),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) {
            return describePlist(plist)
        }
        if !data.isEmpty, data.count <= 4096, let text = String(data: data, encoding: .utf8),
           text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) || $0 == "\n" || $0 == "\t" }) {
            return text.trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
        }
        return nil
    }

    private static func describePlist(_ value: Any) -> String {
        switch value {
        case let array as [Any]:
            return array.map(describePlist).filter { !$0.isEmpty }.joined(separator: ", ")
        case let date as Date:
            return formatDate(date)
        case let string as String:
            // Finder tags are stored as "Name\n<color index>".
            return string.split(separator: "\n").first.map(String.init) ?? string
        case let number as NSNumber:
            return number.stringValue
        case let data as Data:
            return Localized.size(Int64(data.count))
        default:
            return String(describing: value)
        }
    }

    private static func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }
}
