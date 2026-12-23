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

    /// The Media screen with files, drawn by a real (offscreen) window: lists do not show in ImageRenderer.
    func testRenderMediaWithFiles() async throws {
        let outDir = TestSupport.repoRoot.appendingPathComponent("build/snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let dir = try TestSupport.makeTempDirectory("BlankSnapshotFiles")
        defer { try? FileManager.default.removeItem(at: dir) }
        for i in 1...4 { try FixtureFactory.makeJPEG(at: dir.appendingPathComponent("Снимок \(i).jpg"), width: 320, height: 240) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BlankSnapshotTests"))
        defaults.removePersistentDomain(forName: "BlankSnapshotTests")
        let model = AppModel(settings: SettingsStore(defaults: defaults))
        await model.tools.runCheck()
        model.media.add(urls: [dir])
        let deadline = Date().addingTimeInterval(30)
        while model.media.items.count < 4 || model.media.items.contains(where: \.isLoading), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(model.media.items.count, 4)
        for (name, selected) in [("media-all", 0), ("media-one", 1)] {
            model.media.selection = Set(model.media.items.prefix(selected).map(\.id))
            try await render(RootView().environment(model).frame(width: 1240, height: 800), size: NSSize(width: 1240, height: 800),
                             to: outDir.appendingPathComponent("\(name).png"))
        }
        // The "Convert" window for photos only and for everything at once, then the result.
        model.media.selection = []
        try await render(ConvertSheet().environment(model), size: NSSize(width: 520, height: 330), to: outDir.appendingPathComponent("convert-photos.png"))
        try await FixtureFactory.makeVideo(at: dir.appendingPathComponent("Ролик.mp4"), format: .mp4)
        try await FixtureFactory.makeAudio(at: dir.appendingPathComponent("Песня.wav"), format: .wav)
        try FixtureFactory.makeDocx(at: dir.appendingPathComponent("Договор.docx"))
        model.media.add(urls: [dir])
        while model.media.items.count < 7 || model.media.items.contains(where: \.isLoading), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(model.media.items.count, 7)
        try await render(ConvertSheet().environment(model), size: NSSize(width: 520, height: 470), to: outDir.appendingPathComponent("convert-all.png"))
        model.media.convert(ConvertRequest(photo: .webp, video: .mkv))
        while model.media.isProcessing, Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
        model.media.selection = Set(model.media.items.filter { $0.format == .mp4 }.map(\.id))
        try await render(RootView().environment(model).frame(width: 1240, height: 800), size: NSSize(width: 1240, height: 800),
                         to: outDir.appendingPathComponent("convert-done.png"))
    }

    /// Every screen and every window in both languages, drawn for real: no Russian letters in English and no stray
    /// English words in Russian. The texts are read the way VoiceOver reads them.
    func testNoScreenMixesTheLanguages() async throws {
        let outDir = TestSupport.repoRoot.appendingPathComponent("build/snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let dir = try TestSupport.makeTempDirectory("BlankLanguages")
        let before = Localizer.shared.language
        defer {
            Localizer.shared.setLanguage(before)
            try? FileManager.default.removeItem(at: dir)
        }
        let photo = dir.appendingPathComponent("photo.jpg")
        try FixtureFactory.makeJPEG(at: photo, width: 320, height: 240)
        try await FixtureFactory.makeVideo(at: dir.appendingPathComponent("clip.mp4"), format: .mp4)
        try FixtureFactory.makeDocx(at: dir.appendingPathComponent("letter.docx"))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BlankLanguageTests"))
        defaults.removePersistentDomain(forName: "BlankLanguageTests")
        let model = AppModel(settings: SettingsStore(defaults: defaults))
        await model.tools.runCheck()
        model.media.add(urls: [dir])
        let deadline = Date().addingTimeInterval(30)
        while model.media.items.count < 3 || model.media.items.contains(where: \.isLoading), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let document = try XCTUnwrap(PlainTextFormat.pasted("One two three four five. Six seven eight nine ten."))
        let item = try XCTUnwrap(model.media.items.first { $0.format == .jpeg })
        item.job = .done(notes: [Phrase("mask.note.done", Phrase(MaskLevel.medium.titleKey)), Phrase("clean.note.hdr.lost")])
        model.media.notices = [Phrase("media.notice.unsupported", 2)]

        // What the sample files hold: names, authors, dates. It is shown as it is.
        var fromFiles: Set<String> = [dir.path, "One two three four five. Six seven eight nine ten.", "com.apple.provenance", "Project Code", "[Content_Types].xml"]
        for item in model.media.items {
            fromFiles.insert(item.url.lastPathComponent)
            for field in item.metadata?.fields ?? [] {
                fromFiles.formUnion([field.group, field.tagKey])
                if field.category != .technical || Self.codes.contains(field.name) { fromFiles.insert(field.value) }
            }
        }

        var problems: [String] = []
        for language in AppLanguage.allCases {
            model.settings.language = language
            func check(_ name: String, _ view: some View, _ width: CGFloat = 1240, _ height: CGFloat = 800) async throws {
                let texts = try await render(view.environment(model).environment(\.locale, language.locale).frame(width: width, height: height),
                                             size: NSSize(width: width, height: height), to: outDir.appendingPathComponent("\(name)-\(language.rawValue).png"))
                XCTAssertGreaterThan(texts.count, 3, "\(name): no texts were read")
                problems += texts.filter { !fromFiles.contains($0) && !Self.isIn(language, $0) }.map { "\(language) \(name): \($0)" }
            }
            model.tab = .media
            for kind in model.media.items {
                model.media.selection = [kind.id]
                try await check("lang-\(kind.format)", RootView(), 1240, 3600)
            }
            model.media.selection = []
            try await check("lang-convert", ConvertSheet(), 520, 470)
            try await check("lang-batch", BatchEditSheet(), 560, 620)
            try await check("lang-preview", MaskPreviewSheet(item: item), 900, 640)
            model.tab = .text
            model.text.discardJob()
            try await check("lang-text-empty", RootView())
            model.text.setDocument(document, original: nil)
            try await check("lang-text", RootView(), 1240, 1500)
            model.tab = .history
            try await check("lang-history", RootView())
            model.tab = .settings
            try await check("lang-settings", RootView(), 1240, 2600)
            try await check("lang-models", ModelsBrowser(), 640, 560)
            model.text.document = nil
        }
        XCTAssertTrue(problems.isEmpty, "\n" + problems.joined(separator: "\n"))
    }

    /// Words that are the same in Russian: programs, formats, units of cameras.
    private static let names = Set("""
        blank boom gps pdf raw exif exififd heic jpeg jpg png webp tiff gif avif svg mov wav flac aac mp3 mp4 mkv webm docx xlsx pptx epub txt md word excel powerpoint \
        openrouter api iphone iso xmp iptc icc rgb srgb jfif cfa hevc prores mpeg pro finder macos safari english exiftool ffmpeg ffprobe perl swift zipfoundation \
        python apple opus aiff bmp apng ico jp2 cr2 cr3 usd ycbcr mime crc zip temp sonnet claude library application support history keychain com http https
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Technical fields whose values are codes, the same in every language.
    private static let codes: Set<String> = [
        "MIMEType", "CompatibleBrands", "CompressorID", "CompressorName", "AudioFormat", "HandlerDescription", "IPTCDigest", "CurrentIPTCDigest",
        "YCbCrSubSampling", "ZipBitFlag", "ZipCRC", "ZipCompression", "LocationInformation",
    ]

    private static func isIn(_ language: AppLanguage, _ text: String) -> Bool {
        if ["Русский", "English"].contains(text) { return true }
        let isRussian = text.range(of: "[А-Яа-яЁё]", options: .regularExpression) != nil
        if language == .en { return !isRussian }
        guard !isRussian, let words = try? NSRegularExpression(pattern: "[A-Za-z][A-Za-z0-9]{2,}") else { return true }
        let found = words.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { text[$0].lowercased() } }
        return found.allSatisfy(names.contains)
    }

    @discardableResult
    private func render(_ content: some View, size: NSSize, to url: URL) async throws -> [String] {
        let view = NSHostingView(rootView: content.preferredColorScheme(.dark))
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        window.orderFront(nil)
        try await Task.sleep(nanoseconds: 600_000_000)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
        let texts = Self.texts(in: window)
        window.close()
        return texts
    }

    /// Titles, values and hints of all elements of a window. SwiftUI describes its views only when an assistive
    /// program is around, so the test says that there is one.
    private static func texts(in root: NSObject) -> [String] {
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: "AXEnhancedUserInterface")
        var out = Set<String>()
        var seen = Set<ObjectIdentifier>()
        func read(_ object: NSObject, _ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
        }
        func walk(_ element: Any, depth: Int) {
            guard depth < 80, let object = element as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return }
            for name in ["accessibilityLabel", "accessibilityTitle", "accessibilityValue", "accessibilityHelp", "accessibilityPlaceholderValue"] {
                if let text = read(object, name) as? String, !text.isEmpty { out.insert(text) }
            }
            (read(object, "accessibilityChildren") as? [Any])?.forEach { walk($0, depth: depth + 1) }
        }
        walk(root, depth: 0)
        return out.sorted()
    }
}
