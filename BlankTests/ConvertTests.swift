import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Blank

/// Shared parts of the converter tests (three classes, so that they can run at the same time).
class ConvertTestCase: XCTestCase {
    var dir = URL(fileURLWithPath: "/")
    var tools = Tools(paths: ToolPaths(root: URL(fileURLWithPath: "/")))

    override func setUpWithError() throws {
        dir = try TestSupport.makeTempDirectory("ConvertTests")
        tools = try XCTUnwrap(Tools.bundled())
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    // MARK: - Helpers

    func folder(_ name: String) throws -> URL {
        let url = dir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func request(_ target: ConvertTarget, quality: ConvertQuality = .high, codec: VideoCodec = .auto, keep: Bool = false,
                         folder: URL? = nil) -> ConvertRequest {
        ConvertRequest(photo: target, video: target, audio: target, codec: codec, quality: quality, removeMetadata: !keep, folder: folder)
    }

    @discardableResult
    func convert(_ url: URL, _ request: ConvertRequest, file: StaticString = #filePath, line: UInt = #line) async throws -> (url: URL, notes: [Phrase]) {
        let format = try XCTUnwrap(MediaFormat(url: url), "unknown \(url.lastPathComponent)", file: file, line: line)
        let result = await FileConverter(tools: tools).convert(url, format: format, request: request)
        guard result.status == .converted, let new = result.finalURL else {
            XCTFail("\(url.lastPathComponent) → \(request.photo.label): \(result.message ?? "") \(result.details ?? "")", file: file, line: line)
            throw XCTSkip("not converted")
        }
        return (new, result.notes)
    }

    /// All pairs, several at a time; collects the problems.
    func matrix(_ sources: [(String, URL)], _ targets: [ConvertTarget], out: URL,
                        check: @escaping @Sendable (URL, URL, ConvertTarget) async throws -> String?) async -> [String] {
        let tools = tools
        var jobs: [(String, URL, ConvertTarget)] = []
        for (name, url) in sources { for target in targets { jobs.append((name, url, target)) } }
        return await withTaskGroup(of: String?.self) { group in
            var problems: [String] = []
            var next = 0
            func add() {
                guard next < jobs.count else { return }
                let (name, url, target) = jobs[next]
                let place = out.appendingPathComponent("\(next)")
                next += 1
                group.addTask {
                    let title = "\(name) → \(target.label)"
                    guard let format = MediaFormat(url: url) else { return "\(title): unknown input" }
                    try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
                    let request = ConvertRequest(photo: target, video: target, audio: target, folder: place)
                    let result = await FileConverter(tools: tools).convert(url, format: format, request: request)
                    if result.status == .skipped, target.sameFormatExtensions.contains(url.pathExtension) { return nil }
                    guard result.status == .converted, let new = result.finalURL else {
                        return "\(title): \(result.message ?? "") \(result.details ?? "")"
                    }
                    do {
                        return try await check(url, new, target).map { "\(title): \($0)" }
                    } catch {
                        return "\(title): \(error)"
                    }
                }
            }
            for _ in 0..<6 { add() }
            for await problem in group {
                if let problem { problems.append(problem) }
                add()
            }
            return problems
        }
    }

    /// One frame of a video or picture as 48×48 pixels.
    static func frame(_ url: URL, at seconds: Double, tools: Tools) async throws -> [UInt8] {
        let png = FileManager.default.temporaryDirectory.appendingPathComponent("frame-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: png) }
        let result = try await tools.ffmpeg(["-v", "error", "-i", url.path, "-ss", "\(seconds)", "-frames:v", "1", "-update", "1", "-y", png.path])
        guard result.succeeded, let source = CGImageSourceCreateWithURL(png as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let pixels = ImageConverter.thumbnail(image) else {
            throw CleanError(.plain("no frame"), details: result.stderrString)
        }
        return pixels
    }

    static func difference(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count, !a.isEmpty else { return 255 }
        return zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } / a.count
    }

    static func pixels(_ url: URL) throws -> [UInt8] {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        // The upright picture as macOS shows it.
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 1000] as CFDictionary
        let image = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), options))
        return try XCTUnwrap(ImageConverter.thumbnail(image))
    }

    func size(_ url: URL) throws -> [Int] {
        let size = try XCTUnwrap(ContentVerifier.imageDecodes(url))
        return [size.width, size.height]
    }
}

