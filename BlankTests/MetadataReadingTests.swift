import XCTest
@testable import Blank

final class FieldClassifierTests: XCTestCase {
    private func category(_ group: String, _ name: String, _ value: String = "x") -> FieldCategory {
        FieldClassifier.classify(group: group, name: name, value: value).category
    }

    func testImportantFields() {
        XCTAssertEqual(category("GPS", "GPSLatitude"), .important)
        XCTAssertEqual(category("Composite", "GPSPosition"), .important)
        XCTAssertEqual(category("ExifIFD", "DateTimeOriginal", "2024:01:01 10:00:00"), .important)
        XCTAssertEqual(category("IFD0", "Make"), .important)
        XCTAssertEqual(category("ExifIFD", "LensModel"), .important)
        XCTAssertEqual(category("ExifIFD", "BodySerialNumber"), .important)
        XCTAssertEqual(category("IFD0", "Artist"), .important)
        XCTAssertEqual(category("IFD0", "Software"), .important)
        XCTAssertEqual(category("XMP-xmp", "CreatorTool"), .important)
        XCTAssertEqual(category("QuickTime", "GPSCoordinates"), .important)
        XCTAssertEqual(category("Keys", "Model"), .important)
    }

    func testTechnicalFields() {
        XCTAssertEqual(category("File", "ImageWidth"), .technical)
        XCTAssertEqual(category("ICC-header", "ProfileDateTime", "2017:07:07 13:22:32"), .technical)
        XCTAssertEqual(category("IFD0", "Orientation"), .technical)
        XCTAssertEqual(category("QuickTime", "MediaTimeScale"), .technical)
        XCTAssertEqual(category("QuickTime", "CreateDate", "0000:00:00 00:00:00"), .technical)
        XCTAssertEqual(category("Matroska", "MuxingApp", "Lavf"), .technical)
        XCTAssertEqual(category("MPEG", "CopyrightFlag", "False"), .technical)
        XCTAssertEqual(category("PDF", "TaggedPDF", "Yes"), .technical)
        XCTAssertEqual(category("PDF", "PageMode", "UseNone"), .technical)
    }

    func testSecondaryFields() {
        XCTAssertEqual(category("ExifIFD", "ExposureTime"), .secondary)
        XCTAssertEqual(category("XMP-dc", "Title"), .secondary)
        XCTAssertEqual(category("File", "Comment"), .secondary)
    }

    func testAIDetection() {
        XCTAssertTrue(FieldClassifier.classify(group: "PNG", name: "Prompt", value: "{}").isAI)
        XCTAssertTrue(FieldClassifier.classify(group: "PNG", name: "Workflow", value: "{}").isAI)
        XCTAssertTrue(FieldClassifier.classify(group: "XMP-iptcExt", name: "DigitalSourceType",
                                               value: "http://cv.iptc.org/newscodes/digitalsourcetype/trainedAlgorithmicMedia").isAI)
        XCTAssertFalse(FieldClassifier.classify(group: "XMP-iptcExt", name: "DigitalSourceType",
                                                value: "http://cv.iptc.org/newscodes/digitalsourcetype/digitalCapture").isAI)
        XCTAssertTrue(FieldClassifier.classify(group: "JUMBF", name: "JUMDLabel", value: "c2pa").isAI)
        XCTAssertTrue(FieldClassifier.classify(group: "ExifIFD", name: "UserComment",
                                               value: "cat\nNegative prompt: x\nSteps: 20, Sampler: Euler").isAI)
        XCTAssertTrue(FieldClassifier.classify(group: "XMP-xmp", name: "CreatorTool", value: "Adobe Firefly").isAI)
        XCTAssertFalse(FieldClassifier.classify(group: "IFD0", name: "Software", value: "Adobe Photoshop 25.0").isAI)
    }
}

final class FileScannerTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = try TestSupport.makeTempDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testRecursiveScanSkipsHiddenAndUnsupported() throws {
        let sub = dir.appendingPathComponent("Папка с фото/вложенная", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let files = [
            dir.appendingPathComponent("a.JPG"),
            sub.appendingPathComponent("Фото отпуска 1.png"),
            sub.appendingPathComponent("clip.MOV"),
            dir.appendingPathComponent(".hidden.jpg"),
            dir.appendingPathComponent("notes.txt"),
            sub.appendingPathComponent("doc.docx"),
        ]
        for file in files { try Data("x".utf8).write(to: file) }
        let hiddenDir = dir.appendingPathComponent(".secret", isDirectory: true)
        try FileManager.default.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: hiddenDir.appendingPathComponent("inside.jpg"))

        let result = FileScanner.scan([dir])
        let names = Set(result.files.map(\.lastPathComponent))
        XCTAssertEqual(names, ["a.JPG", "Фото отпуска 1.png", "clip.MOV", "doc.docx"])
        XCTAssertEqual(result.unsupportedCount, 1)

        // Dropping a file and its folder together does not duplicate it.
        let again = FileScanner.scan([dir, files[0]])
        XCTAssertEqual(again.files.count, 4)
    }

    func testLimit() throws {
        for i in 0..<5 { try Data("x".utf8).write(to: dir.appendingPathComponent("\(i).jpg")) }
        let result = FileScanner.scan([dir], limit: 3)
        XCTAssertEqual(result.files.count, 3)
        XCTAssertTrue(result.hitLimit)
    }

    func testFormatDetection() {
        XCTAssertEqual(MediaFormat(url: URL(fileURLWithPath: "/x/A.HEIF")), .heic)
        XCTAssertEqual(MediaFormat(url: URL(fileURLWithPath: "/x/a.jpeg")), .jpeg)
        XCTAssertEqual(MediaFormat(url: URL(fileURLWithPath: "/x/a.CR3"))?.kind, .raw)
        XCTAssertNil(MediaFormat(url: URL(fileURLWithPath: "/x/a.txt")))
    }
}

