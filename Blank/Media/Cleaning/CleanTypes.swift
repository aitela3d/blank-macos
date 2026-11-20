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
struct CleanError: Error, LocalizedError, Sendable {
    let message: String
    let details: String

    init(_ message: String, details: String = "") {
        self.message = message
        self.details = details
    }

    var errorDescription: String? { message }

    static func from(_ error: Error) -> CleanError {
        if let clean = error as? CleanError { return clean }
        if let processError = error as? ProcessError, case .cancelled = processError {
            return CleanError(L("clean.error.cancelled"))
        }
        if error is CancellationError { return CleanError(L("clean.error.cancelled")) }
        if let safe = error as? SafeWriteError, case .trashUnavailable = safe {
            return CleanError(L("clean.error.trash"), details: safe.localizedDescription)
        }
        return CleanError(L("clean.error.generic"), details: String(describing: error))
    }

    var isCancellation: Bool { message == L("clean.error.cancelled") }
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
        case skipped
        case failed
    }

    let status: Status
    let finalURL: URL?
    let message: String?
    let details: String?
    /// Short notes shown with the result (e.g. "PDF was rebuilt").
    let notes: [String]
    /// Metadata of the result, re-read right after processing.
    let remaining: FileMetadata?
    /// Where the original went in the Trash (nil when deleted or not processed).
    var trashedOriginal: URL?

    static func failed(_ error: CleanError) -> FileJobResult {
        FileJobResult(status: .failed, finalURL: nil, message: error.message, details: error.details, notes: [], remaining: nil)
    }

    static func skipped(_ message: String) -> FileJobResult {
        FileJobResult(status: .skipped, finalURL: nil, message: message, details: nil, notes: [], remaining: nil)
    }
}