/// Pictures: every format into every other, rotation, color, HDR, RAW, animations; saving.
final class ConvertPictureTests: ConvertTestCase {
    func testEveryPictureFormatIntoEveryOther() async throws {
        let base = dir.appendingPathComponent("base.png")
        try FixtureFactory.writeImage(try FixtureFactory.pattern(width: 300, height: 200), to: base, type: .png)
        let reference = try Self.pixels(base)
        let first = try folder("first")
        var sources: [(String, URL)] = [("PNG", base)]
        for target in ConvertTarget.photo where target != .png {
            let new = try await convert(base, request(target, folder: first)).url
            // APNG has the extension of PNG: a folder of its own.
            sources.append((target.label, new))
        }
        let svg = dir.appendingPathComponent("drawing.svg")
        try FixtureFactory.makeSVG(at: svg)
        let inputs = sources.filter { $0.0 != "PDF" } + [("SVG", svg)]
        let targets = ConvertTarget.photo
        let problems = await matrix(inputs, targets, out: try folder("out")) { source, new, target in
            guard source.pathExtension != "svg", ![.pdf, .ico, .icns].contains(target), CGImageSourceCreateWithURL(new as CFURL, nil) != nil,
                  !["ico", "icns"].contains(source.pathExtension), ![.ppm, .pcx, .sgi, .qoi].contains(target) else { return nil }
            let difference = Self.difference(reference, try Self.pixels(new))
            return difference > 8 ? "looks different: \(difference)" : nil
        }
        XCTAssertTrue(problems.isEmpty, "\(problems.count) problems:\n" + problems.joined(separator: "\n"))
    }

    func testRotatedPhotosStayUpright() async throws {
        for orientation in 1...8 {
            let url = dir.appendingPathComponent("o\(orientation).jpg")
            try FixtureFactory.makeJPEG(at: url, width: 400, height: 300, orientation: orientation)
            let expected = try Self.pixels(url)
            for target in [ConvertTarget.png, .heic, .webp] {
                let new = try await convert(url, request(target)).url
                XCTAssertEqual(try size(new), orientation >= 5 ? [300, 400] : [400, 300])
                XCTAssertLessThan(Self.difference(expected, try Self.pixels(new)), 5, "orientation \(orientation) → \(target)")
            }
        }
    }

