import Foundation
import os

/// Locations in ~/Library/Application Support/Blank.
enum AppPaths {
    private static let override = OSAllocatedUnfairLock<URL?>(initialState: nil)

    /// Tests point the app at a temporary folder.
    static func setRootOverride(_ url: URL?) {
        override.withLock { $0 = url }
    }

    static var root: URL {
        if let custom = override.withLock({ $0 }) { return ensure(custom) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return ensure(base.appendingPathComponent("Blank", isDirectory: true))
    }

    static var jobs: URL { ensure(root.appendingPathComponent("Jobs", isDirectory: true)) }
    static var history: URL { ensure(root.appendingPathComponent("History", isDirectory: true)) }

    @discardableResult
    static func ensure(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Writes JSON atomically (temp file + rename).
    static func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    static func readJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }
}
