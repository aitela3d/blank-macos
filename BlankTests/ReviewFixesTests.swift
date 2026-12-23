import CoreImage
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Blank

/// Fixes of the December 2026 review: HDR photos, photos inside documents, resilient reading, quitting.
final class ReviewFixesTests: XCTestCase {
    private var dir: URL!
    private var tools: Tools!

    override func setUpWithError() throws {
        dir = try TestSupport.makeTempDirectory("BlankReviewTests")
        tools = try XCTUnwrap(Tools.bundled())
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func clean(_ url: URL, _ preset: CleanPreset = .boom, before: FileMetadata? = nil) async throws -> FileJobResult {
        let format = try XCTUnwrap(MediaFormat(url: url))
        let options = CleanOptions(preset: preset, handling: .delete, rename: false, mask: nil)
        let result = await MediaCleaner(tools: tools).process(url: url, format: format, options: options, before: before)
        XCTAssertEqual(result.status, .done, "\(result.message ?? "") \(result.details ?? "")")
        return result
    }

    private func left(_ result: FileJobResult) -> [String] {
        result.remaining?.informativeFields.map { "\($0.tagKey)=\($0.value.prefix(60))" } ?? ["nothing read"]
    }

    private func bytes(_ url: URL, contain text: String) throws -> Bool {
        try Data(contentsOf: url).range(of: Data(text.utf8)) != nil
    }

    // MARK: HDR photos

    enum HDRKind { case iso, apple }

    static func makeHDR(_ url: URL, kind: HDRKind) throws {
        let area = CGRect(x: 0, y: 0, width: 800, height: 600)
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        var base = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: area)
        var properties: [String: Any] = [
            kCGImagePropertyTIFFDictionary as String: [kCGImagePropertyTIFFArtist as String: "Ivan Testov"],
        ]
        var options: [CIImageRepresentationOption: Any] = [:]
        switch kind {
        case .iso:
            let linear = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
            let light = try XCTUnwrap(CIColor(red: 3, green: 2.5, blue: 2, colorSpace: linear))
            options[.hdrImage] = CIImage(color: light).cropped(to: CGRect(x: 100, y: 100, width: 300, height: 300)).composited(over: base)
        case .apple:
            properties[kCGImagePropertyMakerAppleDictionary as String] = ["33": 1.01, "48": 0.009]
            options[.hdrGainMapImage] = CIImage(color: CIColor(red: 0.8, green: 0.8, blue: 0.8))
                .cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
        }
        base = base.settingProperties(properties)
        let context = CIContext()
        let data = url.pathExtension == "heic"
            ? context.heifRepresentation(of: base, format: .RGBA8, colorSpace: p3, options: options)
            : context.jpegRepresentation(of: base, colorSpace: p3, options: options)
        try XCTUnwrap(data).write(to: url)
    }

    func testHDRPhotosStayHDR() async throws {
        for (name, kind) in [("iso.heic", HDRKind.iso), ("iso.jpg", .iso), ("apple.heic", .apple), ("apple.jpg", .apple)] {
            for preset in [CleanPreset.boom, .keepEssentials] {
                let url = dir.appendingPathComponent("\(preset.rawValue)-\(name)")
                try Self.makeHDR(url, kind: kind)
                let headroom = GainMap.headroom(url)
                XCTAssertGreaterThan(headroom, 1.5, "\(name) fixture is not HDR")
                let result = try await clean(url, preset)
                XCTAssertEqual(GainMap.headroom(url), headroom, accuracy: 0.05, "\(name) \(preset) lost its HDR")
                XCTAssertEqual(left(result), [], name)
                XCTAssertFalse(result.notes.contains(Phrase("clean.note.hdr.lost")))
                XCTAssertFalse(try bytes(url, contain: "Ivan Testov"), name)
            }
        }
    }

