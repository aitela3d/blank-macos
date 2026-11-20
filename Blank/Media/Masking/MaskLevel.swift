import Foundation

/// Masking strength. All parameters are randomized within the level's ranges.
enum MaskLevel: String, CaseIterable, Identifiable, Sendable, Codable {
    case soft
    case medium
    case hard

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .soft: "mask.level.soft"
        case .medium: "mask.level.medium"
        case .hard: "mask.level.hard"
        }
    }
}
