import XCTest
@testable import Blank

final class EditingTests: XCTestCase {
    private var dir: URL!
    private var tools: Tools!
    private var cleaner: MediaCleaner!

    override func setUpWithError() throws {
        dir = try TestSupport.makeTempDirectory("BlankEditTests")
        tools = try XCTUnwrap(Tools.bundled())
        cleaner = MediaCleaner(tools: tools)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func edit(_ url: URL, _ field: MetadataField, _ action: FieldEditor.Action) async throws -> FileJobResult {
        let format = try XCTUnwrap(MediaFormat(url: url))
        let options = CleanOptions(preset: .boom, handling: .delete, rename: false, mask: nil)
        return await cleaner.process(url: url, format: format, options: options, before: nil,
                                     transform: FieldEditor.transform(field: field, action: action, tools: tools),
                                     cleanMetadata: false)
    }

    private func field(_ url: URL, _ name: String, group: String? = nil) async throws -> MetadataField {
        let metadata = try await MetadataReader(tools: tools).read(url)
        return try XCTUnwrap(metadata.fields.first { $0.name == name && (group == nil || $0.group == group) },
                             "\(name) not found in \(metadata.fields.map(\.tagKey))")
    }

    func testDeleteAndSetJPEGField() async throws {
        let url = dir.appendingPathComponent("edit.jpg")
        try FixtureFactory.makeJPEG(at: url)
        let pixels = ContentVerifier.imageFingerprint(url)
        let artist = try await field(url, "Artist")
        XCTAssertEqual(FieldEditor.capability(of: artist, format: .jpeg), .init(canDelete: true, canEdit: true))

        var result = try await edit(url, artist, .delete)
        XCTAssertEqual(result.status, .done, result.details ?? "")
        let after = try XCTUnwrap(result.remaining)
        XCTAssertFalse(after.fields.contains { $0.name == "Artist" })
        XCTAssertTrue(after.fields.contains { $0.name == "Make" }, "other fields must stay")
        XCTAssertEqual(ContentVerifier.imageFingerprint(url), pixels)

        let model = try await field(url, "Model")
        result = try await edit(url, model, .set("Новая модель"))
        XCTAssertEqual(result.status, .done, result.details ?? "")
        XCTAssertEqual(result.remaining?.fields.first { $0.name == "Model" }?.value, "Новая модель")
    }

    func testTechnicalFieldsAreNotEditable() async throws {
        let url = dir.appendingPathComponent("tech.jpg")
        try FixtureFactory.makeJPEG(at: url)
        let width = try await field(url, "ImageWidth")
        XCTAssertEqual(FieldEditor.capability(of: width, format: .jpeg), .none)
    }

    func testEditMKVTitleViaFFmpeg() async throws {
        let url = dir.appendingPathComponent("movie.mkv")
        try await FixtureFactory.makeVideo(at: url, format: .mkv)
        let title = try await field(url, "Title", group: "Info")
        XCTAssertTrue(FieldEditor.capability(of: title, format: .mkv).canDelete)
        let hashes = try await FFmpegCleaner.streamHashes(url, format: .mkv, tools: tools)
        let result = try await edit(url, title, .set("New title"))
        XCTAssertEqual(result.status, .done, result.details ?? "")
        XCTAssertTrue(result.remaining?.fields.contains { $0.name == "Title" && $0.value == "New title" } ?? false)
        let after = try await FFmpegCleaner.streamHashes(url, format: .mkv, tools: tools)
        XCTAssertEqual(after, hashes)
    }

    func testEditDocxProperties() async throws {
        let url = dir.appendingPathComponent("doc.docx")
        try FixtureFactory.makeDocx(at: url)
        let creator = try await field(url, "Creator")
        var result = try await edit(url, creator, .set("Аноним"))
        XCTAssertEqual(result.status, .done, result.details ?? "")
        XCTAssertTrue(result.remaining?.fields.contains { $0.name == "Creator" && $0.value == "Аноним" } ?? false)

        let company = try await field(url, "Company")
        result = try await edit(url, company, .delete)
        XCTAssertEqual(result.status, .done, result.details ?? "")
        XCTAssertFalse(result.remaining?.fields.contains { $0.name == "Company" } ?? true)

        let authors = try await field(url, "CommentAuthors")
        result = try await edit(url, authors, .delete)
        XCTAssertEqual(result.status, .done, result.details ?? "")
        XCTAssertFalse(result.remaining?.fields.contains { $0.name == "CommentAuthors" } ?? true)
    }

    func testEditPDFTitleAndDeleteAuthor() async throws {
        let url = dir.appendingPathComponent("doc.pdf")
        try await FixtureFactory.makePDF(at: url)
        let title = try await field(url, "Title", group: "PDF")
        var result = try await edit(url, title, .set("Public title"))
        XCTAssertEqual(result.status, .done, result.details ?? "")
        XCTAssertTrue(result.remaining?.fields.contains { $0.group == "PDF" && $0.name == "Title" && $0.value == "Public title" } ?? false)

        let author = try await field(url, "Author", group: "PDF")
        result = try await edit(url, author, .delete)
        XCTAssertEqual(result.status, .done, result.details ?? "")
        XCTAssertFalse(result.remaining?.fields.contains { $0.group == "PDF" && $0.name == "Author" } ?? true)
        XCTAssertNil(try Data(contentsOf: url).range(of: Data("Ivan Testov".utf8)), "old author still in PDF bytes")
    }

    func testEditLegacyFontPDF() async throws {
        let url = dir.appendingPathComponent("legacy.pdf")
        try FixtureFactory.makeLegacyFontPDF(at: url)
        let before = try Data(contentsOf: url)
        // Setting a value needs a rebuild, which would damage the text: refused, file untouched.
        let title = try await field(url, "Title", group: "PDF")
        var result = try await edit(url, title, .set("Public title"))
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(try Data(contentsOf: url), before)
        // Deleting works in place.
        let author = try await field(url, "Author", group: "PDF")
        result = try await edit(url, author, .delete)
        XCTAssertEqual(result.status, .done, result.details ?? "")
        XCTAssertFalse(result.remaining?.fields.contains { $0.group == "PDF" && $0.name == "Author" } ?? true)
        XCTAssertTrue(result.remaining?.fields.contains { $0.group == "PDF" && $0.name == "Title" } ?? false)
        XCTAssertNil(try Data(contentsOf: url).range(of: Data("Ivan Testov".utf8)))
    }

    func testEditThatDoesNotStickFailsSafely() async throws {
        let url = dir.appendingPathComponent("fixed.jpg")
        try FixtureFactory.makeJPEG(at: url, width: 64, height: 48)
        let before = try Data(contentsOf: url)
        // exiftool cannot write computed tags: the edit must be detected as "did not change" and discarded.
        let computed = MetadataField(source: .exiftool, group: "Composite", name: "ImageSize", value: "64x48",
                                     category: .secondary, priority: 1000, isAI: false, index: 0)
        let result = try await edit(url, computed, .set("1x1"))
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(try Data(contentsOf: url), before)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(leftovers, ["fixed.jpg"])
    }

    // MARK: Batch

    func testBatchEditPhotosAndVideoSkipsPDF() async throws {
        var batch = BatchEdit()
        batch.dateMode = .set
        var components = DateComponents()
        components.year = 2020; components.month = 2; components.day = 3; components.hour = 4; components.minute = 5
        batch.date = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: components))
        batch.make = "Canon"
        batch.model = "EOS R5"
        batch.iso = "400"
        batch.fNumber = "4,0"
        batch.exposureTime = "1/500"
        batch.author = "Batch Author"
        XCTAssertNil(batch.validate())
        XCTAssertNil(batch.exiftoolArgs(for: .pdf))
        XCTAssertNil(batch.exiftoolArgs(for: .bmp))

