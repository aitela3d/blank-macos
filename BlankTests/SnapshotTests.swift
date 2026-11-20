import AppKit
import SwiftUI
import XCTest
@testable import Blank

/// Renders every screen offscreen (smoke test for crashes) and saves PNGs to build/snapshots
/// so the layout can be inspected without launching the app.
@MainActor
final class SnapshotTests: XCTestCase {
    func testRenderAllScreens() throws {
        let outDir = TestSupport.repoRoot.appendingPathComponent("build/snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BlankSnapshotTests"))
        defaults.removePersistentDomain(forName: "BlankSnapshotTests")
        for tab in SidebarTab.allCases {
            let model = AppModel(settings: SettingsStore(defaults: defaults))
            model.tab = tab
            let view = RootView()
                .environment(model)
                .frame(width: 1240, height: 800)
                .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage, "render failed for \(tab)")
            let rep = NSBitmapImageRep(cgImage: image)
            let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try data.write(to: outDir.appendingPathComponent("\(tab.rawValue).png"))
        }
    }
}
