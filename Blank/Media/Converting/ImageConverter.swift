import AppKit
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Converts pictures: decodes with macOS (ffmpeg for the few formats macOS does not know), turns the
/// picture upright, writes the new format, then compares the result with the source.
enum ImageConverter {
    /// What the target format can hold.
    struct Traits {
        var alpha = true
        var sixteenBit = false
        var profile = false
    }

    static func traits(_ target: ConvertTarget) -> Traits {
        switch target {
        case .jpeg, .pdf: Traits(alpha: false, profile: true)
        case .png, .tiff, .psd: Traits(sixteenBit: true, profile: true)
        case .heic, .avif: Traits(profile: true)
        case .exr: Traits(sixteenBit: true)
        case .bmp, .ppm, .pcx: Traits(alpha: false)
        default: Traits()
        }
    }

    // MARK: - Reading

    struct Source {
        let image: CGImage
        let orientation: CGImagePropertyOrientation
        /// Pages of a TIFF or frames of an animation.
        let count: Int
        /// The source format keeps every pixel exactly (PNG, TIFF, BMP…).
        let isLossless: Bool
        /// The file that ImageIO can read (the original or an intermediate PNG).
        let url: URL
        var notes: [Phrase] = []
    }

    private static let losslessTypes: Set<String> = [
        "public.png", "public.tiff", "com.microsoft.bmp", "com.compuserve.gif", "com.adobe.photoshop-image",
        "com.truevision.tga-image", "com.microsoft.ico", "com.apple.icns", "public.pbm", "com.sgi.sgi-image",
    ]

    static func load(_ url: URL, format: MediaFormat, tools: Tools, work: WorkArea) async throws -> Source {
        if format == .svg { return try await loadSVG(url, work: work) }
        if format.kind == .raw { return try loadRAW(url) }
        if let source = loadWithImageIO(url) { return source }
        // PCX, QOI, DPX, XBM…
        // A name of its own each time: pictures are read lazily, so an earlier file may still be in use.
        let png = work.url("decoded-\(UUID().uuidString).png")
        let result = try await tools.ffmpeg(["-v", "error", "-i", url.path, "-frames:v", "1", "-update", "1", "-y", png.path], timeout: 600)
        guard result.succeeded, var source = loadWithImageIO(png) else {
            throw CleanError(Phrase("clean.error.decode.original"), details: result.stderrString)
        }
        source.notes = []
        return source
    }