    /// Data that phones append after the photo (clips, maker data) and metadata of the second picture go.
    func testHDRTrailerKeepsOnlyTheGainMap() async throws {
        let url = dir.appendingPathComponent("trailer.jpg")
        try Self.makeHDR(url, kind: .iso)
        var data = try Data(contentsOf: url)
        data.append(Data("SEFT secret trailer of the phone".utf8))
        try data.write(to: url)
        let headroom = GainMap.headroom(url)
        _ = try await clean(url)
        XCTAssertFalse(try bytes(url, contain: "secret trailer"))
        XCTAssertEqual(GainMap.headroom(url), headroom, accuracy: 0.05)
    }

    /// Android's own HDR format: the gain map is a second JPEG described only in XMP.
    func testAndroidHDRPhotoKeepsItsGainMap() async throws {
        let map = dir.appendingPathComponent("map.jpg")
        try FixtureFactory.makeJPEG(at: map, width: 200, height: 150)
        try await FixtureFactory.exiftoolWrite(["-all=", "-XMP-hdrgm:Version=1.0", "-XMP-hdrgm:GainMapMax=1.6"], file: map)
        let mapData = try Data(contentsOf: map)
        let url = dir.appendingPathComponent("android.jpg")
        try FixtureFactory.makeJPEG(at: url)
        try await FixtureFactory.exiftoolWrite([
            "-XMP-hdrgm:Version=1.0",
            "-XMP-GContainer:ContainerDirectory=[{Item={Semantic=Primary,Mime=image/jpeg}},{Item={Semantic=GainMap,Mime=image/jpeg,Length=\(mapData.count)}}]",
        ], file: url)
        try (Data(contentsOf: url) + mapData).write(to: url)
        let result = try await clean(url)
        XCTAssertEqual(left(result), [])
        XCTAssertNil(result.remaining?.gps)
        let after = try Data(contentsOf: url)
        XCTAssertEqual(after.suffix(mapData.count), mapData, "the gain map changed or was cut off")
        XCTAssertTrue(result.remaining?.fields.contains { $0.group == "XMP-GContainer" && $0.value.contains("GainMap") } ?? false)
    }

    func testJPEGBlankingKeepsPictureAndLength() throws {
        let url = dir.appendingPathComponent("a.jpg")
        try FixtureFactory.makeJPEG(at: url)
        let before = try Data(contentsOf: url)
        XCTAssertTrue(JPEGMetadata.fields(before).contains { $0.name == "GPSPosition" && $0.value.hasPrefix("55.") })
        var blanked = [UInt8](before)
        XCTAssertEqual(JPEGMetadata.endOfImage(blanked, from: 0), before.count)
        XCTAssertGreaterThan(JPEGMetadata.blank(&blanked, from: 0), 0)
        XCTAssertEqual(blanked.count, before.count)
        XCTAssertTrue(JPEGMetadata.fields(Data(blanked)).isEmpty)
        let other = dir.appendingPathComponent("b.jpg")
        try Data(blanked).write(to: other)
        XCTAssertEqual(ContentVerifier.imageFingerprint(other), ContentVerifier.imageFingerprint(url))
        // Broken data must not crash or loop.
        for length in [0, 1, 3, 10, 200, 5000] {
            var cut = Array(blanked.prefix(length))
            JPEGMetadata.blank(&cut, from: 0)
            _ = JPEGMetadata.endOfImage(cut, from: 0)
            _ = JPEGMetadata.cleanTrailer(Data(before.prefix(length)))
        }
    }

    // MARK: Photos inside documents

    private func photoData() throws -> Data {
        let url = dir.appendingPathComponent("photo-\(UUID().uuidString).jpg")
        try FixtureFactory.makeJPEG(at: url)
        return try Data(contentsOf: url)
    }

