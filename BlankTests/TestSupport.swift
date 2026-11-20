import Foundation
import XCTest

/// Shared helpers for tests.
enum TestSupport {
    /// Repository root (tests read sources and fixtures from the checkout).
    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// Fresh empty temporary directory, removed by the caller's teardown.
    static func makeTempDirectory(_ name: String = "BlankTests") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(name, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
