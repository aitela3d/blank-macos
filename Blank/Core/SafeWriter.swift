import Foundation
import os

enum SafeWriteError: Error, LocalizedError {
    case cannotCreateWorkArea(String)
    case cannotCopy(String)
    case trashUnavailable(String)
    case commitFailed(String)

    var errorDescription: String? {
        switch self {
        case let .cannotCreateWorkArea(reason): "Cannot create a temporary folder: \(reason)"
        case let .cannotCopy(reason): "Cannot copy the file: \(reason)"
        case let .trashUnavailable(reason): "Cannot move the original to the Trash: \(reason)"
        case let .commitFailed(reason): "Cannot save the result: \(reason)"
        }
    }
}

/// A private temporary folder on the same volume as the original, so the final move is an
/// atomic rename. Always call `cleanup()`.
final class WorkArea: Sendable {
    let directory: URL

    init(for original: URL) throws {
        let fm = FileManager.default
        if let dir = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: original, create: true) {
            directory = dir
        } else {
            // Volumes without a replacement directory (e.g. some external drives): hidden folder next to the file.
            let dir = original.deletingLastPathComponent()
                .appendingPathComponent(".blank-work-\(UUID().uuidString)", isDirectory: true)
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            } catch {
                throw SafeWriteError.cannotCreateWorkArea(error.localizedDescription)
            }
            directory = dir
        }
    }

    func url(_ name: String) -> URL {
        directory.appendingPathComponent(name)
    }

    /// Copies the original into the work area (APFS clone when possible).
    func copyOriginal(_ original: URL, as name: String) throws -> URL {
        let target = url(name)
        do {
            try FileManager.default.copyItem(at: original, to: target)
        } catch {
            throw SafeWriteError.cannotCopy(error.localizedDescription)
        }
        return target
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Random 8-character names [a-z0-9], unique within the folder (case-insensitive) and across
/// files being processed right now.
enum RandomName {
    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
    private static let reserved = OSAllocatedUnfairLock(initialState: Set<String>())

    static func make(length: Int = 8) -> String {
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &generator)] })
    }

    /// Reserves a free "xxxxxxxx.ext" in `directory`. Call `release` after the file is in place.
    static func reserve(in directory: URL, extension ext: String) -> String {
        let lowerExt = ext.lowercased()
        let existing = Set(((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).map { $0.lowercased() })
        while true {
            let candidate = lowerExt.isEmpty ? make() : "\(make()).\(lowerExt)"
            let key = directory.appendingPathComponent(candidate).path.lowercased()
            let free = reserved.withLock { set -> Bool in
                guard !existing.contains(candidate), !set.contains(key) else { return false }
                set.insert(key)
                return true
            }
            if free { return candidate }
        }
    }

    static func release(_ name: String, in directory: URL) {
        let key = directory.appendingPathComponent(name).path.lowercased()
        _ = reserved.withLock { $0.remove(key) }
    }
}

/// Final, careful replacement of the original file.
enum SafeWriter {
    struct CommitResult: Sendable {
        let finalURL: URL
        /// Where the original went in the Trash (nil when deleted).
        let trashedOriginal: URL?
        /// Non-fatal problems (e.g. the original could not be deleted after a rename).
        let warnings: [String]
    }

    /// Replaces `original` with `processed` (which must be on the same volume).
    /// - trash: original → Trash first, then the result moves into place; on failure the original
    ///   is put back from the Trash.
    /// - delete: atomic `replaceItemAt` (or move + delete when renaming).
    static func commit(original: URL, processed: URL, handling: OriginalHandling, newName: String?) throws -> CommitResult {
        let fm = FileManager.default
        let directory = original.deletingLastPathComponent()
        let target = newName.map { directory.appendingPathComponent($0) } ?? original

        switch handling {
        case .trash:
            var trashed: NSURL?
            do {
                try fm.trashItem(at: original, resultingItemURL: &trashed)
            } catch {
                throw SafeWriteError.trashUnavailable(error.localizedDescription)
            }
            do {
                try fm.moveItem(at: processed, to: target)
            } catch {
                // Put the original back where it was.
                if let trashedURL = trashed as URL? {
                    try? fm.moveItem(at: trashedURL, to: original)
                }
                throw SafeWriteError.commitFailed(error.localizedDescription)
            }
            return CommitResult(finalURL: target, trashedOriginal: trashed as URL?, warnings: [])

        case .delete:
            if newName == nil {
                do {
                    _ = try fm.replaceItemAt(original, withItemAt: processed, backupItemName: nil, options: [.usingNewMetadataOnly])
                } catch {
                    throw SafeWriteError.commitFailed(error.localizedDescription)
                }
                return CommitResult(finalURL: original, trashedOriginal: nil, warnings: [])
            }
            do {
                try fm.moveItem(at: processed, to: target)
            } catch {
                throw SafeWriteError.commitFailed(error.localizedDescription)
            }
            var warnings: [String] = []
            do {
                try fm.removeItem(at: original)
            } catch {
                warnings.append("The original could not be deleted: \(error.localizedDescription)")
            }
            return CommitResult(finalURL: target, trashedOriginal: nil, warnings: warnings)
        }
    }

    /// Sets Finder creation and modification dates to now.
    static func resetDates(_ url: URL) throws {
        let now = Date()
        try FileManager.default.setAttributes([.creationDate: now, .modificationDate: now], ofItemAtPath: url.path)
    }

    static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}
