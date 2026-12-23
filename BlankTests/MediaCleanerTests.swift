import PDFKit
import XCTest
@testable import Blank

/// Boom / presets / safe write on real files created by FixtureFactory.
final class MediaCleanerTests: XCTestCase {
    private var dir: URL!
    private var tools: Tools!
    private var cleaner: MediaCleaner!

    override func setUpWithError() throws {
        dir = try TestSupport.makeTempDirectory("BlankCleanTests")
        tools = try XCTUnwrap(Tools.bundled())
        cleaner = MediaCleaner(tools: tools)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func run(_ url: URL, _ preset: CleanPreset, handling: OriginalHandling = .delete, rename: Bool = false,
                     file: StaticString = #filePath, line: UInt = #line) async throws -> FileJobResult {
        let format = try XCTUnwrap(MediaFormat(url: url), file: file, line: line)
        let options = CleanOptions(preset: preset, handling: handling, rename: rename, mask: nil)
        let result = await cleaner.process(url: url, format: format, options: options, before: nil)
        XCTAssertEqual(result.status, .done, "\(result.message ?? "") \(result.details ?? "")", file: file, line: line)
        return result
    }

    private func assertNoInformation(_ result: FileJobResult, file: StaticString = #filePath, line: UInt = #line) {
        guard let remaining = result.remaining else { return XCTFail("no remaining metadata", file: file, line: line) }
        let left = remaining.informativeFields.map { "\($0.tagKey)=\($0.value.prefix(60))" }
        XCTAssertTrue(left.isEmpty, "informative fields left: \(left)", file: file, line: line)
        XCTAssertTrue(remaining.removableXattrs.filter(\.isInformative).isEmpty, "xattrs left", file: file, line: line)
    }

    // MARK: Boom

    func testBoomJPEGRemovesEverythingKeepsPixels() async throws {
        let url = dir.appendingPathComponent("Фото с GPS.jpg")
        try FixtureFactory.makeJPEG(at: url)
        try await FixtureFactory.exiftoolWrite(["-XMP-dc:Creator=Ivan", "-IPTC:City=Moscow", "-Comment=hello"], file: url)
        try FixtureFactory.addDownloadXattrs(to: url)
        let pixels = try XCTUnwrap(ContentVerifier.imageFingerprint(url))

        let result = try await run(url, .boom)
        assertNoInformation(result)
        let final = try XCTUnwrap(result.finalURL)
        XCTAssertEqual(ContentVerifier.imageFingerprint(final), pixels, "pixels changed")
    }

    func testBoomKeepsNonNormalOrientation() async throws {
        let url = dir.appendingPathComponent("rotated.jpg")
        try FixtureFactory.makeJPEG(at: url, orientation: 6)
        let result = try await run(url, .boom)
        assertNoInformation(result)
        let orientation = result.remaining?.fields.first { $0.name == "Orientation" }?.value
        XCTAssertEqual(orientation, "Rotate 90 CW")
    }

    func testBoomPNGRemovesComfyUIChunks() async throws {
        let url = dir.appendingPathComponent("comfy.png")
        try FixtureFactory.makeAIPNG(at: url)
        let pixels = try XCTUnwrap(ContentVerifier.imageFingerprint(url))
        let result = try await run(url, .boom)
        assertNoInformation(result)
        let final = try XCTUnwrap(result.finalURL)
        XCTAssertEqual(ContentVerifier.imageFingerprint(final), pixels)
        let bytes = try Data(contentsOf: final)
        XCTAssertNil(bytes.range(of: Data("KSampler".utf8)), "prompt bytes still in file")
        XCTAssertNil(bytes.range(of: Data("tEXt".utf8)))
    }

    func testBoomDocx() async throws {
        let url = dir.appendingPathComponent("отчёт.docx")
        try FixtureFactory.makeDocx(at: url)
        let textBefore = try XCTUnwrap(ContentVerifier.docxText(url))
        let result = try await run(url, .boom)
        assertNoInformation(result)
        let final = try XCTUnwrap(result.finalURL)
        XCTAssertEqual(ContentVerifier.docxText(final), textBefore)
        let items = try ZipPackage.read(final)
        let all = items.map { String(decoding: $0.data, as: UTF8.self) }.joined()
        for secret in ["Ivan Testov", "Petr Editor", "Anna Reviewer", "Testov LLC", "ALPHA-7", "00A1B2C3", "2024-05-0"] {
            XCTAssertFalse(all.contains(secret), "\(secret) still in DOCX")
        }
        XCTAssertFalse(items.contains { $0.path == "docProps/custom.xml" })
    }

    func testBoomPDFRemovesHistory() async throws {
        let url = dir.appendingPathComponent("report.pdf")
        try await FixtureFactory.makePDF(at: url)
        let before = try XCTUnwrap(ContentVerifier.pdfFingerprint(url))
        let result = try await run(url, .boom)
        assertNoInformation(result)
        let final = try XCTUnwrap(result.finalURL)
        XCTAssertEqual(ContentVerifier.pdfFingerprint(final), before)
        let bytes = try Data(contentsOf: final)
        for secret in ["Ivan Testov", "Secret report", "FixtureWriter", "Secret Tool", "Budget"] {
            XCTAssertNil(bytes.range(of: Data(secret.utf8)), "\(secret) still in PDF bytes")
        }
    }

    func testBoomLegacyFontPDFIsCleanedInPlace() async throws {
        let url = dir.appendingPathComponent("legacy.pdf")
        try FixtureFactory.makeLegacyFontPDF(at: url)
        let before = try XCTUnwrap(ContentVerifier.pdfFingerprint(url))
        XCTAssertTrue(PDFKitText.first(url)?.contains("€") ?? false)
        let result = try await run(url, .boom)
        assertNoInformation(result)
        // macOS 26 damages the fonts in a rebuild (then the file is patched in place), macOS 27 does not.
        XCTAssertTrue(result.notes.contains(Phrase("clean.note.pdf.inplace")) || result.notes.contains(Phrase("clean.note.pdf.rebuilt")), "\(result.notes)")
        let final = try XCTUnwrap(result.finalURL)
        XCTAssertEqual(ContentVerifier.pdfFingerprint(final), before)
        XCTAssertTrue(PDFKitText.first(final)?.contains("€") ?? false)
        let bytes = try Data(contentsOf: final)
        for secret in ["Ivan Testov", "Secret (draft)", "ReportLab", "D:2024"] {
            XCTAssertNil(bytes.range(of: Data(secret.utf8)), "\(secret) still in PDF bytes")
        }
    }

    func testKeepEssentialsLegacyFontPDFKeepsCreationDate() async throws {
        let url = dir.appendingPathComponent("legacy.pdf")
        try FixtureFactory.makeLegacyFontPDF(at: url)
        let result = try await run(url, .keepEssentials)
        let final = try XCTUnwrap(result.finalURL)
        let bytes = try Data(contentsOf: final)
        XCTAssertNotNil(bytes.range(of: Data("D:20240501120000".utf8)))
        XCTAssertNil(bytes.range(of: Data("Ivan Testov".utf8)))
    }

    func testPDFInfoEntryParsing() {
        let body = " /Title (Report \\(v2\\) (final)) /Author <FEFF0041> /CreationDate (D:2024) "
        XCTAssertEqual(PDFCleaner.extractEntry(body, key: "/Title"), "/Title (Report \\(v2\\) (final))")
        XCTAssertEqual(PDFCleaner.extractEntry(body, key: "/Author"), "/Author <FEFF0041>")
        XCTAssertEqual(PDFCleaner.extractEntry(body, key: "/CreationDate"), "/CreationDate (D:2024)")
        XCTAssertNil(PDFCleaner.extractEntry(body, key: "/Creator"))
    }

    func testBoomSVGRemovesEditorDataKeepsDrawing() async throws {
        let url = dir.appendingPathComponent("logo.svg")
        try FixtureFactory.makeSVG(at: url)
        let result = try await run(url, .boom)
        assertNoInformation(result)
        let text = try String(contentsOf: try XCTUnwrap(result.finalURL), encoding: .utf8)
        for secret in ["Ivan Testov", "/Users/ivan", "Inkscape (http", "Секретный", "Moscow", "inkscape:", "sodipodi:namedview", "<metadata"] {
            XCTAssertFalse(text.contains(secret), "\(secret) still in SVG")
        }
        for kept in ["linearGradient", "<rect", "<circle", "Tooltip stays", ">Blank</text>", "xmlns=\"http://www.w3.org/2000/svg\""] {
            XCTAssertTrue(text.contains(kept), "\(kept) lost")
        }
        XCTAssertTrue(ContentVerifier.isWellFormedXML(Data(text.utf8)))
    }

    func testSVGAttributeFilterKeepsUnparsableTags() {
        XCTAssertEqual(SVGCleaner.filterAttributes("<g a='1' inkscape:x=\"2\" b=\"3\"/>") { $0.hasPrefix("inkscape:") }, "<g a='1' b=\"3\"/>")
        XCTAssertEqual(SVGCleaner.filterAttributes("<g broken inkscape:x=\"2\">") { _ in true }, "<g broken inkscape:x=\"2\">")
    }

    func testBoomMP4StreamCopy() async throws {
        let url = dir.appendingPathComponent("clip.mp4")
        try await FixtureFactory.makeVideo(at: url, format: .mp4)
        let hashes = try await FFmpegCleaner.streamHashes(url, format: .mp4, tools: tools)
        let result = try await run(url, .boom)
        assertNoInformation(result)
        let final = try XCTUnwrap(result.finalURL)
        let after = try await FFmpegCleaner.streamHashes(final, format: .mp4, tools: tools)
        XCTAssertEqual(after, hashes)
    }

    func testBoomMKVKeepsLanguage() async throws {
        let url = dir.appendingPathComponent("movie.mkv")
        try await FixtureFactory.makeVideo(at: url, format: .mkv)
        let result = try await run(url, .boom)
        assertNoInformation(result)
        let streams = try await FFmpegCleaner.probeStreams(try XCTUnwrap(result.finalURL), tools: tools)
        XCTAssertEqual(streams.first { $0.type == "audio" }?.language, "rus")
    }

    // MARK: Presets

    func testGPSOnlyKeepsOtherFields() async throws {
        let url = dir.appendingPathComponent("gps.jpg")
        try FixtureFactory.makeJPEG(at: url)
        try await FixtureFactory.exiftoolWrite(["-IPTC:City=Moscow", "-XMP-exif:GPSLatitude=55.7"], file: url)
        let result = try await run(url, .gpsOnly)
        let remaining = try XCTUnwrap(result.remaining)
        XCTAssertNil(remaining.gps)
        XCTAssertFalse(remaining.fields.contains(where: FieldClassifier.isLocation), "\(remaining.fields.filter(FieldClassifier.isLocation).map(\.tagKey))")
        XCTAssertTrue(remaining.fields.contains { $0.name == "Make" })
        XCTAssertTrue(remaining.fields.contains { $0.name == "DateTimeOriginal" })
    }

    func testKeepEssentials() async throws {
        let url = dir.appendingPathComponent("essentials.jpg")
        try FixtureFactory.makeJPEG(at: url)
        let result = try await run(url, .keepEssentials)
        let remaining = try XCTUnwrap(result.remaining)
        let names = Set(remaining.informativeFields.map(\.name))
        XCTAssertNil(remaining.gps)
        for kept in ["DateTimeOriginal", "Make", "Model", "LensModel"] { XCTAssertTrue(names.contains(kept), "\(kept) missing: \(names)") }
        for removed in ["Artist", "Software", "SerialNumber", "GPSLatitude"] { XCTAssertFalse(names.contains(removed), "\(removed) kept") }
    }

    // MARK: Safe write

    func testTrashModeMovesOriginalToTrash() async throws {
        // System temp folders have no Trash: use a folder inside the home directory (the repo's build dir).
        let home = TestSupport.repoRoot.appendingPathComponent("build/trash-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let url = home.appendingPathComponent("Blank test file - safe to delete.jpg")
        try FixtureFactory.makeJPEG(at: url, width: 32, height: 24)
        let format = try XCTUnwrap(MediaFormat(url: url))
        let options = CleanOptions(preset: .boom, handling: .trash, rename: true, mask: nil)
        let result = await cleaner.process(url: url, format: format, options: options, before: nil)
        XCTAssertEqual(result.status, .done, result.details ?? "")
        let final = try XCTUnwrap(result.finalURL)
        XCTAssertNotEqual(final.lastPathComponent, url.lastPathComponent)
        XCTAssertTrue(final.lastPathComponent.range(of: #"^[a-z0-9]{8}\.jpg$"#, options: .regularExpression) != nil, final.lastPathComponent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "original still in place")
        // The original went to the user's Trash (macOS privacy rules do not let tests list it).
        let trashed = try XCTUnwrap(result.trashedOriginal, "no Trash location reported")
        XCTAssertTrue(trashed.path.contains("/.Trash"), trashed.path)
        try? FileManager.default.removeItem(at: trashed) // best effort; a 1 KB file may stay in the Trash
    }

    func testFailureLeavesOriginalUntouched() async throws {
        let url = dir.appendingPathComponent("keep.jpg")
        try FixtureFactory.makeJPEG(at: url, width: 64, height: 48)
        let before = try Data(contentsOf: url)
        let format = try XCTUnwrap(MediaFormat(url: url))
        let options = CleanOptions(preset: .boom, handling: .delete, rename: true, mask: nil)
        let result = await cleaner.process(url: url, format: format, options: options, before: nil, transform: { file, _, _ in
            try Data("corrupted".utf8).write(to: file) // simulate a broken processing step
            return MediaCleaner.TransformResult(contentChanged: false)
        })
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(try Data(contentsOf: url), before, "original changed after a failure")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(files, ["keep.jpg"], "leftover files: \(files)")
    }

    func testCancellationLeavesOriginal() async throws {
        let url = dir.appendingPathComponent("long.mp4")
        try await FixtureFactory.makeVideo(at: url, format: .mp4, seconds: 1)
        let before = try Data(contentsOf: url)
        let format = MediaFormat.mp4
        let options = CleanOptions(preset: .boom, handling: .delete, rename: false, mask: nil)
        let cleaner = self.cleaner!
        let task = Task {
            await cleaner.process(url: url, format: format, options: options, before: nil, transform: { _, _, _ in
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return MediaCleaner.TransformResult(contentChanged: false)
            })
        }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testRandomNamesAreUnique() throws {
        var names = Set<String>()
        for _ in 0..<500 {
            let name = RandomName.reserve(in: dir, extension: "JPG")
            XCTAssertTrue(name.range(of: #"^[a-z0-9]{8}\.jpg$"#, options: .regularExpression) != nil, name)
            XCTAssertTrue(names.insert(name).inserted)
        }
        names.forEach { RandomName.release($0, in: dir) }
    }

    func testPNGChunkFilter() throws {
        let url = dir.appendingPathComponent("p.png")
        try FixtureFactory.makeAIPNG(at: url)
        let data = try Data(contentsOf: url)
        let filtered = try PNGChunkFilter.filter(data, keepICC: false)
        XCTAssertNil(filtered.range(of: Data("tEXt".utf8)))
        XCTAssertNil(filtered.range(of: Data("eXIf".utf8)))
        XCTAssertNotNil(filtered.range(of: Data("IDAT".utf8)))
        XCTAssertThrowsError(try PNGChunkFilter.filter(Data("nope".utf8), keepICC: false))
    }
}

/// First page text via PDFKit (tests only).
enum PDFKitText {
    static func first(_ url: URL) -> String? {
        PDFDocument(url: url)?.page(at: 0)?.string
    }
}