    func testTransparencyBecomesWhiteOnlyWhereItMust() async throws {
        let url = dir.appendingPathComponent("logo.png")
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 50, height: 100))
        try FixtureFactory.writeImage(try XCTUnwrap(context.makeImage()), to: url, type: .png)
        for target in ConvertTarget.photo where ![.png, .pdf, .ppm, .pcx, .sgi, .qoi, .apng].contains(target) {
            let new = try await convert(url, request(target)).url
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(new as CFURL, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            // Read the right half: transparent, or white.
            let probe = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let side = CGFloat(image.width)
            probe.draw(image, in: CGRect(x: -side * 0.75, y: -side * 0.5, width: side, height: side))
            let pixel = try XCTUnwrap(probe.data).bindMemory(to: UInt8.self, capacity: 4)
            if ImageConverter.traits(target).alpha {
                XCTAssertLessThan(pixel[3], 10, "\(target) must stay transparent")
            } else {
                XCTAssertGreaterThan(pixel[0], 245, "\(target) must be white")
                XCTAssertGreaterThan(pixel[1], 245, "\(target) must be white")
            }
        }
    }

    func testRAWPhotosAreDeveloped() async throws {
        let raw = TestSupport.repoRoot.appendingPathComponent("TestFixtures/raw")
        let files = try FileManager.default.contentsOfDirectory(at: raw, includingPropertiesForKeys: nil).filter { MediaFormat(url: $0) != nil }
        XCTAssertGreaterThanOrEqual(files.count, 8)
        for file in files {
            let new = try await convert(file, request(.jpeg, folder: dir)).url
            XCTAssertGreaterThan(try size(new)[0], 2900, file.lastPathComponent)
        }
        let deep = try await convert(files[0], request(.tiff, folder: dir)).url
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(deep as CFURL, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(source, 0, nil)?.bitsPerComponent, 16)
    }

    func testHDRPhotosStayHDR() async throws {
        let base = dir.appendingPathComponent("hdr.heic")
        try ReviewFixesTests.makeHDR(base, kind: .apple)
        let before = GainMap.headroom(base)
        XCTAssertGreaterThan(before, 1.5)
        let jpeg = try await convert(base, request(.jpeg)).url
        XCTAssertEqual(GainMap.headroom(jpeg), before, accuracy: 0.1)
        let back = try await convert(jpeg, request(.heic)).url
        XCTAssertEqual(GainMap.headroom(back), before, accuracy: 0.1)
        XCTAssertEqual(back.lastPathComponent, "hdr 2.heic")
        let png = try await convert(base, request(.png))
        XCTAssertEqual(png.notes, [Phrase("clean.note.hdr.lost")])
    }

    func testWideColorIsKeptOrConverted() async throws {
        let url = dir.appendingPathComponent("p3.png")
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(try XCTUnwrap(CGColor(colorSpace: space, components: [0.2, 0.8, 0.3, 1])))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        try FixtureFactory.writeImage(try XCTUnwrap(context.makeImage()), to: url, type: .png)
        let expected = try Self.pixels(url)
        for target in [ConvertTarget.jpeg, .heic, .avif, .tiff, .webp, .bmp, .tga, .jp2, .psd] {
            let new = try await convert(url, request(target)).url
            XCTAssertLessThan(Self.difference(expected, try Self.pixels(new)), 4, "\(target)")
            let image = try XCTUnwrap(CGImageSourceCreateWithURL(new as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
            if [.jpeg, .heic, .tiff].contains(target) { XCTAssertEqual(image.colorSpace?.name, CGColorSpace.displayP3, "\(target)") }
        }
    }

    func testAnimationsKeepFramesAndTime() async throws {
        let gif = dir.appendingPathComponent("move.gif")
        try await FixtureFactory.ffmpeg(["-f", "lavfi", "-i", "testsrc2=duration=2:size=161x121:rate=10", gif.path])
        for target in [ConvertTarget.webp, .apng] {
            let new = try await convert(gif, request(target)).url
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(new as CFURL, nil))
            XCTAssertGreaterThanOrEqual(CGImageSourceGetCount(source), 19, "\(target)")
            XCTAssertLessThanOrEqual(CGImageSourceGetCount(source), 21, "\(target)")
            let back = try await convert(new, request(.gif)).url
            XCTAssertTrue(Animation.isAnimated(back))
        }
        for target in [ConvertTarget.mp4, .mov, .webm] {
            let new = try await convert(gif, request(target)).url
            let probe = try await MediaProbe.read(new, tools: tools)
            XCTAssertEqual(probe.duration, 2, accuracy: 0.25, "\(target)")
            let difference = Self.difference(try await Self.frame(gif, at: 1, tools: tools), try await Self.frame(new, at: 1, tools: tools))
            XCTAssertLessThan(difference, 8, "\(target)")
        }
        let still = try await convert(gif, request(.jpeg))
        XCTAssertEqual(still.notes, [Phrase("convert.note.first.frame", 20)])
        // A photo cannot become a video.
        let photo = dir.appendingPathComponent("photo.jpg")
        try FixtureFactory.makeJPEG(at: photo, width: 100, height: 80)
        let refused = await FileConverter(tools: tools).convert(photo, format: .jpeg, request: request(.mp4))
        XCTAssertEqual(refused.message, L("convert.error.still"))
    }

    func testAllPagesOfATIFFGoIntoAPDF() async throws {
        let url = dir.appendingPathComponent("scan.tiff")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 3, nil))
        for seed in 1...3 { CGImageDestinationAddImage(destination, try FixtureFactory.pattern(width: 200, height: 300, seed: UInt32(seed)), nil) }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let pdf = try await convert(url, request(.pdf)).url
        XCTAssertEqual(CGPDFDocument(pdf as CFURL)?.numberOfPages, 3)
        let metadata = try await MetadataReader(tools: tools).read(pdf)
        XCTAssertEqual(metadata.informativeCount, 0, metadata.fields.map(\.name).joined(separator: " "))
        let png = try await convert(url, request(.png))
        XCTAssertEqual(png.notes, [Phrase("convert.note.first.page", 3)])
    }

    func testOriginalsAndExistingFilesAreNeverTouched() async throws {
        let photo = dir.appendingPathComponent("50% скидка — фото.v2.jpg")
        try FixtureFactory.makeJPEG(at: photo, width: 200, height: 150)
        let before = SHA256.hash(data: try Data(contentsOf: photo)).description
        let occupied = dir.appendingPathComponent("50% скидка — фото.v2.png")
        try Data("mine".utf8).write(to: occupied)
        let new = try await convert(photo, request(.png)).url
        XCTAssertEqual(new.lastPathComponent, "50% скидка — фото.v2 2.png")
        XCTAssertEqual(try Data(contentsOf: occupied), Data("mine".utf8))
        XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: photo)).description, before)

        // Many files of the same name at once.
        let same = try folder("same"), tools = tools
        for ext in ["jpg", "png", "heic", "tiff", "bmp"] {
            let format: UTType = ["jpg": .jpeg, "png": .png, "heic": .heic, "tiff": .tiff][ext] ?? .bmp
            try FixtureFactory.writeImage(try FixtureFactory.pattern(width: 120, height: 90), to: same.appendingPathComponent("a.\(ext)"), type: format)
        }
        let out = try folder("same-out")
        await withTaskGroup(of: Void.self) { group in
            for ext in ["jpg", "png", "heic", "tiff", "bmp"] {
                let url = same.appendingPathComponent("a.\(ext)")
                group.addTask {
                    guard let format = MediaFormat(url: url) else { return }
                    _ = await FileConverter(tools: tools).convert(url, format: format, request: ConvertRequest(photo: .webp, folder: out))
                }
            }
        }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: out.path)), ["a.webp", "a 2.webp", "a 3.webp", "a 4.webp", "a 5.webp"])
    }

    func testSameFormatIsSkippedOrMadeSmaller() async throws {
        let photo = dir.appendingPathComponent("big.jpeg")
        try FixtureFactory.makeJPEG(at: photo)
        let skipped = await FileConverter(tools: tools).convert(photo, format: .jpeg, request: request(.jpeg))
        XCTAssertEqual(skipped.status, .skipped)
        let small = try await convert(photo, request(.jpeg, quality: .compact)).url
        XCTAssertLessThan(SafeWriter.fileSize(small), SafeWriter.fileSize(photo) / 2)
        let video = dir.appendingPathComponent("v.mp4")
        try await FixtureFactory.makeVideo(at: video, format: .mp4)
        let same = await FileConverter(tools: tools).convert(video, format: .mp4, request: request(.mp4))
        XCTAssertEqual(same.status, .skipped)
        let hevc = try await convert(video, request(.mp4, codec: .hevc)).url
        let probe = try await MediaProbe.read(hevc, tools: tools)
        XCTAssertEqual(probe.video?.codec, "hevc")
    }

    func testReadOnlyFolderAndDocuments() async throws {
        let locked = try folder("locked")
        let photo = locked.appendingPathComponent("a.jpg")
        try FixtureFactory.makeJPEG(at: photo, width: 100, height: 80)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let refused = await FileConverter(tools: tools).convert(photo, format: .jpeg, request: request(.png))
        XCTAssertEqual(refused.message, L("convert.error.folder"))
        try await convert(photo, request(.png, folder: dir))
        let document = dir.appendingPathComponent("a.docx")
        try FixtureFactory.makeDocx(at: document)
        let skipped = await FileConverter(tools: tools).convert(document, format: .docx, request: request(.png))
        XCTAssertEqual(skipped.message, L("convert.skip.document"))
    }

    func testDamagedFilesAndCancellingLeaveNothingBehind() async throws {
        let place = try folder("damaged")
        for name in ["a.jpg", "a.mov", "a.mp3", "a.cr2", "a.psd"] { try Data("not a picture".utf8).write(to: place.appendingPathComponent(name)) }
        for name in ["a.jpg", "a.mov", "a.mp3", "a.cr2", "a.psd"] {
            let url = place.appendingPathComponent(name)
            let target: ConvertTarget = name.hasSuffix("mov") ? .mkv : (name.hasSuffix("mp3") ? .wav : .png)
            let result = await FileConverter(tools: tools).convert(url, format: try XCTUnwrap(MediaFormat(url: url)), request: request(target))
            XCTAssertEqual(result.status, .failed, name)
            XCTAssertFalse(result.message?.isEmpty ?? true)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: place.path).count, 5)

        let video = place.appendingPathComponent("long.mp4")
        try await FixtureFactory.ffmpeg(["-f", "lavfi", "-i", "testsrc2=duration=60:size=1280x720:rate=30", "-c:v", "libx264", "-preset", "ultrafast", video.path])
        let tools = tools, slow = request(.webm)
        let task = Task { await FileConverter(tools: tools).convert(video, format: .mp4, request: slow) }
        try await Task.sleep(nanoseconds: 700_000_000)
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result.message, L("clean.error.cancelled"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: place.path).count, 6)
    }

    func testConvertOnlyFormatsAreNotCleaned() async throws {
        let base = dir.appendingPathComponent("a.png")
        try FixtureFactory.writeImage(try FixtureFactory.pattern(width: 100, height: 80), to: base, type: .png)
        for target in [ConvertTarget.psd, .qoi, .tga] {
            let url = try await convert(base, request(target)).url
            let format = try XCTUnwrap(MediaFormat(url: url))
            XCTAssertTrue(format.isConvertOnly)
            let before = try Data(contentsOf: url)
            let options = CleanOptions(preset: .boom, handling: .trash, rename: false, mask: nil)
            let result = await MediaCleaner(tools: tools).process(url: url, format: format, options: options, before: nil)
            XCTAssertEqual(result.status, .skipped)
            XCTAssertEqual(try Data(contentsOf: url), before)
            _ = try await MetadataReader(tools: tools).read(url)
        }
    }

    @MainActor func testConvertingFromTheList() async throws {
        for i in 1...3 { try FixtureFactory.makeJPEG(at: dir.appendingPathComponent("p\(i).jpg"), width: 200, height: 150) }
        try await FixtureFactory.makeAudio(at: dir.appendingPathComponent("s.wav"), format: .wav)
        try FixtureFactory.makeDocx(at: dir.appendingPathComponent("d.docx"))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BlankConvertTests"))
        defaults.removePersistentDomain(forName: "BlankConvertTests")
        let model = AppModel(settings: SettingsStore(defaults: defaults))
        await model.tools.runCheck()
        model.media.add(urls: [dir])
        let deadline = Date().addingTimeInterval(30)
        while model.media.items.count < 5 || model.media.items.contains(where: \.isLoading), Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(model.media.items.count, 5)
        model.media.convert(ConvertRequest(photo: .webp, audio: .mp3))
        while model.media.isProcessing, Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
        let summary = try XCTUnwrap(model.media.summary)
        XCTAssertEqual([summary.done, summary.failed, summary.skipped], [4, 0, 1])
        XCTAssertEqual(Set(summary.converted.map(\.lastPathComponent)), ["p1.webp", "p2.webp", "p3.webp", "s.mp3"])
        XCTAssertEqual(model.media.items.count, 5)
        // Choices are remembered.
        var request = ConvertRequest(photo: .avif, video: .mkv, audio: .flac, codec: .hevc, quality: .medium, removeMetadata: false)
        model.settings.convert = request
        XCTAssertEqual(SettingsStore(defaults: defaults).convert.photo, .avif)
        XCTAssertEqual(SettingsStore(defaults: defaults).convert.codec, .hevc)
        request.photo = .mp4
        model.settings.convert = request
        XCTAssertEqual(SettingsStore(defaults: defaults).convert.photo, .jpeg)
        for quality in ConvertQuality.allCases { XCTAssertNotEqual(L(quality.titleKey), quality.titleKey); XCTAssertNotEqual(L(quality.hintKey), quality.hintKey) }
        for target in ConvertTarget.video {
            for codec in VideoConverter.container(target)?.codecs ?? [] where (VideoConverter.container(target)?.codecs.count ?? 0) > 1 {
                XCTAssertNotEqual(L("convert.codec.\(codec.rawValue).hint"), "convert.codec.\(codec.rawValue).hint")
            }
        }
    }
}

