import XCTest
@testable import Blank

/// Excel and PowerPoint: every place where Office keeps personal data, and what must survive the cleaning.
final class OfficeTests: XCTestCase {
    private var dir: URL!
    private var tools: Tools!

    override func setUpWithError() throws {
        dir = try TestSupport.makeTempDirectory("BlankOfficeTests")
        tools = try XCTUnwrap(Tools.bundled())
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    // MARK: - Helpers

    private func photo() throws -> Data {
        let url = dir.appendingPathComponent("photo-\(UUID().uuidString).jpg")
        try FixtureFactory.makeJPEG(at: url, width: 300, height: 200)
        return try Data(contentsOf: url)
    }

    private func workbook(_ name: String = "Бюджет.xlsx") throws -> URL {
        let url = dir.appendingPathComponent(name)
        try FixtureFactory.makeXlsx(at: url, photo: photo())
        return url
    }

    private func presentation() async throws -> URL {
        let video = dir.appendingPathComponent("clip.mp4")
        try await FixtureFactory.makeVideo(at: video, format: .mp4)
        let url = dir.appendingPathComponent("Отчёт.pptx")
        try FixtureFactory.makePptx(at: url, photo: photo(), video: Data(contentsOf: video), workbook: Data(contentsOf: workbook("inner.xlsx")))
        return url
    }

    private func clean(_ url: URL, _ preset: CleanPreset) async throws -> FileJobResult {
        let format = try XCTUnwrap(MediaFormat(url: url))
        let options = CleanOptions(preset: preset, handling: .delete, rename: false, mask: nil)
        let result = await MediaCleaner(tools: tools).process(url: url, format: format, options: options, before: nil)
        XCTAssertEqual(result.status, .done, "\(result.message ?? "") \(result.details ?? "")")
        return result
    }

    private func parts(_ url: URL) throws -> [String: String] {
        try ZipPackage.read(url).reduce(into: [:]) { $0[$1.path] = String(decoding: $1.data, as: UTF8.self) }
    }

    private func value(_ metadata: FileMetadata?, _ name: String) -> String? { metadata?.fields.first { $0.name == name }?.value }

    private let secrets = ["ivan.testov", "Petr Editor", "Anna Reviewer", "Boris Commenter", "Olga Sharepointova", "testov.com", "TESTOV-SRV", "TENANT-TESTOV",
                           "Testov LLC", "ALPHA-7", "Клиенты", "13_ncr", "2024-05-0", "45413", "Personal View", "логотип", "refreshedBy=\"Ivan", "user=\"Ivan"]

    // MARK: - Excel

    func testBoomExcel() async throws {
        let url = try workbook()
        let before = try await MetadataReader(tools: tools).read(url)
        XCTAssertEqual(value(before, "FilePath"), #"C:\Users\ivan.testov\Documents\Клиенты\"#)
        XCTAssertEqual(value(before, "Printer"), #"\\TESTOV-SRV\HP LaserJet"#)
        XCTAssertEqual(value(before, "CommentAuthors"), "Anna Reviewer; Boris Commenter")
        XCTAssertEqual(value(before, "LastEditor"), "Ivan Testov")
        XCTAssertEqual(value(before, "SharePointProperties"), "Olga Sharepointova")
        XCTAssertEqual(value(before, "PictureFileNames"), #"C:\Users\ivan.testov\Pictures\home.jpg; логотип Testov"#)
        for name in ["DocumentID", "SharedUsers", "People", "CommentDates", "ScenarioAuthors", "PivotRefreshedBy", "LinkedFiles", "SensitivityLabel", "ProjectCode"] {
            XCTAssertNotNil(value(before, name), "\(name) is not shown")
        }
        XCTAssertNotNil(before.gps, "location of the photo on the sheet must be shown")
        let old = try parts(url)

        let result = try await clean(url, .boom)
        XCTAssertEqual(result.remaining?.informativeFields.map { "\($0.name)=\($0.value)" }, [])
        XCTAssertTrue(result.notes.contains(Phrase("clean.note.links")))
        let new = try parts(url)
        for (path, text) in new where path != "xl/sharedStrings.xml" {
            for secret in secrets { XCTAssertFalse(text.contains(secret), "\(secret) is still in \(path)") }
        }
        // Cells, texts and look of the table are the same bytes.
        for path in ["xl/sharedStrings.xml", "xl/styles.xml", "xl/externalLinks/externalLink1.xml"] { XCTAssertEqual(new[path], old[path], path) }
        let sheet = try XCTUnwrap(new["xl/worksheets/sheet1.xml"])
        XCTAssertTrue(sheet.contains("<f>[1]Prices!$A$1+A2</f><v>50</v>"))
        XCTAssertTrue(sheet.contains(#"<pageSetup paperSize="9" orientation="landscape"/>"#), "the page settings stay, the link to the printer goes")
        XCTAssertTrue(sheet.contains(#"<scenario name="Best" locked="1" count="1">"#), sheet)
        // A discussion stays tied to its cell, the text of a note stays.
        let notes = try XCTUnwrap(new["xl/comments1.xml"])
        XCTAssertTrue(notes.contains("<author>tc={7D1B0E8A-0001-4C5C-9D3E-1234567890AB}</author>"))
        XCTAssertTrue(notes.contains("<t>Author:</t>"))
        XCTAssertTrue(notes.contains("Check this number"))
        XCTAssertEqual(new["xl/threadedComments/threadedComment1.xml"]?.contains("Is it final?"), true)
        // The linked workbook is found next to this one; a link in a cell is the author's text.
        XCTAssertEqual(new["xl/externalLinks/_rels/externalLink1.xml.rels"]?.contains(#"Target="prices.xlsx" TargetMode="External""#), true)
        XCTAssertEqual(new["xl/worksheets/_rels/sheet1.xml.rels"]?.contains("https://example.com/plan"), true)
        XCTAssertEqual(new["xl/connections.xml"]?.contains("Data Source=base.accdb;Mode=Read"), true)
        XCTAssertNil(new["xl/printerSettings/printerSettings1.bin"])
        XCTAssertEqual(OfficeLinks.broken(try ZipPackage.read(url)), [])
    }

    func testOnlyLocationInExcel() async throws {
        let url = try workbook()
        let result = try await clean(url, .gpsOnly)
        XCTAssertNil(result.remaining?.gps)
        XCTAssertEqual(value(result.remaining, "Creator"), "Ivan Testov")
        XCTAssertNotNil(value(result.remaining, "FilePath"))
    }

    // MARK: - PowerPoint

    func testBoomPowerPoint() async throws {
        let url = try await presentation()
        let before = try await MetadataReader(tools: tools).read(url)
        XCTAssertEqual(value(before, "CommentAuthors"), "Anna Reviewer; Boris Commenter")
        XCTAssertEqual(value(before, "ChangeHistory"), "Petr Editor; revisionInfo.xml")
        XCTAssertEqual(value(before, "Printer"), "TESTOV-SRV Canon")
        XCTAssertEqual(value(before, "LinkedFiles"), #"file:///C:\Users\ivan.testov\Videos\party.mp4"#)
        XCTAssertEqual(value(before, "PictureFileNames"), #"C:\Users\ivan.testov\clip.mp4; отпуск 2024.jpg"#)
        XCTAssertTrue(before.fields.contains { $0.group == "PPTX-Media" }, "metadata of the inserted video must be shown")
        let oldVideo = try XCTUnwrap(ZipPackage.readEntry(url, path: "ppt/media/media1.mp4"))

        let result = try await clean(url, .boom)
        XCTAssertEqual(result.remaining?.informativeFields.map { "\($0.name)=\($0.value)" }, [])
        let new = try parts(url)
        for (path, text) in new { for secret in secrets { XCTAssertFalse(text.contains(secret), "\(secret) is still in \(path)") } }
        let slide = try XCTUnwrap(new["ppt/slides/slide1.xml"])
        XCTAssertTrue(slide.contains("Отчёт Ivan Testov &amp; Co"), "words on the slide are the author's text")
        XCTAssertTrue(slide.contains(#"name="Title 1/2""#), "names of shapes stay")
        XCTAssertTrue(slide.contains(#"descr="График продаж""#), "a real description for the blind stays")
        XCTAssertEqual(new["ppt/slides/_rels/slide1.xml.rels"]?.contains(#"Target="party.mp4" TargetMode="External""#), true)
        XCTAssertEqual(new["ppt/comments/modernComment_100_0.xml"]?.contains("Готово?"), true)
        XCTAssertFalse(new.keys.contains { $0.contains("changesInfo") || $0.contains("revisionInfo") || $0.contains("printerSettings") })
        XCTAssertEqual(OfficeLinks.broken(try ZipPackage.read(url)), [])

        // The inserted video has no tags any more, and its picture is the same.
        let video = dir.appendingPathComponent("after.mp4"), original = dir.appendingPathComponent("before.mp4")
        try XCTUnwrap(ZipPackage.readEntry(url, path: "ppt/media/media1.mp4")).write(to: video)
        try oldVideo.write(to: original)
        let left = try await MetadataReader(tools: tools).read(video)
        XCTAssertEqual(left.informativeFields.map(\.name), [])
        let (a, b) = (try await FFmpegCleaner.streamHashes(original, format: .mp4, tools: tools), try await FFmpegCleaner.streamHashes(video, format: .mp4, tools: tools))
        XCTAssertEqual(a, b)
        // The inserted workbook is cleaned by the same rules.
        let inner = dir.appendingPathComponent("after.xlsx")
        try XCTUnwrap(ZipPackage.readEntry(url, path: "ppt/embeddings/Microsoft_Excel_Sheet1.xlsx")).write(to: inner)
        for (path, text) in try parts(inner) { for secret in secrets { XCTAssertFalse(text.contains(secret), "\(secret) is still in \(path)") } }
    }

    // MARK: - Single fields and presets

    func testDeleteSingleFields() async throws {
        let cleaner = MediaCleaner(tools: tools), reader = MetadataReader(tools: tools)
        let files: [(URL, [String])] = [(try workbook(), ["FilePath", "Printer", "CommentAuthors", "LinkedFiles", "SharePointProperties", "Company", "ProjectCode"]),
                                        (try await presentation(), ["ChangeHistory", "CommentDates", "People", "PictureFileNames", "SensitivityLabel", "Creator"])]
        for (url, names) in files {
            let format = try XCTUnwrap(MediaFormat(url: url))
            for name in names {
                let metadata = try await reader.read(url)
                let field = try XCTUnwrap(metadata.fields.first { $0.name == name }, name)
                XCTAssertTrue(FieldEditor.capability(of: field, format: format).canDelete, name)
                let result = await cleaner.process(url: url, format: format, options: CleanOptions(preset: .boom, handling: .delete, rename: false, mask: nil), before: nil,
                                                   transform: FieldEditor.transform(field: field, action: .delete, tools: tools), cleanMetadata: false)
                XCTAssertEqual(result.status, .done, "\(name): \(result.message ?? "") \(result.details ?? "")")
                XCTAssertNil(value(result.remaining, name), name)
            }
            let left = try await reader.read(url)
            XCTAssertNotNil(value(left, "LastModifiedBy"), "the other fields stay")
        }
    }

    func testEssentialsKeepTheDate() async throws {
        let url = try workbook()
        let result = try await clean(url, .keepEssentials)
        XCTAssertNotNil(value(result.remaining, "CreateDate"))
        XCTAssertNil(value(result.remaining, "Creator"))
        XCTAssertNil(value(result.remaining, "FilePath"))
    }

    // MARK: - Unusual files

    /// Libraries of other companies keep the properties under other names.
    func testPropertiesInUnusualPlace() async throws {
        let url = try workbook()
        var items = try ZipPackage.read(url)
        let place = "package/services/metadata/core-properties/abc.psmdcp"
        for index in items.indices {
            if items[index].path == "docProps/core.xml" { items[index].path = place }
            guard items[index].path.hasSuffix(".rels") || items[index].path == OfficeLinks.contentTypes else { continue }
            let text = String(decoding: items[index].data, as: UTF8.self).replacingOccurrences(of: "docProps/core.xml", with: place)
            items[index].data = Data(text.utf8)
        }
        try ZipPackage.write(items, to: url)
        let before = try await MetadataReader(tools: tools).read(url)
        XCTAssertEqual(value(before, "Creator"), "Ivan Testov")
        let result = try await clean(url, .boom)
        XCTAssertNil(value(result.remaining, "Creator"))
        XCTAssertEqual(try parts(url)[place]?.contains("Ivan"), false)
    }

    func testDamagedAndProtectedFilesAreRefused() async throws {
        let protected = dir.appendingPathComponent("protected.xlsx")
        try (Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) + Data(count: 4096)).write(to: protected)
        let damaged = try workbook("damaged.xlsx")
        var items = try ZipPackage.read(damaged)
        for index in items.indices where items[index].path == "xl/workbook.xml" { items[index].data = items[index].data.dropLast(30) }
        try ZipPackage.write(items, to: damaged)
        for url in [protected, damaged] {
            let before = try Data(contentsOf: url)
            let result = await MediaCleaner(tools: tools).process(url: url, format: .xlsx, options: CleanOptions(preset: .boom, handling: .delete, rename: false, mask: nil), before: nil)
            XCTAssertEqual(result.status, .failed)
            XCTAssertEqual(try Data(contentsOf: url), before, "the original must stay")
        }
    }

    /// The same samples are used by the tests of the phone version.
    func testSamplesOfBothVersions() async throws {
        let folder = TestSupport.repoRoot.appendingPathComponent("TestFixtures/office")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".xlsx") || $0.hasSuffix(".pptx") }
        XCTAssertEqual(names.count, 4)
        for name in names {
            let url = dir.appendingPathComponent(name)
            try FileManager.default.copyItem(at: folder.appendingPathComponent(name), to: url)
            let result = try await clean(url, .boom)
            XCTAssertEqual(result.remaining?.informativeFields.map { "\($0.name)=\($0.value)" }, [], name)
            XCTAssertEqual(OfficeLinks.broken(try ZipPackage.read(url)), [], name)
        }
    }

    /// The check after cleaning must notice both lost content and a link that leads nowhere.
    func testCheckNoticesDamage() throws {
        let url = try workbook()
        let good = try XCTUnwrap(ContentVerifier.officeFingerprint(url, format: .xlsx))
        XCTAssertEqual(good.brokenLinks, [])
        func damaged(_ path: String, _ old: String, _ new: String) throws -> ContentVerifier.OfficeFingerprint? {
            var items = try ZipPackage.read(url)
            for index in items.indices where items[index].path == path {
                let text = String(decoding: items[index].data, as: UTF8.self)
                XCTAssertTrue(text.contains(old), old)
                items[index].data = Data(text.replacingOccurrences(of: old, with: new).utf8)
            }
            let copy = dir.appendingPathComponent("\(UUID().uuidString).xlsx")
            try ZipPackage.write(items, to: copy)
            return ContentVerifier.officeFingerprint(copy, format: .xlsx)
        }
        XCTAssertNotEqual(try damaged("xl/worksheets/sheet1.xml", "<v>42</v>", "<v>43</v>")?.content, good.content)
        XCTAssertNotEqual(try damaged("xl/workbook.xml", "Бюджет\"", "Бюджет2\"")?.content, good.content)
        XCTAssertNotEqual(try damaged("xl/threadedComments/threadedComment1.xml", "Is it final?", "")?.content, good.content)
        XCTAssertNil(try damaged("xl/drawings/drawing1.xml", "</xdr:wsDr>", ""))
        XCTAssertEqual(try damaged("xl/worksheets/_rels/sheet1.xml.rels", "rId2", "rId22")?.brokenLinks.count, 1)
        XCTAssertEqual(try damaged("xl/worksheets/_rels/sheet1.xml.rels", "drawing1.xml", "drawing2.xml")?.brokenLinks.count, 1)
    }

    /// Half a million rows: the cells are not decoded, so it stays quick.
    func testBigSheetIsQuick() async throws {
        let url = try workbook()
        var items = try ZipPackage.read(url)
        let row = #"<row r="3"><c r="A3"><v>123456.789</v></c><c r="B3" t="inlineStr"><is><t>sheetData строка</t></is></c></row>"#
        for index in items.indices where items[index].path == "xl/worksheets/sheet1.xml" {
            let pieces = String(decoding: items[index].data, as: UTF8.self).components(separatedBy: "</sheetData>")
            items[index].data = Data((pieces[0] + String(repeating: row, count: 500_000) + "</sheetData>" + pieces[1]).utf8)
        }
        try ZipPackage.write(items, to: url)
        let start = Date()
        let result = try await clean(url, .boom)
        XCTAssertLessThan(Date().timeIntervalSince(start), 25)
        XCTAssertEqual(result.remaining?.informativeCount, 0)
    }
}
