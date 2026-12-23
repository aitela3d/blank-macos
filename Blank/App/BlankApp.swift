import AppKit
import SwiftUI

@main
struct BlankApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Blank", id: "main") {
            RootView()
                .environment(appDelegate.model)
                .frame(minWidth: 1240, minHeight: 680)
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

    /// The window was closed while files were being processed: quit when they are done.
    private var quitsWhenDone = false

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        guard model.media.isProcessing else { return true }
        quitsWhenDone = true
        model.media.onRunFinished = { [weak self] in self?.quitIfWindowClosed() }
        return false
    }

    private func quitIfWindowClosed() {
        guard quitsWhenDone else { return }
        quitsWhenDone = false
        let hasWindow = NSApp.windows.contains { ($0.isVisible && $0.canBecomeMain) || $0.isMiniaturized }
        if !hasWindow, !NSApp.isHidden { NSApp.terminate(nil) }
    }

    /// Never quits in the middle of a file: asks, then stops and waits for the files in progress.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.media.isProcessing else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = L("quit.title")
        alert.informativeText = L("quit.message")
        alert.addButton(withTitle: L("quit.continue"))
        alert.addButton(withTitle: L("quit.stop"))
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        guard model.media.isProcessing else { return .terminateNow }
        // Quits a moment later by itself. (.terminateLater would block the main queue that the files in
        // progress need to finish, and the app could hang.)
        Task {
            await model.media.stopAndWait()
            NSApp.terminate(nil)
        }
        return .terminateCancel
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
