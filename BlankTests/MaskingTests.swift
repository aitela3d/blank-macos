import CoreImage
import ImageIO
import XCTest
@testable import Blank

final class MaskingTests: XCTestCase {
    private var dir: URL!
    private var tools: Tools!

    override func setUpWithError() throws {
        dir = try TestSupport.makeTempDirectory("BlankMaskTests")
        tools = try XCTUnwrap(Tools.bundled())
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testParametersStayWithinLevelAndSignsVary() {
        for level in MaskLevel.allCases {
            var positive = 0, negative = 0
            for _ in 0..<1000 {
                let params = MaskParams.random(level: level)
                XCTAssertTrue(params.isWithinLevel, "\(level): \(params)")
                if params.rotation > 0 { positive += 1 } else { negative += 1 }
            }
            XCTAssertGreaterThan(positive, 300, "\(level) signs not random")
            XCTAssertGreaterThan(negative, 300, "\(level) signs not random")
        }
    }

    /// Geometry only (same rotation/crop/scale, no tone/noise) — the "equally cropped region" for SSIM.
    private func geometryOnly(_ params: MaskParams) -> MaskParams { params.geometryOnly }

    /// Decodes from bytes in memory: an image source bound to the file would decode lazily and
    /// could read the file after it has been replaced.
    private func decode(_ url: URL) throws -> CGImage {
        let data = try Data(contentsOf: url)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary))
    }

    private func maskAndClean(_ url: URL, params: MaskParams) async throws -> FileJobResult {
        let format = try XCTUnwrap(MediaFormat(url: url))
        let cleaner = MediaCleaner(tools: tools)
        let options = CleanOptions(preset: .boom, handling: .delete, rename: false, mask: MaskRequest(level: params.level, includeVideo: true))
        let result = await cleaner.process(url: url, format: format, options: options, before: nil,
                                           transform: MaskTransform.make(params: params, tools: tools, onProgress: { _ in }))
        XCTAssertEqual(result.status, .done, "\(result.message ?? "") \(result.details ?? "")")
        return result
    }

    private func ssimAgainstReference(original: CGImage, masked: URL, params: MaskParams) throws -> Double {
        let reference = ImageMasker.process(CIImage(cgImage: original), params: geometryOnly(params), hasAlpha: false)
        let referenceImage = try ImageMasker.render(reference, colorSpace: ImageMasker.outputColorSpace(for: original),
                                                    sixteenBit: false, keepAlpha: false)
        let maskedImage = try decode(masked)
        XCTAssertLessThanOrEqual(abs(maskedImage.width - referenceImage.width), 1)
        XCTAssertLessThanOrEqual(abs(maskedImage.height - referenceImage.height), 1)
        return try XCTUnwrap(SSIM.compute(maskedImage, referenceImage))
    }

    func testSoftAndMediumKeepSSIMAbove097() async throws {
        for level in [MaskLevel.soft, .medium] {
            for ext in ["png", "jpg"] {
                let url = dir.appendingPathComponent("photo-\(level.rawValue).\(ext)")
                if ext == "jpg" { try FixtureFactory.makeJPEG(at: url, width: 1200, height: 900) } else {
                    try FixtureFactory.writeImage(try FixtureFactory.pattern(width: 1200, height: 900), to: url, type: .png)
                }
                let original = try decode(url)
                let params = MaskParams.random(level: level)
                let result = try await maskAndClean(url, params: params)
                let ssim = try ssimAgainstReference(original: original, masked: try XCTUnwrap(result.finalURL), params: params)
                print("SSIM \(level) \(ext): \(ssim)")
                XCTAssertGreaterThanOrEqual(ssim, 0.97, "\(level) \(ext): SSIM \(ssim)")
                XCTAssertLessThan(ssim, 0.9999, "\(level) \(ext): image did not change")
            }
        }
    }

    func testEveryPhotoFormatStaysValidAndClean() async throws {
        let formats: [(String, (URL) throws -> Void)] = [
            ("jpg", { try FixtureFactory.makeJPEG(at: $0, width: 640, height: 480) }),
            ("png", { try FixtureFactory.makeAIPNG(at: $0) }),
            ("heic", { try FixtureFactory.writeImage(try FixtureFactory.pattern(width: 640, height: 480), to: $0, type: .heic, properties: FixtureFactory.cameraProperties()) }),
            ("tiff", { try FixtureFactory.writeImage(try FixtureFactory.pattern(width: 640, height: 480), to: $0, type: .tiff, properties: FixtureFactory.cameraProperties()) }),
            ("avif", { try FixtureFactory.writeImage(try FixtureFactory.pattern(width: 640, height: 480), to: $0, type: .init("public.avif") ?? .heic) }),
        ]
        for (ext, make) in formats {
            let url = dir.appendingPathComponent("Маска \(ext).\(ext)")
            try make(url)
            let before = try decode(url)
            let params = MaskParams.random(level: .medium)
            let result = try await maskAndClean(url, params: params)
            let final = try XCTUnwrap(result.finalURL)
            let after = try decode(final)
            XCTAssertLessThan(after.width, before.width, ext)
            XCTAssertGreaterThan(after.width, before.width * 8 / 10, ext)
            let left = result.remaining?.informativeFields.map(\.tagKey) ?? ["?"]
            XCTAssertTrue(left.isEmpty, "\(ext) informative fields after masking: \(left)")
            XCTAssertEqual(MediaFormat(url: final), MediaFormat(url: url), "format must stay the same")
        }
    }

    func testWebPMaskingWithFFmpeg() async throws {
        let png = dir.appendingPathComponent("src.png")
        try FixtureFactory.writeImage(try FixtureFactory.pattern(width: 640, height: 480), to: png, type: .png)
        let url = dir.appendingPathComponent("photo.webp")
        try await FixtureFactory.ffmpeg(["-i", png.path, "-c:v", "libwebp", "-quality", "90", url.path])
        try await FixtureFactory.exiftoolWrite(["-XMP-dc:Creator=Ivan"], file: url)
        let result = try await maskAndClean(url, params: MaskParams.random(level: .soft))
        let final = try XCTUnwrap(result.finalURL)
        XCTAssertNotNil(ContentVerifier.imageDecodes(final))
        XCTAssertTrue(result.remaining?.informativeFields.isEmpty ?? false)
    }

    func testOrientationIsKept() async throws {
        let url = dir.appendingPathComponent("rotated.jpg")
        try FixtureFactory.makeJPEG(at: url, width: 640, height: 480, orientation: 6)
        let result = try await maskAndClean(url, params: MaskParams.random(level: .soft))
        XCTAssertEqual(result.remaining?.fields.first { $0.name == "Orientation" }?.value, "Rotate 90 CW")
    }

    func testRAWAndDocumentsAreRejected() async throws {
        let url = dir.appendingPathComponent("doc.pdf")
        try await FixtureFactory.makePDF(at: url)
        let work = try WorkArea(for: url)
        defer { work.cleanup() }
        do {
            _ = try await ImageMasker.apply(MaskParams.random(level: .soft), file: url, format: .pdf, tools: tools, work: work)
            XCTFail("PDF must not be masked")
        } catch {}
        XCTAssertFalse(MediaFormat.cr3.isMaskablePhoto)
        XCTAssertFalse(MediaFormat.dng.isMaskablePhoto)
    }

    func testVideoMaskingReencodesVideoCopiesAudio() async throws {
        try await maskVideo(.mp4)
    }

    func testVideoMaskingMPEGAnd3GP() async throws {
        try await maskVideo(.mpeg)
        try await maskVideo(.threeGP)
    }

    private func maskVideo(_ format: MediaFormat) async throws {
        let url = dir.appendingPathComponent("clip.\(format.rawValue)")
        try await FixtureFactory.makeVideo(at: url, format: format, seconds: 1)
        let audioBefore = try await audioHash(url)
        let progressBox = ProgressBox()
        let cleaner = MediaCleaner(tools: tools)
        let params = MaskParams.random(level: .medium)
        let options = CleanOptions(preset: .boom, handling: .delete, rename: false, mask: MaskRequest(level: .medium, includeVideo: true))
        let result = await cleaner.process(url: url, format: format, options: options, before: nil,
                                           transform: MaskTransform.make(params: params, tools: tools, onProgress: { progressBox.set($0) }))
        XCTAssertEqual(result.status, .done, "\(format): \(result.message ?? "") \(result.details ?? "")")
        let final = try XCTUnwrap(result.finalURL)
        let audioAfter = try await audioHash(final)
        XCTAssertEqual(audioAfter, audioBefore, "audio must be copied unchanged")
        XCTAssertTrue(result.remaining?.informativeFields.isEmpty ?? false, "\(result.remaining?.informativeFields.map(\.tagKey) ?? [])")
        let probe = try await tools.ffprobe(["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height", "-of", "csv=p=0", final.path])
        let dims = probe.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",").compactMap { Int($0) }
        XCTAssertEqual(dims.count, 2)
        XCTAssertTrue(dims.allSatisfy { $0 % 2 == 0 }, "\(dims)")
        XCTAssertTrue(dims.count == 2 && dims[0] < 320 && dims[0] > 224 && dims[1] < 240 && dims[1] > 168, "\(dims)")
        XCTAssertGreaterThan(progressBox.value, 0.5)
    }

    private func audioHash(_ url: URL) async throws -> String {
        let result = try await tools.ffmpeg(["-v", "error", "-i", url.path, "-map", "0:a", "-c", "copy", "-f", "streamhash", "-hash", "sha256", "-"])
        return result.stdoutString
    }
}

final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0.0
    var value: Double { lock.withLock { stored } }
    func set(_ v: Double) { lock.withLock { stored = max(stored, v) } }
}