/// Sound: every format into every other, unusual files; metadata of all kinds.
final class ConvertSoundTests: ConvertTestCase {
    func testEveryAudioFormatIntoEveryOther() async throws {
        let base = dir.appendingPathComponent("base.wav")
        try await FixtureFactory.ffmpeg(["-f", "lavfi", "-i", "sine=frequency=440:duration=3:sample_rate=44100", "-ac", "2", base.path])
        let first = try folder("first")
        var sources: [(String, URL)] = [("WAV", base)]
        for target in ConvertTarget.audio where target != .wav {
            sources.append((target.label, try await convert(base, request(target, folder: try folder("first/\(target.rawValue)"))).url))
        }
        _ = first
        let tools = tools
        let problems = await matrix(sources, ConvertTarget.audio, out: try folder("out")) { _, new, _ in
            let loudness = try await tools.ffmpeg(["-i", new.path, "-af", "volumedetect", "-f", "null", "-"])
            let text = loudness.stderrString
            guard let range = text.range(of: #"mean_volume: -?[0-9.]+"#, options: .regularExpression),
                  let volume = Double(text[range].dropFirst("mean_volume: ".count)) else { return "no sound level" }
            let probe = try await MediaProbe.read(new, tools: tools)
            if abs(volume + 24) > 1.5 { return "sound level \(volume)" }
            return probe.duration > 2.8 && probe.duration < 3.4 ? nil : "length \(probe.duration)"
        }
        XCTAssertTrue(problems.isEmpty, "\(problems.count) problems:\n" + problems.joined(separator: "\n"))
    }

    func testMetadataIsRemovedOrKept() async throws {
        let photo = dir.appendingPathComponent("photo.jpg")
        try FixtureFactory.makeJPEG(at: photo, width: 400, height: 300, orientation: 6)
        let reader = MetadataReader(tools: tools)
        for target in [ConvertTarget.png, .heic, .webp, .avif, .tiff, .gif, .psd, .jp2, .bmp] {
            let clean = try await convert(photo, request(target, folder: try folder("clean"))).url
            let left = try await reader.read(clean)
            XCTAssertEqual(left.informativeCount, 0, "\(target): \(left.fields.filter { $0.category != .technical }.map(\.name))")
            XCTAssertNil(left.gps)
        }
        // From a large HEIC photo macOS adds a thumbnail and fields of its own to a JPEG.
        let large = dir.appendingPathComponent("large.heic")
        try FixtureFactory.writeImage(try FixtureFactory.pattern(width: 2400, height: 1800), to: large, type: .heic)
        for target in [ConvertTarget.jpeg, .png, .tiff, .avif] {
            let clean = try await convert(large, request(target, folder: try folder("large"))).url
            let left = try await reader.read(clean)
            XCTAssertEqual(left.informativeCount, 0, "\(target): \(left.fields.filter { $0.category != .technical }.map(\.name))")
        }
        for target in [ConvertTarget.png, .heic, .webp, .avif, .tiff] {
            let kept = try await convert(photo, request(target, keep: true, folder: try folder("kept")))
            let metadata = try await reader.read(kept.url)
            XCTAssertNotNil(metadata.gps, "\(target) \(kept.notes)")
            XCTAssertTrue(metadata.fields.contains { $0.value.contains("TestCam 3000") }, "\(target)")
            // Not rotated twice.
            XCTAssertLessThan(Self.difference(try Self.pixels(photo), try Self.pixels(kept.url)), 6, "\(target)")
        }
        let video = dir.appendingPathComponent("clip.mov")
        try await FixtureFactory.makeVideo(at: video, format: .mov)
        for target in ConvertTarget.video where target != .mov {
            let clean = try await convert(video, request(target, folder: try folder("clean"))).url
            let left = try await reader.read(clean)
            let informative = left.fields.filter { $0.category != .technical }.map { "\($0.group):\($0.name)=\($0.value)" }
            if target == .mxf {
                // Professional container with dozens of tables of its own.
                XCTAssertFalse(informative.contains { $0.contains("Ivan") || $0.contains("Secret") || $0.contains("2024") || $0.contains("55.7") }, "\(informative)")
            } else {
                XCTAssertEqual(left.informativeCount, 0, "\(target): \(informative)")
            }
        }
        let kept = try await convert(video, request(.mp4, keep: true, folder: try folder("kept"))).url
        let metadata = try await reader.read(kept)
        XCTAssertTrue(metadata.fields.contains { $0.value.contains("Ivan Testov") })
        let song = dir.appendingPathComponent("song.flac")
        try await FixtureFactory.makeAudio(at: song, format: .flac)
        for target in ConvertTarget.audio where target != .flac {
            let clean = try await convert(song, request(target, folder: try folder("clean-\(target.rawValue)"))).url
            let left = try await reader.read(clean)
            XCTAssertEqual(left.informativeCount, 0, "\(target): \(left.fields.filter { $0.category != .technical }.map { "\($0.group):\($0.name)=\($0.value)" })")
        }
        let tagged = try await convert(song, request(.mp3, keep: true)).url
        let tags = try await reader.read(tagged)
        XCTAssertTrue(tags.fields.contains { $0.value.contains("Ivan Testov") })
    }

    func testUnusualSound() async throws {
        let cases: [(String, [String])] = [
            ("phone.wav", ["-ar", "8000", "-ac", "1", "-c:a", "pcm_mulaw"]), ("studio.wav", ["-ar", "192000", "-ac", "2", "-c:a", "pcm_s24le"]),
            ("float.wav", ["-ar", "96000", "-ac", "1", "-c:a", "pcm_f32le"]), ("cinema.flac", ["-ar", "48000", "-ac", "6", "-sample_fmt", "s32"]),
            ("eight.wav", ["-ar", "44100", "-ac", "8"]),
        ]
        for (name, args) in cases {
            let url = dir.appendingPathComponent(name)
            try await FixtureFactory.ffmpeg(["-f", "lavfi", "-i", "sine=duration=2"] + args + [url.path])
            for target in ConvertTarget.audio where !target.sameFormatExtensions.contains(url.pathExtension) {
                let new = try await convert(url, request(target, folder: try folder("\(name)-\(target.rawValue)"))).url
                let probe = try await MediaProbe.read(new, tools: tools)
                if name == "studio.wav", [.flac, .alac, .aiff, .caf].contains(target) {
                    XCTAssertEqual(probe.audio.first?.bits, 24, "\(target)")
                    XCTAssertEqual(probe.audio.first?.sampleRate, 192_000, "\(target)")
                }
            }
        }
    }
}

/// Video: every format into every other, rotation, HDR, tracks and subtitles.
final class ConvertVideoTests: ConvertTestCase {
    func testEveryVideoFormatIntoEveryOther() async throws {
        let base = dir.appendingPathComponent("base.mov")
        try await FixtureFactory.ffmpeg(["-f", "lavfi", "-i", "testsrc2=duration=2:size=322x242:rate=25", "-f", "lavfi", "-i", "sine=frequency=440:duration=2",
                                         "-c:v", "libx264", "-pix_fmt", "yuv420p", "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709",
                                         "-c:a", "aac", "-shortest", base.path])
        let first = try folder("first")
        var sources: [(String, URL)] = [("MOV", base)]
        for target in ConvertTarget.video where target != .mov {
            sources.append((target.label, try await convert(base, request(target, folder: first)).url))
        }
        for codec in [VideoCodec.hevc, .av1, .prores] {
            let target: ConvertTarget = codec == .prores ? .mov : .mp4
            sources.append((codec.label, try await convert(base, request(target, codec: codec, folder: try folder(codec.rawValue))).url))
        }
        let tools = tools
        let problems = await matrix(sources, ConvertTarget.video + ConvertTarget.animations + [.mp3, .m4a, .wav], out: try folder("out")) { source, new, target in
            let probe = try await MediaProbe.read(new, tools: tools)
            if ConvertTarget.audio.contains(target) { return probe.audio.count == 1 && probe.duration > 1.7 ? nil : "bad sound" }
            guard abs((probe.video?.width ?? 0) - 322) <= 2, abs((probe.video?.height ?? 0) - 242) <= 2 else { return "size \(probe.video.debugDescription)" }
            let difference = Self.difference(try await Self.frame(source, at: 1, tools: tools), try await Self.frame(new, at: 1, tools: tools))
            return difference > 12 ? "looks different: \(difference)" : nil
        }
        XCTAssertTrue(problems.isEmpty, "\(problems.count) problems:\n" + problems.joined(separator: "\n"))
    }

