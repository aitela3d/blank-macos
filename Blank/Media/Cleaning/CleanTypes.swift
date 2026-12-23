import Foundation

/// What to remove.
enum CleanPreset: String, Sendable, CaseIterable {
    /// Remove all metadata that carries information.
    case boom
    /// Remove only GPS / location data.
    case gpsOnly
    /// Remove GPS and secondary data; keep capture date, camera/device and what display needs.
    case keepEssentials
}

/// A user-facing error for one file: plain message + technical details.
struct CleanError: Error, LocalizedError, PhrasedError, Sendable {
    let phrase: Phrase
    let details: String

    init(_ phrase: Phrase, details: String = "") {
        self.phrase = phrase
        self.details = details
    }

    var message: String { phrase.text }
    var errorDescription: String? { message }

    static func from(_ error: Error) -> CleanError {
        if let clean = error as? CleanError { return clean }
        if let processError = error as? ProcessError, case .cancelled = processError {
            return CleanError(Phrase("clean.error.cancelled"))
        }
        if error is CancellationError { return CleanError(Phrase("clean.error.cancelled")) }
        if let safe = error as? SafeWriteError, case .trashUnavailable = safe {
            return CleanError(Phrase("clean.error.trash"), details: safe.localizedDescription)
        }
        if let safe = error as? SafeWriteError, case let .originalLeftInTrash(path, reason) = safe {
            return CleanError(Phrase("clean.error.putback", (path as NSString).lastPathComponent), details: "\(path)\n\(reason)")
        }
        return CleanError(Phrase("clean.error.generic"), details: String(describing: error))
    }

    var isCancellation: Bool { phrase.key == "clean.error.cancelled" }
    var isFullDisk: Bool { phrase.key == "convert.error.space" }
}

/// Options for one run over many files.
struct CleanOptions: Sendable {
    var preset: CleanPreset
    var handling: OriginalHandling
    var rename: Bool
    /// Masking before cleaning (stage 6); nil = no masking.
    var mask: MaskRequest?
}

/// Result for one file.
struct FileJobResult: Sendable {
    enum Status: Sendable {
        case done
        /// A new file was made, the original was not touched.
        case converted
        case skipped
        case failed
    }

    let status: Status
    let finalURL: URL?
    let phrase: Phrase?
    let details: String?
    /// Short notes shown with the result (e.g. "PDF was rebuilt").
    let notes: [Phrase]
    /// Metadata of the result, re-read right after processing.
    let remaining: FileMetadata?
    /// Where the original went in the Trash (nil when deleted or not processed).
    var trashedOriginal: URL?

    var message: String? { phrase?.text }
    var isCancelled: Bool { status == .failed && phrase?.key == "clean.error.cancelled" }

    static func converted(to url: URL, notes: [Phrase]) -> FileJobResult {
        FileJobResult(status: .converted, finalURL: url, phrase: nil, details: nil, notes: notes, remaining: nil)
    }

    static func failed(_ error: CleanError) -> FileJobResult {
        FileJobResult(status: .failed, finalURL: nil, phrase: error.phrase, details: error.details, notes: [], remaining: nil)
    }

    static func skipped(_ phrase: Phrase) -> FileJobResult {
        FileJobResult(status: .skipped, finalURL: nil, phrase: phrase, details: nil, notes: [], remaining: nil)
    }
}