final class XAttrTests: XCTestCase {
    func testReadDescribeAndRemove() throws {
        let dir = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("f.jpg")
        try Data("x".utf8).write(to: file)
        try FixtureFactory.addDownloadXattrs(to: file)

        let entries = XAttr.entries(file)
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
        XCTAssertTrue(byName["com.apple.quarantine"]?.display.contains("Safari") ?? false)
        XCTAssertTrue(byName["com.apple.metadata:kMDItemWhereFroms"]?.display.contains("https://example.com/photo.jpg") ?? false)
        XCTAssertEqual(byName["com.apple.metadata:_kMDItemUserTags"]?.display, "Secret")
        let ours = entries.filter { !$0.isSystemProtected }
        XCTAssertEqual(ours.count, 3, "\(entries.map(\.name))")
        XCTAssertTrue(ours.allSatisfy(\.isInformative))

        let remaining = XAttr.removeAll(from: file)
        XCTAssertTrue(remaining.allSatisfy { XAttr.protectedNames.contains($0) }, "left: \(remaining)")
    }
}

final class MetadataReaderTests: XCTestCase {
    private var dir: URL!
    private var reader: MetadataReader!

    override func setUpWithError() throws {
        dir = try TestSupport.makeTempDirectory()
        reader = MetadataReader(tools: try XCTUnwrap(Tools.bundled()))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testJPEGWithGPSAndCamera() async throws {
        let file = dir.appendingPathComponent("Фото с GPS.jpg")
        try FixtureFactory.makeJPEG(at: file)
        try await FixtureFactory.exiftoolWrite(["-XMP-dc:Creator=Ivan Testov", "-IPTC:City=Moscow"], file: file)
        try FixtureFactory.addDownloadXattrs(to: file)

        let metadata = try await reader.read(file)
        let gps = try XCTUnwrap(metadata.gps)
        XCTAssertEqual(gps.latitude, FixtureFactory.latitude, accuracy: 0.0001)
        XCTAssertEqual(gps.longitude, FixtureFactory.longitude, accuracy: 0.0001)
        let important = Set(metadata.important.map(\.name))
        for name in ["Make", "Model", "Artist", "Software", "DateTimeOriginal", "LensModel", "SerialNumber", "Creator", "City"] {
            XCTAssertTrue(important.contains(name), "\(name) not important; important = \(important.sorted())")
        }
        XCTAssertTrue(metadata.technical.contains { $0.name == "ImageWidth" })
        XCTAssertFalse(metadata.fields.contains { $0.group == "System" || $0.group == "ExifTool" })
        XCTAssertEqual(metadata.important.first?.category, .important)
        // GPS goes first among important fields.
        XCTAssertTrue(metadata.important.first?.name.hasPrefix("GPS") ?? false, "\(metadata.important.first?.name ?? "-")")
        XCTAssertGreaterThanOrEqual(metadata.xattrs.count, 3)
        XCTAssertGreaterThan(metadata.informativeCount, 10)
    }

    func testPNGWithComfyUIChunks() async throws {
        let file = dir.appendingPathComponent("comfy.png")
        try FixtureFactory.makeAIPNG(at: file)
        let metadata = try await reader.read(file)
        XCTAssertTrue(metadata.hasAITraces)
        let aiNames = Set(metadata.fields.filter(\.isAI).map { $0.name.lowercased() })
        XCTAssertTrue(aiNames.contains("prompt"), "\(aiNames)")
        XCTAssertTrue(aiNames.contains("workflow"), "\(aiNames)")
        XCTAssertTrue(aiNames.contains("parameters"), "\(aiNames)")
    }

    func testDocxAuthorsAndProperties() async throws {
        let file = dir.appendingPathComponent("doc.docx")
        try FixtureFactory.makeDocx(at: file)
        let metadata = try await reader.read(file)
        let values = metadata.informativeFields.map(\.value).joined(separator: " | ")
        for expected in ["Ivan Testov", "Petr Editor", "Anna Reviewer", "Testov LLC", "ALPHA-7", "Secret plan"] {
            XCTAssertTrue(values.contains(expected), "missing \(expected) in \(values)")
        }
        XCTAssertTrue(metadata.fields.contains { $0.name == "EditSessionIDs" })
    }

    func testBatchReadManyFiles() async throws {
        var urls: [URL] = []
        for i in 0..<45 {
            let url = dir.appendingPathComponent("img \(i).jpg")
            try FixtureFactory.makeJPEG(at: url, width: 64, height: 48)
            urls.append(url)
        }
        let results = await reader.read(urls)
        XCTAssertEqual(results.count, 45)
        for url in urls {
            guard case let .success(metadata)? = results[url] else { return XCTFail("no metadata for \(url.lastPathComponent)") }
            XCTAssertNotNil(metadata.gps)
        }
    }

    func testISO6709Parsing() {
        let field = MetadataField(source: .ffprobe, group: "Container", name: "location", value: "+55.7512+037.6184/",
                                  category: .important, priority: 10, isAI: false, index: 0)
        let gps = MetadataReader.findGPS(in: [field])
        XCTAssertEqual(gps?.latitude ?? 0, 55.7512, accuracy: 0.0001)
        XCTAssertEqual(gps?.longitude ?? 0, 37.6184, accuracy: 0.0001)
    }
}
