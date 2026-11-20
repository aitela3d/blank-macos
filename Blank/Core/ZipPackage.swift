import Foundation
import ZIPFoundation

/// One entry of a ZIP-based document (DOCX, EPUB).
struct ZipItem: Sendable {
    var path: String
    var data: Data
    var isDirectory: Bool
    /// Stored without compression (required for the EPUB "mimetype" entry).
    var stored: Bool = false
}

enum ZipPackageError: Error, LocalizedError {
    case unreadable(String)
    case tooLarge
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case let .unreadable(reason): "ZIP container cannot be read: \(reason)"
        case .tooLarge: "ZIP container is too large to unpack safely"
        case let .writeFailed(reason): "ZIP container cannot be written: \(reason)"
        }
    }
}

/// Small, safe wrapper over ZIPFoundation: whole-package read/write with order preserved,
/// zip-bomb limits and a fixed entry timestamp (so saved files do not leak edit times).
enum ZipPackage {
    static let maxTotalUncompressed: Int64 = 1_500_000_000
    /// DOS epoch: entry timestamps carry no information.
    static let neutralDate: Date = {
        var components = DateComponents()
        components.year = 1980
        components.month = 1
        components.day = 1
        components.hour = 0
        components.timeZone = TimeZone(identifier: "UTC")
        return Calendar(identifier: .gregorian).date(from: components) ?? Date(timeIntervalSince1970: 315_532_800)
    }()

    static func read(_ url: URL) throws -> [ZipItem] {
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw ZipPackageError.unreadable(error.localizedDescription)
        }
        var total: Int64 = 0
        var items: [ZipItem] = []
        for entry in archive {
            total += Int64(entry.uncompressedSize)
            guard total <= maxTotalUncompressed else { throw ZipPackageError.tooLarge }
            switch entry.type {
            case .directory:
                items.append(ZipItem(path: entry.path, data: Data(), isDirectory: true))
            case .file:
                var data = Data()
                do {
                    _ = try archive.extract(entry, skipCRC32: false) { chunk in data.append(chunk) }
                } catch {
                    throw ZipPackageError.unreadable("\(entry.path): \(error.localizedDescription)")
                }
                let stored = !entry.isCompressed
                items.append(ZipItem(path: entry.path, data: data, isDirectory: false, stored: stored))
            case .symlink:
                continue // never follow or recreate symlinks
            }
        }
        return items
    }

    /// Reads one entry (nil when missing).
    static func readEntry(_ url: URL, path: String) throws -> Data? {
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw ZipPackageError.unreadable(error.localizedDescription)
        }
        guard let entry = archive[path] else { return nil }
        guard Int64(entry.uncompressedSize) <= maxTotalUncompressed else { throw ZipPackageError.tooLarge }
        var data = Data()
        do {
            _ = try archive.extract(entry) { chunk in data.append(chunk) }
        } catch {
            throw ZipPackageError.unreadable(error.localizedDescription)
        }
        return data
    }

    static func write(_ items: [ZipItem], to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .create)
        } catch {
            throw ZipPackageError.writeFailed(error.localizedDescription)
        }
        do {
            for item in items {
                if item.isDirectory {
                    try archive.addEntry(with: item.path, type: .directory, uncompressedSize: Int64(0),
                                         modificationDate: neutralDate, provider: { _, _ in Data() })
                    continue
                }
                let data = item.data
                try archive.addEntry(
                    with: item.path,
                    type: .file,
                    uncompressedSize: Int64(data.count),
                    modificationDate: neutralDate,
                    compressionMethod: item.stored ? .none : .deflate,
                    provider: { position, size in
                        let start = Int(position)
                        let end = min(start + size, data.count)
                        return start < end ? data.subdata(in: start..<end) : Data()
                    }
                )
            }
        } catch {
            throw ZipPackageError.writeFailed(error.localizedDescription)
        }
    }
}