    func testCopyingKeepsTheVideoExactly() async throws {
        let video = dir.appendingPathComponent("clip.mov")
        try await FixtureFactory.makeVideo(at: video, format: .mov)
        let hashes = try await FFmpegCleaner.streamHashes(video, format: .mov, tools: tools)
        for target in [ConvertTarget.mp4, .m4v, .mkv] {
            let new = try await convert(video, request(target))
            XCTAssertEqual(new.notes, [Phrase("convert.note.copied")])
            let same = try await FFmpegCleaner.streamHashes(new.url, format: .mp4, tools: tools)
            XCTAssertEqual(same.count, 2)
            if target != .mkv { XCTAssertEqual(same, hashes) }
        }
        let sound = try await convert(video, request(.m4a))
        XCTAssertEqual(sound.notes, [Phrase("convert.note.copied")])
    }

    func testRotatedPhoneVideo() async throws {
        let base = dir.appendingPathComponent("base.mp4"), rotated = dir.appendingPathComponent("rotated.mov")
        try await FixtureFactory.ffmpeg(["-f", "lavfi", "-i", "testsrc2=duration=1:size=320x240:rate=25", "-c:v", "libx264", "-pix_fmt", "yuv420p", base.path])
        try await FixtureFactory.ffmpeg(["-display_rotation", "90", "-i", base.path, "-c", "copy", rotated.path])
        let expected = try await Self.frame(rotated, at: 0.5, tools: tools)
        for target in ConvertTarget.video + [.gif, .webp] where target != .mov {
            let new = try await convert(rotated, request(target)).url
            let probe = try await MediaProbe.read(new, tools: tools)
            XCTAssertEqual([probe.video?.width, probe.video?.height], [240, 320], "\(target)")
            let actual = try await Self.frame(new, at: 0.5, tools: tools)
            XCTAssertLessThan(Self.difference(expected, actual), 14, "\(target)")
        }
    }

