import Darwin
import Foundation
import os

enum SafeWriteError: Error, LocalizedError {
    case cannotCreateWorkArea(String)
    case cannotCopy(String)
    case trashUnavailable(String)
    case commitFailed(String)
    /// Saving failed and the original could not be moved back: it is safe in the Trash.
    case originalLeftInTrash(path: String, reason: String)

    var errorDescription: String? {
        switch self {
        case let .cannotCreateWorkArea(reason): "Cannot create a temporary folder: \(reason)"
        case let .cannotCopy(reason): "Cannot copy the file: \(reason)"
        case let .trashUnavailable(reason): "Cannot move the original to the Trash: \(reason)"
        case let .commitFailed(reason): "Cannot save the result: \(reason)"
        case let .originalLeftInTrash(path, reason): "Cannot save the result: \(reason). The original is in the Trash: \(path)"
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

    /// For new files that will be saved in `folder`.
    init(savingIn folder: URL) throws {
        let fm = FileManager.default
        if let dir = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true) {
            directory = dir
            return
        }
        let dir = folder.appendingPathComponent(".blank-work-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        } catch {
            throw SafeWriteError.cannotCreateWorkArea(error.localizedDescription)
        }
        directory = dir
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
        let warnings: [Phrase]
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
                    do {
                        try fm.moveItem(at: trashedURL, to: original)
                    } catch let second {
                        throw SafeWriteError.originalLeftInTrash(path: trashedURL.path,
                                                                 reason: "\(error.localizedDescription) \(second.localizedDescription)")
                    }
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
            var warnings: [Phrase] = []
            do {
                try fm.removeItem(at: original)
            } catch {
                warnings.append(Phrase("clean.note.original.stays", original.lastPathComponent, tail: error.localizedDescription))
            }
            return CommitResult(finalURL: target, trashedOriginal: nil, warnings: warnings)
        }
    }

    /// Saves a new file as "name.ext" in `folder`, or "name 2.ext", "name 3.ext"… when the name is taken.
    /// Never replaces an existing file: moving fails when the target exists.
    static func place(_ processed: URL, in folder: URL, name: String, extension ext: String) throws -> URL {
        for number in 1...10_000 {
            let target = folder.appendingPathComponent(number == 1 ? "\(name).\(ext)" : "\(name) \(number).\(ext)")
            // One file at a time: two files with the same new name must not both find it free.
            if try placing.withLock({ _ in try moveIfFree(processed, to: target) }) { return target }
        }
        throw SafeWriteError.commitFailed("no free name for \(name).\(ext)")
    }

    private static let placing = OSAllocatedUnfairLock(initialState: ())

    /// False when `target` already exists. (`moveItem` alone looks first and moves later, so a file that
    /// appears in between would be overwritten; the system call does both at once.)
    private static func moveIfFree(_ source: URL, to target: URL) throws -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) { return false }
        if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return true }
        switch errno {
        case EEXIST: return false
        case ENOTSUP, EINVAL, EXDEV:
            // Some external and network drives do not know this call.
            do {
                try fm.moveItem(at: source, to: target)
                return true
            } catch {
                throw SafeWriteError.commitFailed(error.localizedDescription)
            }
        default: throw SafeWriteError.commitFailed(String(cString: strerror(errno)))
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