    private static func loadWithImageIO(_ url: URL) -> Source? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        let type = CGImageSourceGetType(source) as String? ?? ""
        // An icon file holds one picture in many sizes: take the largest.
        let isIcon = ["com.microsoft.ico", "com.apple.icns", "com.microsoft.cur"].contains(type)
        let index = isIcon ? largestIndex(source, count: count) : CGImageSourceGetPrimaryImageIndex(source)
        guard var image = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        if let space = image.colorSpace, CGColorSpaceUsesITUR_2100TF(space) {
            // Pure HDR picture (HIF from cameras): ordinary formats need its ordinary version.
            let options = [kCGImageSourceShouldCache: false, kCGImageSourceDecodeRequest: kCGImageSourceDecodeToSDR] as CFDictionary
            image = CGImageSourceCreateImageAtIndex(source, index, options) ?? image
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let raw = (props?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        return Source(image: image, orientation: CGImagePropertyOrientation(rawValue: raw) ?? .up, count: isIcon ? 1 : count,
                      isLossless: losslessTypes.contains(type), url: url)
    }

    private static func largestIndex(_ source: CGImageSource, count: Int) -> Int {
        var best = 0, bestWidth = 0
        for index in 0..<count {
            let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let width = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            if width > bestWidth { (best, bestWidth) = (index, width) }
        }
        return best
    }

    /// Develops a RAW file the way Photos does. The result is already upright.
    private static func loadRAW(_ url: URL) throws -> Source {
        if let developed = CIRAWFilter(imageURL: url)?.outputImage, !developed.extent.isInfinite, developed.extent.width >= 1,
           let space = CGColorSpace(name: CGColorSpace.sRGB),
           let image = CIContext(options: [.cacheIntermediates: false])
               .createCGImage(developed, from: developed.extent.integral, format: .RGBA16, colorSpace: space) {
            return Source(image: try opaque(image), orientation: .up, count: 1, isLossless: false, url: url)
        }
        // A camera macOS does not know: the picture made by the camera itself, when it is large enough.
        guard var source = loadWithImageIO(url), max(source.image.width, source.image.height) >= 1000 else {
            throw CleanError(Phrase("convert.error.raw"))
        }
        source.notes = [Phrase("convert.note.raw.preview")]
        return source
    }

    /// Same pixels without the unused transparency.
    private static func opaque(_ image: CGImage) throws -> CGImage {
        let info = CGBitmapInfo(rawValue: (image.bitmapInfo.rawValue & ~CGBitmapInfo.alphaInfoMask.rawValue) | CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let provider = image.dataProvider, let space = image.colorSpace,
              let result = CGImage(width: image.width, height: image.height, bitsPerComponent: image.bitsPerComponent,
                                   bitsPerPixel: image.bitsPerPixel, bytesPerRow: image.bytesPerRow, space: space, bitmapInfo: info,
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return image }
        return result
    }

    /// Drawings have no pixels of their own: small ones are drawn larger, so that they stay sharp.
    private static func loadSVG(_ url: URL, work: WorkArea) async throws -> Source {
        let data = try Data(contentsOf: url)
        let png = work.url("drawing.png")
        let drawn: Data? = await MainActor.run {
            guard let picture = NSImage(data: data), picture.isValid, picture.size.width >= 1, picture.size.height >= 1,
                  picture.size.width.isFinite, picture.size.height.isFinite else { return nil }
            let largest = max(picture.size.width, picture.size.height)
            let scale = min(max(largest, 2048), 8192) / largest
            let width = max(1, Int((picture.size.width * scale).rounded())), height = max(1, Int((picture.size.height * scale).rounded()))
            guard let context = bitmap(width: width, height: height, alpha: true) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            picture.draw(in: NSRect(x: 0, y: 0, width: width, height: height), from: .zero, operation: .copy, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            return context.makeImage().flatMap { encode($0, type: UTType.png.identifier) }
        }
        guard let drawn else { throw CleanError(Phrase("clean.error.decode.original")) }
        try drawn.write(to: png)
        guard let source = loadWithImageIO(png) else { throw CleanError(Phrase("clean.error.decode.original")) }
        return source
    }

    // MARK: - Drawing

    static func hasAlpha(_ image: CGImage) -> Bool {
        ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
    }

    private static func bitmap(width: Int, height: Int, alpha: Bool, sixteenBit: Bool = false, space: CGColorSpace? = nil) -> CGContext? {
        guard let space = space ?? CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let alphaInfo = alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
        let info = alphaInfo.rawValue | (sixteenBit ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: sixteenBit ? 16 : 8, bytesPerRow: 0,
                         space: space, bitmapInfo: info)
    }

    /// The picture turned upright, with only what the target can hold: no transparency where there is
    /// none (white shows through), a color space the format can describe, 8 or 16 bits.
    /// Returned as it is when nothing has to change.
    static func prepared(_ image: CGImage, orientation: CGImagePropertyOrientation, traits: Traits) throws -> CGImage {
        let space = image.colorSpace
        let plainSpace = space.map { !CGColorSpaceUsesExtendedRange($0) && !CGColorSpaceUsesITUR_2100TF($0) } ?? false
        let keepsSpace = traits.profile && plainSpace && space?.model == .rgb && space?.supportsOutput == true
        let spaceFits = traits.profile ? (keepsSpace || (plainSpace && space?.model == .monochrome)) : space?.name == CGColorSpace.sRGB
        let alphaFits = traits.alpha || !hasAlpha(image)
        let depthFits = image.bitsPerComponent == 8 || (traits.sixteenBit && image.bitsPerComponent == 16 && !image.bitmapInfo.contains(.floatComponents))
        if orientation == .up, spaceFits, alphaFits, depthFits, !image.isMask { return image }

        let swapsSides = [.left, .leftMirrored, .right, .rightMirrored].contains(orientation)
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let outWidth = swapsSides ? height : width, outHeight = swapsSides ? width : height
        guard let context = bitmap(width: Int(outWidth), height: Int(outHeight), alpha: traits.alpha && hasAlpha(image),
                                   sixteenBit: traits.sixteenBit && image.bitsPerComponent > 8, space: keepsSpace ? space : nil) else {
            throw CleanError(Phrase("convert.error.memory"))
        }
        if !alphaFits {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: outWidth, height: outHeight))
        }
        switch orientation {
        case .down, .downMirrored:
            context.translateBy(x: outWidth, y: outHeight)
            context.rotate(by: .pi)
        case .left, .leftMirrored:
            context.translateBy(x: outWidth, y: 0)
            context.rotate(by: .pi / 2)
        case .right, .rightMirrored:
            context.translateBy(x: 0, y: outHeight)
            context.rotate(by: -.pi / 2)
        default: break
        }
        if [.upMirrored, .downMirrored, .leftMirrored, .rightMirrored].contains(orientation) {
            context.translateBy(x: width, y: 0)
            context.scaleBy(x: -1, y: 1)
        }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw CleanError(Phrase("convert.error.memory")) }
        return result
    }