    private func makeScanPDF(_ url: URL) throws {
        let photo = try photoData()
        let content = "q 400 0 0 300 50 400 cm /Im0 Do Q BT /F1 18 Tf 50 350 Td (Hello text) Tj ET"
        let objects: [Data] = [
            Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /XObject << /Im0 5 0 R >> /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >> /Contents 4 0 R >>".utf8),
            Data("<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream".utf8),
            Data("<< /Type /XObject /Subtype /Image /Width 800 /Height 600 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length \(photo.count) >>\nstream\n".utf8)
                + photo + Data("\nendstream".utf8),
            Data("<< /Title (Scan) /CreationDate (D:20250102030405Z) >>".utf8),
        ]
        var pdf = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, body) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf += Data("\(index + 1) 0 obj\n".utf8) + body + Data("\nendobj\n".utf8)
        }
        let xref = pdf.count
        pdf += Data("xref\n0 7\n0000000000 65535 f \n".utf8)
        for offset in offsets { pdf += Data(String(format: "%010d 00000 n \n", offset).utf8) }
        pdf += Data("trailer\n<< /Size 7 /Root 1 0 R /Info 6 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8)
        try pdf.write(to: url)
    }

    func testPhotosInsidePDF() async throws {
        let url = dir.appendingPathComponent("scan.pdf")
        try makeScanPDF(url)
        let before = try await MetadataReader(tools: tools).read(url)
        XCTAssertNotNil(before.gps, "location of the photo inside the PDF must be shown")
        XCTAssertTrue(before.fields.contains { $0.group == "PDF-Images" && $0.name == "SerialNumber" })
        let original = try Data(contentsOf: url)

        let gps = dir.appendingPathComponent("gps.pdf")
        try original.write(to: gps)
        let onlyGPS = try await clean(gps, .gpsOnly)
        XCTAssertTrue(onlyGPS.notes.contains(Phrase("clean.note.pdf.photos")), "\(onlyGPS.notes)")
        XCTAssertNil(onlyGPS.remaining?.gps)
        XCTAssertTrue(onlyGPS.remaining?.fields.contains { $0.name == "Title" && $0.value == "Scan" } ?? false)
        XCTAssertTrue(ContentVerifier.pdfPagesLookSame(original, try Data(contentsOf: gps)))

        let result = try await clean(url)
        XCTAssertEqual(left(result), [])
        XCTAssertFalse(try bytes(url, contain: "SN123456"))
        XCTAssertTrue(ContentVerifier.pdfPagesLookSame(original, try Data(contentsOf: url)))
    }

    func testPDFPageComparisonSeesALostPicture() throws {
        let url = dir.appendingPathComponent("scan.pdf")
        try makeScanPDF(url)
        let data = try Data(contentsOf: url)
        var broken = data
        let draw = try XCTUnwrap(broken.range(of: Data("/Im0 Do".utf8)))
        broken.replaceSubrange(draw, with: Data("       ".utf8))
        XCTAssertTrue(ContentVerifier.pdfPagesLookSame(data, data))
        XCTAssertFalse(ContentVerifier.pdfPagesLookSame(data, broken))
    }

    func testPDFDatesAreWrittenInUTC() {
        XCTAssertEqual(PDFCleaner.utcDateEntry("/CreationDate (D:20250102080405+05'00')"), "/CreationDate (D:20250102030405Z)")
        XCTAssertEqual(PDFCleaner.utcDateEntry("/CreationDate (D:20250101200405-0730)"), "/CreationDate (D:20250102033405Z)")
        XCTAssertEqual(PDFCleaner.utcDateEntry("/CreationDate (D:20250102030405Z)"), "/CreationDate (D:20250102030405Z)")
        XCTAssertEqual(PDFCleaner.utcDateEntry("/Title (Ivan)"), "/Title (Ivan)")
    }

    func testPhotosInsideSVG() async throws {
        let photo = try photoData()
        var base64 = photo.base64EncodedString()
        base64.insert(contentsOf: "&#10;", at: base64.index(base64.startIndex, offsetBy: 76))
        let svg = """
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="400" height="300" viewBox="0 0 400 300">
        <rect width="400" height="300" fill="#336699"/>
        <image width="200" height="150" xlink:href="data:image/jpeg;base64,\(base64)"/>
        </svg>
        """
        for preset in [CleanPreset.boom, .gpsOnly] {
            let url = dir.appendingPathComponent("\(preset.rawValue).svg")
            try Data(svg.utf8).write(to: url)
            let before = try await MetadataReader(tools: tools).read(url)
            XCTAssertNotNil(before.gps)
            let result = try await clean(url, preset)
            XCTAssertNil(result.remaining?.gps, preset.rawValue)
            if preset == .boom { XCTAssertEqual(left(result), []) }
            let pictures = DataURIImages.find(in: try Data(contentsOf: url))
            XCTAssertEqual(pictures.count, 1)
        }
    }

    func testDocxThumbnailPictureNamesAndInsertedFiles() async throws {
        let url = dir.appendingPathComponent("report.docx")
        try FixtureFactory.makeDocx(at: url)
        var items = try ZipPackage.read(url)
        let inner = dir.appendingPathComponent("inner.docx")
        try FixtureFactory.makeDocx(at: inner)
        items.append(ZipItem(path: "word/embeddings/Book1.docx", data: try Data(contentsOf: inner), isDirectory: false))
        items.append(ZipItem(path: "word/media/image1.jpeg", data: try photoData(), isDirectory: false))
        items.append(ZipItem(path: "docProps/thumbnail.jpeg", data: try photoData(), isDirectory: false))
        let picture = #"<w:p><w:r><w:drawing><wp:docPr id="1" name="Picture 1" descr="C:\Users\Ivan\Desktop\home.jpg"/><pic:cNvPr id="0" name="C:\Users\Ivan\Desktop\home.jpg"/></w:drawing></w:r></w:p>"#
        for index in items.indices where items[index].path == "word/document.xml" {
            let xml = String(decoding: items[index].data, as: UTF8.self)
                .replacingOccurrences(of: "<w:body>", with: "<w:body>" + picture)
                .replacingOccurrences(of: "<w:document ", with: #"<w:document xmlns:wp="urn:wp" xmlns:pic="urn:pic" "#)
            items[index].data = Data(xml.utf8)
        }
        for index in items.indices where items[index].path == "_rels/.rels" {
            let xml = String(decoding: items[index].data, as: UTF8.self).replacingOccurrences(
                of: "</Relationships>",
                with: #"<Relationship Id="rId99" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/thumbnail" Target="docProps/thumbnail.jpeg"/></Relationships>"#)
            items[index].data = Data(xml.utf8)
        }
        try ZipPackage.write(items, to: url)
        let before = try await MetadataReader(tools: tools).read(url)
        XCTAssertTrue(before.fields.contains { $0.name == "PictureFileNames" && $0.value.contains("Ivan") })
        XCTAssertNotNil(before.gps, "location of a photo inside the DOCX must be shown")

        let result = try await clean(url)
        XCTAssertEqual(left(result), [])
        let after = try ZipPackage.read(url)
        XCTAssertFalse(after.contains { $0.path.contains("thumbnail") })
        let rels = after.first { $0.path == "_rels/.rels" }.map { String(decoding: $0.data, as: UTF8.self) } ?? ""
        XCTAssertFalse(rels.contains("thumbnail"))
        let embedded = try XCTUnwrap(after.first { $0.path == "word/embeddings/Book1.docx" })
        let unpacked = dir.appendingPathComponent("unpacked.docx")
        try embedded.data.write(to: unpacked)
        let innerText = try ZipPackage.read(unpacked).map { String(decoding: $0.data, as: UTF8.self) }.joined()
        XCTAssertFalse(innerText.contains("Ivan Testov"), "the author of an inserted file stays")
        XCTAssertTrue(innerText.contains("Hello world."))
    }

    func testLinkedPictureKeepsOnlyItsFileName() {
        let xml = #"<Relationship Id="rId5" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="file:///C:\Users\Ivan\pics\a.jpg" TargetMode="External"/><Relationship Id="rId6" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="file:///C:/work/plan.docx" TargetMode="External"/>"#
        let out = String(decoding: OfficeRules.clean(Data(xml.utf8), path: "word/_rels/document.xml.rels"), as: UTF8.self)
        XCTAssertTrue(out.contains(#"Target="a.jpg""#), out)
        XCTAssertFalse(out.contains("Ivan"))
        XCTAssertTrue(out.contains("file:///C:/work/plan.docx"), "links in the text are the author's content")
    }

    // MARK: Reading

    /// A comment like "1e999" is printed by exiftool as a number that JSON parsers refuse.
    func testStrangeNumberDoesNotFailTheWholeBatch() async throws {
        var urls: [URL] = []
        for name in ["a", "b", "c"] {
            let url = dir.appendingPathComponent("\(name).jpg")
            try FixtureFactory.makeJPEG(at: url, width: 48, height: 32)
            urls.append(url)
        }
        try await FixtureFactory.exiftoolWrite(["-UserComment=1e999", "-ImageDescription=-1.5E+400"], file: urls[1])
        let results = await MetadataReader(tools: tools).read(urls)
        for url in urls {
            guard case let .success(metadata)? = results[url] else { XCTFail("\(url.lastPathComponent) not read"); continue }
            XCTAssertTrue(metadata.fields.contains { $0.name == "Artist" })
        }
        guard case let .success(strange)? = results[urls[1]] else { return }
        XCTAssertTrue(strange.fields.contains { $0.name == "UserComment" && $0.value == "1e999" })
        XCTAssertTrue(strange.fields.contains { $0.name == "ImageDescription" && $0.value == "-1.5E+400" })
    }

    func testNewImageModelsAreRecognised() {
        for text in ["Made with Google Nano Banana Pro", "flux-2-dev", "Seedream 4.5", "Qwen-Image-Edit", "gpt-image-1", "Sora 2", "Veo 3.1", "Kling AI"] {
            XCTAssertTrue(FieldClassifier.isAI(group: "XMP-dc", lname: "description", value: text), text)
        }
        for text in ["Sora Tanaka", "Influx 100", "Klingon dictionary", "Imagen de la playa", "a wan 2 metres tall wall", "Heat flux map"] {
            XCTAssertFalse(FieldClassifier.isAI(group: "XMP-dc", lname: "description", value: text), text)
        }
    }

    // MARK: Processes

    func testCancelledAndFailedProcessesEndCleanly() async throws {
        do {
            _ = try await ProcessRunner.run(URL(fileURLWithPath: "/nonexistent/tool"), arguments: [])
            XCTFail("must throw")
        } catch let error as ProcessError {
            guard case .launchFailed = error else { return XCTFail("\(error)") }
        }
        let ffmpeg = tools.paths.ffmpeg
        let task = Task {
            try await ProcessRunner.run(ffmpeg, arguments: ["-v", "error", "-re", "-f", "lavfi", "-i", "testsrc=d=60", "-f", "null", "-"])
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        let started = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("must be cancelled")
        } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
        do {
            _ = try await ProcessRunner.run(ffmpeg, arguments: ["-v", "error", "-re", "-f", "lavfi", "-i", "testsrc=d=60", "-f", "null", "-"], timeout: 1)
            XCTFail("must time out")
        } catch let error as ProcessError {
            guard case .timedOut = error else { return XCTFail("\(error)") }
        }
    }

    // MARK: Text

    func testDashAfterAPlaceholderIsNotADialogue() {
        XCTAssertEqual(PostProcessor.clean("⟦P1⟧ В ⟦P2⟧ — всё изменилось."), "⟦P1⟧ В ⟦P2⟧, всё изменилось.")
        XCTAssertEqual(PostProcessor.clean("⟦P1⟧ Москва — это столица."), "⟦P1⟧ Москва - это столица.")
        XCTAssertEqual(PostProcessor.clean("⟦P1⟧ Да.\n\n⟦P2⟧ — Привет, — сказал он."), "⟦P1⟧ Да.\n\n⟦P2⟧ — Привет, сказал он.")
    }

    private var options: RewriteOptions {
        let price = ModelPrice(prompt: 0.000001, completion: 0.000002)
        return RewriteOptions(primaryModel: "test/model-a", secondModel: "test/model-b", level: .medium, style: .neutral, temperature: 1,
                              systemPrompt: DefaultPrompt.system, stoplistRU: [], stoplistEN: [],
                              prices: ["test/model-a": price, "test/model-b": price])
    }

    private var blocks: [TextBlock] { [TextBlock(id: 1, role: .paragraph, text: "Первый абзац.", rewritable: true)] }

    func testTruncatedAnswerIsTriedAgain() async throws {
        MockOpenRouter.reset { $0.chatBehaviors = [.truncated, .errorInBody(502), .uppercase, .echo] }
        let outcome = try await RewriteEngine(client: MockOpenRouter.client())
            .rewritePart(blocks: blocks, before: nil, after: nil, options: options, key: "k")
        XCTAssertEqual(outcome.texts?[1], "ПЕРВЫЙ АБЗАЦ.")
        XCTAssertEqual(MockOpenRouter.chatCalls.count, 4)
        XCTAssertEqual(outcome.cost, 0.003, accuracy: 1e-9, "a cut-off answer is paid for too")
    }

    func testMoneySpentBeforeAFailureIsReported() async throws {
        MockOpenRouter.reset { $0.chatBehaviors = [.uppercase, .http(402)] }
        do {
            _ = try await RewriteEngine(client: MockOpenRouter.client())
                .rewritePart(blocks: blocks, before: nil, after: nil, options: options, key: "k")
            XCTFail("402 must stop")
        } catch let error as PartInterrupted {
            XCTAssertEqual(error.cost, 0.001, accuracy: 1e-9)
            XCTAssertEqual(error.underlying as? OpenRouterError, .insufficientCredits)
        }
    }

    func testForbiddenIsNotReportedAsAWrongKey() {
        XCTAssertEqual(OpenRouterClient.error(code: 403, message: "Key limit exceeded"), .badRequest("Key limit exceeded"))
        XCTAssertEqual(OpenRouterClient.error(code: 401, message: ""), .invalidKey)
    }
}

/// The list and the buttons.
@MainActor
final class MediaListTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = try TestSupport.makeTempDirectory("BlankListTests")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeModel() async throws -> MediaViewModel {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BlankListTests-\(UUID().uuidString)"))
        let settings = SettingsStore(defaults: defaults)
        settings.originalHandling = .delete
        settings.renameFiles = false
        let tools = ToolsModel()
        await tools.runCheck()
        return MediaViewModel(tools: tools, settings: settings)
    }

    private func add(_ names: [String], to model: MediaViewModel) async throws {
        let expected = model.items.count + names.count
        for name in names { try FixtureFactory.makeJPEG(at: dir.appendingPathComponent(name), width: 48, height: 32) }
        model.add(urls: names.map { dir.appendingPathComponent($0) })
        try await wait { model.items.count == expected && model.items.allSatisfy { !$0.isLoading } }
    }

    private func wait(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(60)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    func testButtonsActOnEverythingThatWasDropped() async throws {
        let model = try await makeModel()
        try await add(["1.jpg"], to: model)
        XCTAssertEqual(model.focusedItem?.name, "1.jpg", "a single file is shown at once")
        try await add(["2.jpg", "3.jpg"], to: model)
        XCTAssertEqual(model.targetItems.count, 3)
        model.clean(.boom)
        try await wait { !model.isProcessing }
        XCTAssertEqual(model.summary?.done, 3)
        XCTAssertTrue(model.items.allSatisfy { $0.metadata?.informativeCount == 0 })
    }

    /// The picture was rotated by another program after it was added: the new orientation must survive.
    func testFileChangedAfterAddingIsReadAgain() async throws {
        let model = try await makeModel()
        try await add(["1.jpg"], to: model)
        try FixtureFactory.makeJPEG(at: dir.appendingPathComponent("1.jpg"), width: 48, height: 32, orientation: 6)
        model.clean(.boom)
        try await wait { !model.isProcessing }
        XCTAssertEqual(model.items.first?.metadata?.fields.first { $0.name == "Orientation" }?.value, "Rotate 90 CW")
    }

    func testStopAndWaitLeavesEveryFileWhole() async throws {
        let model = try await makeModel()
        let names = (0..<30).map { "\($0).jpg" }
        try await add(names, to: model)
        var finished = false
        model.onRunFinished = { finished = true }
        model.clean(.boom)
        try await wait { model.progressDone >= 2 }
        await model.stopAndWait()
        XCTAssertTrue(finished)
        XCTAssertFalse(model.isProcessing)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)), Set(names), "files lost or left over")
        for name in names {
            XCTAssertNotNil(ContentVerifier.imageFingerprint(dir.appendingPathComponent(name)), name)
        }
    }
}
