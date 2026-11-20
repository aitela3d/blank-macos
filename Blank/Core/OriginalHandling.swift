import Foundation

/// What happens to the original file after a successful operation.
enum OriginalHandling: String, CaseIterable, Identifiable, Sendable {
    /// Move the original to the Trash (default, recoverable).
    case trash
    /// Delete the original immediately (atomic replace, no backup).
    case delete

    var id: String { rawValue }
}