    func testHDRVideo() async throws {
        let hdr = dir.appendingPathComponent("hdr.mov")
        try await FixtureFactory.ffmpeg(["-f", "lavfi", "-i", "testsrc2=duration=1:size=320x240:rate=25", "-vf",
                                         "format=yuv420p,setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv,zscale=tin=bt709:pin=bt709:min=bt709:rin=tv:t=linear:npl=100,format=gbrpf32le,zscale=p=bt2020:t=arib-std-b67:m=bt2020nc:r=tv,format=yuv420p10le",
                                         "-c:v", "libx265", "-tag:v", "hvc1", "-x265-params", "log-level=error", "-color_primaries", "bt2020",
                                         "-color_trc", "arib-std-b67", "-colorspace", "bt2020nc", hdr.path])
        let copied = try await convert(hdr, request(.mp4)).url
        var probe = try await MediaProbe.read(copied, tools: tools)
        XCTAssertEqual(probe.video?.transfer, "arib-std-b67")
        for (target, codec) in [(ConvertTarget.mp4, VideoCodec.hevc), (.webm, .auto), (.mp4, .av1)] {
            let new = try await convert(hdr, request(target, quality: .medium, codec: codec)).url
            probe = try await MediaProbe.read(new, tools: tools)
            XCTAssertEqual(probe.video?.transfer, "arib-std-b67", "\(target) \(codec)")
            XCTAssertTrue(probe.video?.isDeep == true)
        }
        let plain = try await convert(hdr, request(.mp4, codec: .h264))
        probe = try await MediaProbe.read(plain.url, tools: tools)
        XCTAssertEqual(probe.video?.transfer, "bt709")
        XCTAssertEqual(plain.notes, [Phrase("clean.note.hdr.lost")])
        try await convert(hdr, request(.avi))
        try await convert(hdr, request(.gif))
    }

