import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Blank

/// Boom on every supported format: 0 informative fields left, the file still opens, and the
/// content is bit-identical (decoded pixels for photos/RAW, packet hashes for video/audio,
/// text for documents). File names contain spaces and Cyrillic.
final class FormatMatrixTests: XCTestCase {
    private var dir: URL!
    private var tools: Tools!
    private var cleaner: MediaCleaner!

    override func setUpWithError() throws {
        dir = try TestSupport.makeTempDirectory("BlankFormatTests")
        tools = try XCTUnwrap(Tools.bundled())
        cleaner = MediaCleaner(tools: tools)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Fixtures

    private let personal = [
        "-XMP-dc:Creator=Ivan Testov", "-XMP-dc:Description=Секретный отпуск", "-XMP-xmp:CreatorTool=TestTool 1.0",
        "-XMP-photoshop:City=Moscow",
    ]

    private func makeFixture(_ format: MediaFormat) async throws -> URL {
        let url = dir.appendingPathComponent("Файл с метаданными \(format.rawValue).\(format.rawValue)")
        let pattern = try FixtureFactory.pattern(width: 480, height: 360)
        switch format {
        case .jpeg:
            try FixtureFactory.makeJPEG(at: url, width: 480, height: 360)
            try await FixtureFactory.exiftoolWrite(personal, file: url)
        case .png:
            try FixtureFactory.makeAIPNG(at: url)
        case .heic, .tiff, .avif:
            let type: UTType = format == .heic ? .heic : format == .tiff ? .tiff : (UTType("public.avif") ?? .heic)
            var props = FixtureFactory.cameraProperties()
            if format == .avif { props[kCGImageDestinationLossyCompressionQuality] = 0.9 }
            try FixtureFactory.writeImage(pattern, to: url, type: type, properties: props)
            try await FixtureFactory.exiftoolWrite(personal + ["-Artist=Ivan Testov", "-GPSLatitude=55.75", "-GPSLatitudeRef=N"], file: url)
        case .gif:
            try FixtureFactory.writeImage(pattern, to: url, type: .gif)
            try await FixtureFactory.exiftoolWrite(personal + ["-Comment=made at home"], file: url)
        case .webp:
            let png = dir.appendingPathComponent("src-\(UUID().uuidString).png")
            try FixtureFactory.writeImage(pattern, to: png, type: .png)
            try await FixtureFactory.ffmpeg(["-i", png.path, "-c:v", "libwebp", "-quality", "90", url.path])
            try? FileManager.default.removeItem(at: png)
            try await FixtureFactory.exiftoolWrite(personal + ["-Artist=Ivan Testov", "-Make=TestMake", "-GPSLatitude=55.75", "-GPSLatitudeRef=N"], file: url)
        case .bmp:
            try FixtureFactory.writeImage(pattern, to: url, type: .bmp)
        case .svg:
            try FixtureFactory.makeSVG(at: url)
        case .dng, .cr2, .cr3, .nef, .arw, .raf, .orf, .rw2:
            let samples = TestSupport.repoRoot.appendingPathComponent("TestFixtures/raw")
            let names = try FileManager.default.contentsOfDirectory(atPath: samples.path)
            let name = try XCTUnwrap(names.first { $0.lowercased().hasSuffix(".\(format.rawValue)") }, "no \(format) sample — run scripts/fetch_raw_fixtures.sh")
            try FileManager.default.copyItem(at: samples.appendingPathComponent(name), to: url)
            try await FixtureFactory.exiftoolWrite(["-GPSLatitude=55.75", "-GPSLatitudeRef=N", "-GPSLongitude=37.6", "-GPSLongitudeRef=E",
                                                    "-Artist=Ivan Testov", "-Copyright=Ivan Testov", "-XMP-dc:Creator=Ivan Testov"], file: url)
        case .mp4, .mov, .m4v, .mkv, .webm, .avi, .mpeg, .threeGP:
            try await FixtureFactory.makeVideo(at: url, format: format)
        case .mp3, .m4a, .wav, .flac, .ogg, .opus, .aiff:
            try await FixtureFactory.makeAudio(at: url, format: format)
            if format == .mp3 {
                // Add cover art to check that it is removed.
                let cover = dir.appendingPathComponent("cover-\(UUID().uuidString).jpg")
                try FixtureFactory.makeJPEG(at: cover, width: 64, height: 64)
                let withCover = dir.appendingPathComponent("cover-\(UUID().uuidString).mp3")
                try await FixtureFactory.ffmpeg(["-i", url.path, "-i", cover.path, "-map", "0", "-map", "1", "-c", "copy",
                                                 "-id3v2_version", "3", "-metadata:s:v", "title=Album cover", withCover.path])
                try FileManager.default.removeItem(at: url)
                try FileManager.default.moveItem(at: withCover, to: url)
            }
        case .pdf:
            try await FixtureFactory.makePDF(at: url)
        case .docx:
            try FixtureFactory.makeDocx(at: url)
        case .xlsx, .pptx:
            try await makeOfficeFile(format, at: url)
        case .otherPhoto, .otherRaw, .otherVideo, .otherAudio:
            throw XCTSkip("not cleaned, see ConvertTests")
        }
        try FixtureFactory.addDownloadXattrs(to: url)
        return url
    }

    private func makeOfficeFile(_ format: MediaFormat, at url: URL) async throws {
        let photo = dir.appendingPathComponent("photo-\(UUID().uuidString).jpg")
        try FixtureFactory.makeJPEG(at: photo, width: 300, height: 200)
        let workbook = format == .xlsx ? url : dir.appendingPathComponent("book-\(UUID().uuidString).xlsx")
        try FixtureFactory.makeXlsx(at: workbook, photo: Data(contentsOf: photo))
        guard format == .pptx else { return }
        let video = dir.appendingPathComponent("clip-\(UUID().uuidString).mp4")
        try await FixtureFactory.makeVideo(at: video, format: .mp4)
        try FixtureFactory.makePptx(at: url, photo: Data(contentsOf: photo), video: Data(contentsOf: video), workbook: Data(contentsOf: workbook))
    }

    // MARK: - Content checks

    private enum Content: Equatable {
        case image(ContentVerifier.ImageFingerprint)
        case streams([String])
        case pdf(ContentVerifier.PDFFingerprint)
        case office(ContentVerifier.OfficeFingerprint)
    }

    private func content(_ url: URL, _ format: MediaFormat) async throws -> Content {
        if format == .svg {
            let data = try Data(contentsOf: url)
            let rendered = await MainActor.run { ContentVerifier.svgFingerprint(data) }
            return .image(try XCTUnwrap(rendered, "SVG does not render"))
        }
        switch format.kind {
        case .photo, .raw: return .image(try XCTUnwrap(ContentVerifier.imageFingerprint(url), "\(format) does not decode"))
        case .video, .audio: return .streams(try await FFmpegCleaner.streamHashes(url, format: format, tools: tools))
        case .document:
            if format == .pdf { return .pdf(try XCTUnwrap(ContentVerifier.pdfFingerprint(url))) }
            return .office(try XCTUnwrap(ContentVerifier.officeFingerprint(url, format: format)))
        }
    }

    private func boom(_ format: MediaFormat) async throws {
        let url = try await makeFixture(format)
        let before = try await MetadataReader(tools: tools).read(url)
        // MPEG program streams cannot hold metadata: only the download attributes are there.
        if format != .mpeg {
            XCTAssertGreaterThan(before.informativeCount, 0, "\(format): fixture has no metadata")
        }
        assertTranslated(before, format)
        let contentBefore = try await content(url, format)

        let options = CleanOptions(preset: .boom, handling: .delete, rename: true, mask: nil)
        let result = await cleaner.process(url: url, format: format, options: options, before: before)
        XCTAssertEqual(result.status, .done, "\(format): \(result.message ?? "") \(result.details ?? "")")
        let final = try XCTUnwrap(result.finalURL, "\(format)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "\(format): original still there")
        XCTAssertEqual(final.pathExtension, format == .jpeg ? "jpeg" : format.rawValue)

        let remaining = try XCTUnwrap(result.remaining)
        assertTranslated(remaining, format)
        let left = remaining.informativeFields.map { "\($0.tagKey)=\($0.value.prefix(50))" }
        XCTAssertTrue(left.isEmpty, "\(format): informative fields left: \(left)")
        XCTAssertTrue(remaining.removableXattrs.isEmpty, "\(format): xattrs left: \(remaining.removableXattrs.map(\.name))")
        XCTAssertNil(remaining.gps, "\(format): GPS left")
        let contentAfter = try await content(final, format)
        XCTAssertEqual(contentAfter, contentBefore, "\(format): content changed")

        // Finder dates were reset to now.
        let values = try final.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        XCTAssertLessThan(abs(values.contentModificationDate?.timeIntervalSinceNow ?? 999), 120, "\(format) modification date")
        XCTAssertLessThan(abs(values.creationDate?.timeIntervalSinceNow ?? 999), 120, "\(format) creation date")
    }

    /// Every field and remark that the panel shows has words in both languages (names invented by the user stay).
    private func assertTranslated(_ metadata: FileMetadata, _ format: MediaFormat) {
        let dictionary = FieldDictionary.shared
        let own = metadata.fields.filter { !$0.group.hasSuffix("-Custom") }
        for language in AppLanguage.allCases {
            let missing = Set(own.filter { dictionary.knownName($0.name, group: $0.group, language: language) == nil }.map(\.tagKey))
            XCTAssertTrue(missing.isEmpty, "\(format): no \(language) name: \(missing.sorted())")
        }
        let raw = metadata.warnings.filter { dictionary.remark($0, language: .ru) == L("media.tool.remark", $0) }
        XCTAssertTrue(raw.isEmpty, "\(format): remarks without a translation: \(raw)")
        let russian = own.filter { dictionary.value($0.value, name: $0.name, group: $0.group, source: $0.source, language: .en)
            .range(of: "[А-Яа-я]", options: .regularExpression) != nil && $0.value.range(of: "[А-Яа-я]", options: .regularExpression) == nil }
        XCTAssertTrue(russian.isEmpty, "\(format): Russian words in English: \(russian.map(\.tagKey))")
    }

    /// QuickTime repeats the frame size for pixels that are not square: that is geometry, not information left in the file.
    func testFrameGeometryOfAVideoIsNotInformation() async throws {
        let url = dir.appendingPathComponent("wide.mov")
        try await FixtureFactory.ffmpeg(["-f", "lavfi", "-i", "testsrc2=duration=1:size=320x240:rate=25", "-vf", "setsar=16/11", "-c:v", "libx264",
                                         "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-metadata", "title=Secret", url.path])
        let before = try await MetadataReader(tools: tools).read(url)
        XCTAssertNotNil(before.fields.first { $0.name == "CleanApertureDimensions" })
        let options = CleanOptions(preset: .boom, handling: .delete, rename: true, mask: nil)
        let result = await cleaner.process(url: url, format: .mov, options: options, before: before)
        XCTAssertEqual(result.status, .done, result.details ?? "")
        XCTAssertEqual(try XCTUnwrap(result.remaining).informativeFields.map(\.tagKey), [])
    }

    /// A picture from an AI generator: its C2PA signature is shown in words, marked as AI and removed.
    func testSignatureOfAnAIGeneratorIsNamedAndRemoved() async throws {
        let url = dir.appendingPathComponent("ai.jpg")
        try FileManager.default.copyItem(at: TestSupport.repoRoot.appendingPathComponent("TestFixtures/ai/c2pa.jpg"), to: url)
        let before = try await MetadataReader(tools: tools).read(url)
        assertTranslated(before, .jpeg)
        XCTAssertTrue(before.hasAITraces)
        let made = try XCTUnwrap(before.fields.first { $0.name == "ActionsDigitalSourceType" })
        let dictionary = FieldDictionary.shared
        XCTAssertEqual(dictionary.value(made.value, name: made.name, group: made.group, source: made.source, language: .ru), "Создано ИИ")
        XCTAssertEqual(dictionary.value(made.value, name: made.name, group: made.group, source: made.source, language: .en), "Created by AI")
        XCTAssertEqual(before.fields.first { $0.name == "AllActionsIncluded" }?.value, "True")
        let options = CleanOptions(preset: .boom, handling: .delete, rename: true, mask: nil)
        let result = await cleaner.process(url: url, format: .jpeg, options: options, before: before)
        XCTAssertEqual(result.status, .done, result.details ?? "")
        let left = try XCTUnwrap(result.remaining).fields.filter { ["JUMBF", "CBOR"].contains($0.group) }.map(\.tagKey)
        XCTAssertTrue(left.isEmpty, "\(left)")
    }

    // One test per format so failures point at the format.
    func testBoomJPEG() async throws { try await boom(.jpeg) }
    func testBoomPNG() async throws { try await boom(.png) }
    func testBoomHEIC() async throws { try await boom(.heic) }
    func testBoomWebP() async throws { try await boom(.webp) }
    func testBoomTIFF() async throws { try await boom(.tiff) }
    func testBoomGIF() async throws { try await boom(.gif) }
    func testBoomAVIF() async throws { try await boom(.avif) }
    func testBoomBMP() async throws { try await boom(.bmp) }
    func testBoomDNG() async throws { try await boom(.dng) }
    func testBoomCR2() async throws { try await boom(.cr2) }
    func testBoomCR3() async throws { try await boom(.cr3) }
    func testBoomNEF() async throws { try await boom(.nef) }
    func testBoomARW() async throws { try await boom(.arw) }
    func testBoomRAF() async throws { try await boom(.raf) }
    func testBoomORF() async throws { try await boom(.orf) }
    func testBoomRW2() async throws { try await boom(.rw2) }
    func testBoomMP4() async throws { try await boom(.mp4) }
    func testBoomMOV() async throws { try await boom(.mov) }
    func testBoomM4V() async throws { try await boom(.m4v) }
    func testBoomMKV() async throws { try await boom(.mkv) }
    func testBoomWebM() async throws { try await boom(.webm) }
    func testBoomAVI() async throws { try await boom(.avi) }
    func testBoomMP3() async throws { try await boom(.mp3) }
    func testBoomM4A() async throws { try await boom(.m4a) }
    func testBoomSVG() async throws { try await boom(.svg) }
    func testBoomMPEG() async throws { try await boom(.mpeg) }
    func testBoom3GP() async throws { try await boom(.threeGP) }
    func testBoomWAV() async throws { try await boom(.wav) }
    func testBoomFLAC() async throws { try await boom(.flac) }
    func testBoomOGG() async throws { try await boom(.ogg) }
    func testBoomOpus() async throws { try await boom(.opus) }
    func testBoomAIFF() async throws { try await boom(.aiff) }
    func testBoomPDF() async throws { try await boom(.pdf) }
    func testBoomDOCX() async throws { try await boom(.docx) }
    func testBoomXLSX() async throws { try await boom(.xlsx) }
    func testBoomPPTX() async throws { try await boom(.pptx) }

    // MARK: - Presets on more formats

    private func gpsOnly(_ format: MediaFormat) async throws {
        let url = try await makeFixture(format)
        let before = try await MetadataReader(tools: tools).read(url)
        XCTAssertTrue(before.fields.contains(where: FieldClassifier.isLocation), "\(format): fixture has no GPS")
        let options = CleanOptions(preset: .gpsOnly, handling: .delete, rename: false, mask: nil)
        let result = await cleaner.process(url: url, format: format, options: options, before: before)
        XCTAssertEqual(result.status, .done, "\(format): \(result.details ?? "")")
        let remaining = try XCTUnwrap(result.remaining)
        let location = remaining.fields.filter(FieldClassifier.isLocation).map(\.tagKey)
        XCTAssertTrue(location.isEmpty, "\(format): location left \(location)")
        XCTAssertGreaterThan(remaining.informativeCount, 0, "\(format): other fields must stay")
    }

    func testGPSOnlyMOV() async throws { try await gpsOnly(.mov) }
    func testGPSOnlyMKV() async throws { try await gpsOnly(.mkv) }
    func testGPSOnlyOGG() async throws { try await gpsOnly(.ogg) }
    func testGPSOnlyOpus() async throws { try await gpsOnly(.opus) }
    func testGPSOnlyFLAC() async throws { try await gpsOnly(.flac) }
    func testGPSOnlyNEF() async throws { try await gpsOnly(.nef) }
    func testGPSOnlyRAF() async throws { try await gpsOnly(.raf) }
    func testGPSOnlyHEIC() async throws { try await gpsOnly(.heic) }

    func testKeepEssentialsRAWKeepsDateAndCamera() async throws {
        let url = try await makeFixture(.cr2)
        let options = CleanOptions(preset: .keepEssentials, handling: .delete, rename: false, mask: nil)
        let result = await cleaner.process(url: url, format: .cr2, options: options, before: nil)
        XCTAssertEqual(result.status, .done, result.details ?? "")
        let remaining = try XCTUnwrap(result.remaining)
        XCTAssertNil(remaining.gps)
        XCTAssertTrue(remaining.fields.contains { $0.name == "DateTimeOriginal" })
        XCTAssertTrue(remaining.fields.contains { $0.name == "Model" })
        XCTAssertFalse(remaining.informativeFields.contains { $0.name == "Artist" || $0.name.contains("Serial") },
                       "\(remaining.informativeFields.map(\.tagKey))")
    }

    func testKeepEssentialsMP4KeepsCreationDate() async throws {
        let url = try await makeFixture(.mov)
        let options = CleanOptions(preset: .keepEssentials, handling: .delete, rename: false, mask: nil)
        let result = await cleaner.process(url: url, format: .mov, options: options, before: nil)
        XCTAssertEqual(result.status, .done, result.details ?? "")
        let remaining = try XCTUnwrap(result.remaining)
        XCTAssertNil(remaining.gps)
        XCTAssertTrue(remaining.fields.contains { $0.name == "CreateDate" && !FieldClassifier.isZeroDate($0.value) },
                      "\(remaining.fields.map { "\($0.tagKey)=\($0.value)" })")
        XCTAssertFalse(remaining.fields.contains { $0.value.contains("Ivan Testov") })
    }
}
