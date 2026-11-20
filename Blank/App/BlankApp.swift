import AppKit
import SwiftUI

@main
struct BlankApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Blank", id: "main") {
            RootView()
                .environment(appDelegate.model)
                .frame(minWidth: 1180, minHeight: 680)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1280, height: 820)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Files dropped on the Dock icon or opened with "Open With": text-only formats (TXT, MD, EPUB)
    /// open in the Text tab, everything else goes to the Media list.
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        let textOnly = files.filter { TextSourceFormat(url: $0) != nil && MediaFormat(url: $0) == nil }
        if let first = textOnly.first, textOnly.count == files.count {
            model.tab = .text
            model.text.load(url: first)
            return
        }
        guard !files.isEmpty else { return }
        model.tab = .media
        model.media.add(urls: files)
    }
}