        let options = CleanOptions(preset: .boom, handling: .delete, rename: false, mask: nil)
        for name in ["a.jpg", "b.jpg", "c.jpg"] {
            let url = dir.appendingPathComponent(name)
            try FixtureFactory.makeJPEG(at: url, width: 64, height: 48)
            let result = await cleaner.process(url: url, format: .jpeg, options: options, before: nil,
                                               transform: batch.transform(tools: tools), cleanMetadata: false)
            XCTAssertEqual(result.status, .done, result.details ?? "")
            let fields = try XCTUnwrap(result.remaining).fields
            func value(_ name: String) -> String? { fields.first { $0.name == name }?.value }
            XCTAssertEqual(value("Make"), "Canon")
            XCTAssertEqual(value("Model"), "EOS R5")
            XCTAssertEqual(value("ISO"), "400")
            XCTAssertEqual(Double(value("FNumber") ?? ""), 4.0)
            XCTAssertEqual(value("ExposureTime"), "1/500")
            XCTAssertEqual(value("Artist"), "Batch Author")
            XCTAssertEqual(value("DateTimeOriginal"), "2020:02:03 04:05:00")
        }
        let video = dir.appendingPathComponent("v.mp4")
        try await FixtureFactory.makeVideo(at: video, format: .mp4)
        let result = await cleaner.process(url: video, format: .mp4, options: options, before: nil,
                                           transform: batch.transform(tools: tools), cleanMetadata: false)
        XCTAssertEqual(result.status, .done, result.details ?? "")
        XCTAssertTrue(result.remaining?.fields.contains { $0.name == "Make" && $0.value == "Canon" } ?? false)
    }

    func testBatchShiftHours() async throws {
        let url = dir.appendingPathComponent("shift.jpg")
        try FixtureFactory.makeJPEG(at: url, width: 64, height: 48)
        var batch = BatchEdit()
        batch.dateMode = .shift
        batch.shiftHours = -3
        let options = CleanOptions(preset: .boom, handling: .delete, rename: false, mask: nil)
        let result = await cleaner.process(url: url, format: .jpeg, options: options, before: nil,
                                           transform: batch.transform(tools: tools), cleanMetadata: false)
        XCTAssertEqual(result.status, .done, result.details ?? "")
        XCTAssertEqual(result.remaining?.fields.first { $0.name == "DateTimeOriginal" }?.value, "2024:05:01 09:34:56")
    }

    func testBatchValidation() {
        var batch = BatchEdit()
        batch.exposureTime = "fast"
        XCTAssertEqual(batch.validate(), .exposure)
        batch.exposureTime = "1/250"
        batch.iso = "-5"
        XCTAssertEqual(batch.validate(), .iso)
        batch.iso = "200"
        batch.dateMode = .shift
        batch.shiftHours = 0
        XCTAssertEqual(batch.validate(), .shift)
        batch.shiftHours = 2
        XCTAssertNil(batch.validate())
        XCTAssertTrue(BatchEdit.isExposure("0.5"))
        XCTAssertTrue(BatchEdit.isPositiveNumber("2,8"))
    }
}