    func testTenBitWebMCanBeMasked() async throws {
        let url = dir.appendingPathComponent("deep.webm")
        try await FixtureFactory.ffmpeg(["-f", "lavfi", "-i", "testsrc2=duration=1:size=320x240:rate=25", "-pix_fmt", "yuv420p10le", "-c:v", "libsvtav1",
                                         "-preset", "10", url.path])
        let work = try WorkArea(for: url)
        defer { work.cleanup() }
        try await VideoMasker.apply(MaskParams.random(level: .soft), file: url, format: .webm, tools: tools, work: work) { _ in }
        let probe = try await MediaProbe.read(url, tools: tools)
        XCTAssertEqual(probe.video?.isDeep, true)
    }

    func testUnusualVideo() async throws {
        // Two languages of sound, 5.1, subtitles, odd size, interlaced, one-frame-per-second, silent.
        let srt = dir.appendingPathComponent("s.srt")
        try Data("1\n00:00:00,100 --> 00:00:01,500\nПривет\n".utf8).write(to: srt)
        let rich = dir.appendingPathComponent("rich.mkv")
        try await FixtureFactory.ffmpeg(["-f", "lavfi", "-i", "testsrc2=duration=2:size=321x241:rate=25", "-f", "lavfi", "-i", "sine=duration=2", "-f", "lavfi", "-i",
                                         "anoisesrc=duration=2:amplitude=0.1", "-i", srt.path, "-map", "0", "-map", "1", "-map", "2", "-map", "3",
                                         "-c:v", "libx264", "-pix_fmt", "yuv444p", "-c:a", "ac3", "-ac:a:0", "6", "-c:s", "srt",
                                         "-metadata:s:a:0", "language=rus", "-metadata:s:a:1", "language=eng", rich.path])
        for target in ConvertTarget.video where target != .mkv {
            let new = try await convert(rich, request(target))
            let probe = try await MediaProbe.read(new.url, tools: tools)
            XCTAssertEqual(probe.audio.count, [.flv, .threeGP].contains(target) ? 1 : 2, "\(target)")
            if [.mp4, .mov, .webm].contains(target) {
                XCTAssertEqual(probe.subtitles.count, 1, "\(target)")
                XCTAssertEqual(probe.audio.map(\.language), ["rus", "eng"], "\(target)")
            }
        }
        for target in ConvertTarget.audio { try await convert(rich, request(target, folder: try folder("a-\(target.rawValue)"))) }
        let interlaced = dir.appendingPathComponent("tv.mpg")
        try await FixtureFactory.ffmpeg(["-f", "lavfi", "-i", "testsrc2=duration=1:size=720x576:rate=25", "-vf", "setsar=16/11", "-flags", "+ildct+ilme", "-field_order", "tt",
                                         "-c:v", "mpeg2video", "-q:v", "3", interlaced.path])
        let slow = dir.appendingPathComponent("slow.mp4")
        try await FixtureFactory.ffmpeg(["-f", "lavfi", "-i", "testsrc2=duration=5:size=64x48:rate=1", "-c:v", "libx264", "-pix_fmt", "yuv420p", slow.path])
        for target in ConvertTarget.video {
            try await convert(interlaced, request(target, quality: .medium, folder: try folder("tv")))
            try await convert(slow, request(target, quality: .medium, folder: try folder("slow")))
        }
        let noSound = await FileConverter(tools: tools).convert(slow, format: .mp4, request: request(.mp3))
        XCTAssertEqual(noSound.message, L("convert.error.noaudio"))
    }

    func testCompactVideoIsReducedTo1080p() async throws {
        let big = dir.appendingPathComponent("big.mp4")
        try await FixtureFactory.ffmpeg(["-f", "lavfi", "-i", "testsrc2=duration=1:size=2160x3840:rate=25", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", big.path])
        let small = try await convert(big, request(.mp4, quality: .compact)).url
        let probe = try await MediaProbe.read(small, tools: tools)
        XCTAssertEqual([probe.video?.width, probe.video?.height], [1080, 1920])
    }

    func testTransportStreamsAreNotMixedUpWithTypeScript() async throws {
        let code = dir.appendingPathComponent("main.ts")
        try Data(String(repeating: "export const a = 1;\n", count: 50).utf8).write(to: code)
        XCTAssertFalse(MediaFormat.isSupported(code))
        let video = dir.appendingPathComponent("clip.mts")
        try await FixtureFactory.ffmpeg(["-f", "lavfi", "-i", "testsrc2=duration=1:size=320x240:rate=25", "-c:v", "libx264", "-f", "mpegts", "-mpegts_m2ts_mode", "1", video.path])
        XCTAssertTrue(MediaFormat.isSupported(video))
        try await convert(video, request(.mp4))
    }
}