    // MARK: - Writing

    private static func identifier(_ target: ConvertTarget) -> String? {
        switch target {
        case .jpeg: "public.jpeg"
        case .png: "public.png"
        case .heic: "public.heic"
        case .avif: "public.avif"
        case .tiff: "public.tiff"
        case .gif: "com.compuserve.gif"
        case .bmp: "com.microsoft.bmp"
        case .jp2: "public.jpeg-2000"
        case .psd: "com.adobe.photoshop-image"
        case .tga: "com.truevision.tga-image"
        case .exr: "com.ilm.openexr-image"
        case .ico: "com.microsoft.ico"
        case .icns: "com.apple.icns"
        default: nil
        }
    }

    private static func properties(_ target: ConvertTarget, quality: ConvertQuality) -> [CFString: Any] {
        switch target {
        case .jpeg: [kCGImageDestinationLossyCompressionQuality: quality.pick(0.93, 0.8, 0.6)]
        case .heic, .avif: [kCGImageDestinationLossyCompressionQuality: quality.pick(0.88, 0.7, 0.5)]
        case .jp2: [kCGImageDestinationLossyCompressionQuality: quality.pick(0.9, 0.75, 0.5)]
        case .tiff: [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]] // LZW, lossless
        default: [:]
        }
    }

    private static func encode(_ image: CGImage, type: String, properties: [CFString: Any] = [:]) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func write(_ images: [CGImage], type: String, properties: [CFString: Any], to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, images.count, nil) else {
            throw CleanError(Phrase("convert.error.write"), details: "no encoder for \(type)")
        }
        for image in images { CGImageDestinationAddImage(destination, image, properties as CFDictionary) }
        guard CGImageDestinationFinalize(destination) else {
            throw CleanError(Phrase("convert.error.write"), details: "\(type), \(images.first.map { "\($0.width)×\($0.height)" } ?? "")")
        }
    }

    /// Writes `target` to `output`. Returns notes for the user.
    static func convert(_ url: URL, format: MediaFormat, to target: ConvertTarget, quality: ConvertQuality, output: URL,
                        tools: Tools, work: WorkArea) async throws -> [Phrase] {
        let source = try await load(url, format: format, tools: tools, work: work)
        var notes = source.notes
        let traits = traits(target)
        try Task.checkCancellation()

        let isTIFF = format == .tiff
        let keepsPages = isTIFF && source.count > 1 && (target == .tiff || target == .pdf)
        if source.count > 1, !keepsPages, isTIFF || Animation.isAnimated(url) {
            notes.append(Phrase(isTIFF ? "convert.note.first.page" : "convert.note.first.frame", source.count))
        }

        // HDR photos stay HDR in JPEG and HEIC.
        if format != .svg, format.kind != .raw, isHDR(source, url: url) {
            if target == .jpeg || target == .heic {
                try writeHDR(url, to: target, quality: quality, output: output)
                try await verify(output, target: target, source: source, tools: tools, work: work)
                return notes
            }
            notes.append(Phrase("clean.note.hdr.lost"))
        }

        let image = try prepared(source.image, orientation: source.orientation, traits: traits)
        try Task.checkCancellation()
        switch target {
        case .pdf:
            try writePDF(url: source.url, first: image, pages: keepsPages ? source.count : 1, traits: traits,
                         lossless: source.isLossless && quality == .high, quality: quality, output: output)
        case .tiff where keepsPages:
            var pages: [CGImage] = [image]
            for index in 1..<source.count { pages.append(try page(source.url, index: index, traits: traits)) }
            try write(pages, type: "public.tiff", properties: properties(target, quality: quality), to: output)
        case .ico, .icns:
            let sizes = target == .ico ? [256, 128, 64, 48, 32, 16] : [1024, 512, 256, 128, 32, 16]
            let largest = max(image.width, image.height)
            let fitting = sizes.filter { $0 <= largest }
            let icons = try (fitting.isEmpty ? [16] : fitting).map { try icon(image, side: $0) }
            try write(icons, type: identifier(target) ?? "", properties: [:], to: output)
        case .webp, .apng, .ppm, .pcx, .sgi, .qoi:
            if target == .webp, max(image.width, image.height) > 16_383 { throw CleanError(Phrase("convert.error.webp.size")) }
            let png = work.url("prepared.png")
            try write([image], type: UTType.png.identifier, properties: [:], to: png)
            try await writeWithFFmpeg(png, target: target, lossless: source.isLossless && quality == .high, quality: quality,
                                      output: output, tools: tools)
        default:
            guard let type = identifier(target) else { throw CleanError(Phrase("convert.error.write"), details: target.rawValue) }
            try write([image], type: type, properties: properties(target, quality: quality), to: output)
        }
        try await verify(output, target: target, source: source, tools: tools, work: work)
        return notes
    }

    private static func writeWithFFmpeg(_ png: URL, target: ConvertTarget, lossless: Bool, quality: ConvertQuality, output: URL,
                                        tools: Tools) async throws {
        var args = ["-v", "error", "-i", png.path, "-map_metadata", "-1", "-frames:v", "1"]
        switch target {
        case .webp:
            args += ["-c:v", "libwebp"]
            args += lossless ? ["-lossless", "1", "-compression_level", "4"]
                : ["-lossless", "0", "-quality", "\(quality.pick(92, 80, 60))", "-preset", "photo"]
        case .apng: args += ["-c:v", "apng", "-f", "apng"]
        case .ppm: args += ["-pix_fmt", "rgb24", "-c:v", "ppm", "-f", "image2", "-update", "1"]
        case .pcx: args += ["-pix_fmt", "rgb24", "-c:v", "pcx", "-f", "image2", "-update", "1"]
        default: args += ["-c:v", target.rawValue, "-f", "image2", "-update", "1"]
        }
        let result = try await tools.ffmpeg(args + ["-y", output.path], timeout: 1800)
        guard result.succeeded, SafeWriter.fileSize(output) > 0 else {
            throw CleanError(Phrase("convert.error.write"), details: result.stderrString)
        }
    }

    // MARK: - HDR

    private static func isHDR(_ source: Source, url: URL) -> Bool {
        guard source.count == 1 || !source.isLossless else { return false }
        return GainMap.headroom(url) > 1.05 && (GainMap.exists(url) || isPureHDR(url))
    }

    private static func isPureHDR(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, CGImageSourceGetPrimaryImageIndex(source),
                                                          [kCGImageSourceShouldCache: false] as CFDictionary),
              let space = image.colorSpace else { return false }
        return CGColorSpaceUsesITUR_2100TF(space)
    }

    /// An ordinary picture plus a gain map: bright on HDR screens, normal everywhere else.
    private static func writeHDR(_ url: URL, to target: ConvertTarget, quality: ConvertQuality, output: URL) throws {
        guard let hdr = CIImage(contentsOf: url, options: [.expandToHDR: true, .applyOrientationProperty: true]),
              let sdr = CIImage(contentsOf: url, options: [.toneMapHDRtoSDR: true, .applyOrientationProperty: true]),
              let p3 = CGColorSpace(name: CGColorSpace.displayP3) else {
            throw CleanError(Phrase("clean.error.decode.original"))
        }
        let space = sdr.colorSpace.flatMap { $0.model == .rgb && !CGColorSpaceUsesITUR_2100TF($0) && !CGColorSpaceUsesExtendedRange($0) ? $0 : nil } ?? p3
        let level = (properties(target, quality: quality)[kCGImageDestinationLossyCompressionQuality] as? Double) ?? 0.9
        let options: [CIImageRepresentationOption: Any] = [
            .hdrImage: hdr,
            CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): level,
        ]
        let context = CIContext(options: [.cacheIntermediates: false])
        do {
            if target == .jpeg {
                try context.writeJPEGRepresentation(of: sdr, to: output, colorSpace: space, options: options)
            } else {
                try context.writeHEIFRepresentation(of: sdr, to: output, format: .RGBA8, colorSpace: space, options: options)
            }
        } catch {
            throw CleanError(Phrase("convert.error.write"), details: error.localizedDescription)
        }
    }

    // MARK: - PDF, pages, icons

    private static func page(_ url: URL, index: Int, traits: Traits) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw CleanError(Phrase("clean.error.decode.original"), details: "page \(index + 1)")
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let raw = (props?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        return try prepared(image, orientation: CGImagePropertyOrientation(rawValue: raw) ?? .up, traits: traits)
    }

    /// One page per picture, no larger than A4 on the long side; the picture keeps all its pixels.
    private static func writePDF(url: URL, first: CGImage, pages: Int, traits: Traits, lossless: Bool, quality: ConvertQuality,
                                 output: URL) throws {
        guard let context = CGContext(output as CFURL, mediaBox: nil, nil) else { throw CleanError(Phrase("convert.error.write"), details: "PDF") }
        for index in 0..<pages {
            var image = index == 0 ? first : try page(url, index: index, traits: traits)
            // Photos go in as JPEG, otherwise the PDF would be ten times larger.
            if !lossless, let jpeg = encode(image, type: "public.jpeg", properties: properties(.jpeg, quality: quality)),
               let provider = CGDataProvider(data: jpeg as CFData),
               let packed = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
                image = packed
            }
            let scale = min(1, 842 / CGFloat(max(image.width, image.height)))
            var box = CGRect(x: 0, y: 0, width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            context.beginPage(mediaBox: &box)
            context.draw(image, in: box)
            context.endPage()
        }
        context.closePDF()
    }

    /// The picture inside a transparent square.
    private static func icon(_ image: CGImage, side: Int) throws -> CGImage {
        guard let context = bitmap(width: side, height: side, alpha: true) else { throw CleanError(Phrase("convert.error.memory")) }
        context.interpolationQuality = .high
        context.draw(image, in: fit(width: image.width, height: image.height, side: CGFloat(side)))
        guard let result = context.makeImage() else { throw CleanError(Phrase("convert.error.memory")) }
        return result
    }

    private static func fit(width: Int, height: Int, side: CGFloat) -> CGRect {
        let scale = side / CGFloat(max(width, height))
        let w = CGFloat(width) * scale, h = CGFloat(height) * scale
        return CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h)
    }

    // MARK: - Checking the result

    /// Opens the new file again and compares it with the source: same proportions, same picture.
    private static func verify(_ url: URL, target: ConvertTarget, source: Source, tools: Tools, work: WorkArea) async throws {
        let result: CGImage
        if target == .pdf {
            guard let document = CGPDFDocument(url as CFURL), let page = document.page(at: 1),
                  let context = bitmap(width: Int(page.getBoxRect(.mediaBox).width.rounded(.up)),
                                       height: Int(page.getBoxRect(.mediaBox).height.rounded(.up)), alpha: false) else {
                throw CleanError(Phrase("clean.error.verify"), details: "PDF does not open")
            }
            context.drawPDFPage(page)
            guard let image = context.makeImage() else { throw CleanError(Phrase("clean.error.verify"), details: "PDF page is empty") }
            result = image
        } else {
            guard let opened = try? await load(url, format: .otherPhoto, tools: tools, work: work) else {
                throw CleanError(Phrase("clean.error.verify"), details: "the new file does not open")
            }
            result = opened.image
        }
        let swaps = [.left, .leftMirrored, .right, .rightMirrored].contains(source.orientation)
        let width = swaps ? source.image.height : source.image.width, height = swaps ? source.image.width : source.image.height
        if ![.pdf, .ico, .icns].contains(target) {
            // Camera files may be developed a few pixels larger or smaller than the plain picture.
            guard abs(result.width - width) <= 1, abs(result.height - height) <= 1 else {
                throw CleanError(Phrase("clean.error.verify"), details: "size \(width)×\(height) → \(result.width)×\(result.height)")
            }
        }
        let upright = try prepared(source.image, orientation: source.orientation, traits: Traits(sixteenBit: true, profile: true))
        guard let expected = thumbnail(upright), let actual = thumbnail(result) else { throw CleanError(Phrase("convert.error.memory")) }
        let difference = zip(expected, actual).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } / max(1, expected.count)
        guard difference <= 14 else {
            throw CleanError(Phrase("clean.error.verify"), details: "the picture looks different (\(difference))")
        }
    }

    /// 48×48 on white, sRGB.
    static func thumbnail(_ image: CGImage) -> [UInt8]? {
        let side = 48
        guard let context = bitmap(width: side, height: side, alpha: false) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .high
        context.draw(image, in: fit(width: image.width, height: image.height, side: CGFloat(side)))
        guard let data = context.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * side)
        var out: [UInt8] = []
        out.reserveCapacity(side * side * 3)
        for y in 0..<side {
            for x in 0..<side {
                let offset = y * context.bytesPerRow + x * 4
                out += [bytes[offset], bytes[offset + 1], bytes[offset + 2]]
            }
        }
        return out
    }
}
