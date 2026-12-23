import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Photo masking with Core Image: small random geometry, tone, white balance, blur/sharpen,
/// vignette and sensor-like noise. Visually almost identical, numerically quite different.
enum ImageMasker {
    struct Source {
        let image: CGImage
        let orientation: Int?
        let hasAlpha: Bool
        let sixteenBit: Bool
    }

    static func loadSource(_ url: URL) throws -> Source {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw CleanError(Phrase("mask.error.decode"))
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue
        let alpha = image.alphaInfo
        let hasAlpha = !(alpha == .none || alpha == .noneSkipFirst || alpha == .noneSkipLast)
        return Source(image: image, orientation: orientation, hasAlpha: hasAlpha, sixteenBit: image.bitsPerComponent > 8)
    }

    // MARK: - Core pipeline

    /// Applies `params` to `input`. `pixelScale` < 1 when working on a downscaled preview
    /// (blur radii and noise are scaled so the preview looks like the real result).
    static func process(_ input: CIImage, params: MaskParams, hasAlpha: Bool, pixelScale: Double = 1) -> CIImage {
        let extent = input.extent
        let width = extent.width, height = extent.height
        let theta = params.rotation * .pi / 180
        let center = CGPoint(x: extent.midX, y: extent.midY)

        // 1. Rotate around the center; edges are clamped so sampling never pulls in transparency.
        let rotation = CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: theta)
            .translatedBy(x: -center.x, y: -center.y)
        var image = input.clampedToExtent().transformed(by: rotation)

        // 2. Largest centered rectangle with the original aspect that lies inside the rotated picture,
        //    then an asymmetric crop on top of it.
        let c = abs(cos(theta)), s = abs(sin(theta))
        let f = min(width / (width * c + height * s), height / (width * s + height * c))
        let innerW = width * f, innerH = height * f
        let inner = CGRect(x: center.x - innerW / 2, y: center.y - innerH / 2, width: innerW, height: innerH)
        let crop = CGRect(
            x: inner.minX + innerW * params.cropLeft,
            y: inner.minY + innerH * params.cropBottom,
            width: innerW * (1 - params.cropLeft - params.cropRight),
            height: innerH * (1 - params.cropTop - params.cropBottom)
        )
        image = image.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))

        // 3. High-quality downscale.
        let lanczos = CIFilter.lanczosScaleTransform()
        lanczos.inputImage = image
        lanczos.scale = Float(params.scale)
        lanczos.aspectRatio = 1
        image = lanczos.outputImage ?? image
        let target = image.extent.integral
        // Tone, blur and noise work on gamma-encoded values, so "±2 %" means the same in shadows and
        // highlights (in linear light the same change would be far too strong in dark areas).
        let toEncoded = CIFilter.linearToSRGBToneCurve()
        toEncoded.inputImage = image.clampedToExtent()
        var working = toEncoded.outputImage ?? image.clampedToExtent()

        // 4. Tone.
        let controls = CIFilter.colorControls()
        controls.inputImage = working
        controls.brightness = Float(params.brightness)
        controls.contrast = Float(1 + params.contrast)
        controls.saturation = Float(1 + params.saturation)
        working = controls.outputImage ?? working
        let gamma = CIFilter.gammaAdjust()
        gamma.inputImage = working
        gamma.power = Float(1 + params.gamma)
        working = gamma.outputImage ?? working

        if params.temperature != 0 || params.tint != 0 {
            let balance = CIFilter.temperatureAndTint()
            balance.inputImage = working
            balance.neutral = CIVector(x: 6500, y: 0)
            balance.targetNeutral = CIVector(x: 6500 + params.temperature, y: params.tint)
            working = balance.outputImage ?? working
        }

        // 5. Micro blur + light sharpening.
        if params.blurRadius > 0 {
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = working
            blur.radius = Float(params.blurRadius * pixelScale)
            working = blur.outputImage ?? working
        }
        if params.sharpenAmount > 0 {
            let sharpen = CIFilter.unsharpMask()
            sharpen.inputImage = working
            sharpen.radius = Float(1.5 * pixelScale)
            sharpen.intensity = Float(params.sharpenAmount)
            working = sharpen.outputImage ?? working
        }
        working = working.cropped(to: target)

        // 6. Barely visible vignette.
        if params.vignette > 0 {
            let vignette = CIFilter.vignette()
            vignette.inputImage = working
            vignette.intensity = Float(params.vignette)
            vignette.radius = 1.6
            working = (vignette.outputImage ?? working).cropped(to: target)
        }

        // 7. Sensor-like noise: luminance + a little chroma, unique pattern per file.
        let beforeNoise = working
        let sigma = params.noise * pixelScale
        if sigma > 0, let random = CIFilter.randomGenerator().outputImage {
            let k = CGFloat(sigma * 12.0.squareRoot())
            let ox = CGFloat(params.noiseSeed % 4096), oy = CGFloat((params.noiseSeed / 4096) % 4096)
            let luma = CIFilter.colorMatrix()
            luma.inputImage = random.transformed(by: CGAffineTransform(translationX: ox, y: oy))
            luma.rVector = CIVector(x: k, y: 0, z: 0, w: 0)
            luma.gVector = CIVector(x: k, y: 0, z: 0, w: 0)
            luma.bVector = CIVector(x: k, y: 0, z: 0, w: 0)
            luma.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            luma.biasVector = CIVector(x: -k / 2, y: -k / 2, z: -k / 2, w: 0)
            let kc = k * CGFloat(params.colorNoise)
            let chroma = CIFilter.colorMatrix()
            chroma.inputImage = random.transformed(by: CGAffineTransform(translationX: ox + 1777, y: oy + 911))
            chroma.rVector = CIVector(x: kc, y: 0, z: 0, w: 0)
            chroma.gVector = CIVector(x: 0, y: kc, z: 0, w: 0)
            chroma.bVector = CIVector(x: 0, y: 0, z: kc, w: 0)
            chroma.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            chroma.biasVector = CIVector(x: -kc / 2, y: -kc / 2, z: -kc / 2, w: 0)
            if let lumaImage = luma.outputImage, let chromaImage = chroma.outputImage {
                let noise = chromaImage.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: lumaImage])
                working = noise.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: working])
                    .cropped(to: target)
                if hasAlpha {
                    // Keep transparent areas clean: blend by the original alpha.
                    let alphaMask = CIFilter.colorMatrix()
                    alphaMask.inputImage = beforeNoise
                    alphaMask.rVector = CIVector(x: 0, y: 0, z: 0, w: 1)
                    alphaMask.gVector = CIVector(x: 0, y: 0, z: 0, w: 1)
                    alphaMask.bVector = CIVector(x: 0, y: 0, z: 0, w: 1)
                    alphaMask.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
                    if let mask = alphaMask.outputImage {
                        let blend = CIFilter.blendWithMask()
                        blend.inputImage = working
                        blend.backgroundImage = beforeNoise
                        blend.maskImage = mask
                        working = (blend.outputImage ?? working).cropped(to: target)
                    }
                }
            }
        }
        let toLinear = CIFilter.sRGBToneCurveToLinear()
        toLinear.inputImage = working
        return (toLinear.outputImage ?? working).cropped(to: target)
    }

    // MARK: - Rendering

    static func render(_ image: CIImage, colorSpace: CGColorSpace, sixteenBit: Bool, keepAlpha: Bool) throws -> CGImage {
        let context = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh])
        let rect = image.extent.integral
        guard let rendered = context.createCGImage(image, from: rect, format: sixteenBit ? .RGBA16 : .RGBA8,
                                                   colorSpace: colorSpace, deferred: false) else {
            throw CleanError(Phrase("mask.error.render"))
        }
        if keepAlpha { return rendered }
        // Same bytes, alpha ignored: writers store RGB only.
        guard let provider = rendered.dataProvider,
              let opaque = CGImage(width: rendered.width, height: rendered.height, bitsPerComponent: rendered.bitsPerComponent,
                                   bitsPerPixel: rendered.bitsPerPixel, bytesPerRow: rendered.bytesPerRow, space: colorSpace,
                                   bitmapInfo: CGBitmapInfo(rawValue: (rendered.bitmapInfo.rawValue & ~CGBitmapInfo.alphaInfoMask.rawValue)
                                       | CGImageAlphaInfo.noneSkipLast.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            return rendered
        }
        return opaque
    }

    static func outputColorSpace(for image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace, space.model == .rgb { return space }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    // MARK: - Whole file

    /// Masks `file` in place (it is the work copy). Returns the output size.
    static func apply(_ params: MaskParams, file: URL, format: MediaFormat, tools: Tools, work: WorkArea) async throws -> (Int, Int) {
        guard format.isMaskablePhoto else { throw CleanError(Phrase("mask.skip.format")) }
        let source = try loadSource(file)
        let input = CIImage(cgImage: source.image)
        let output = process(input, params: params, hasAlpha: source.hasAlpha)
        let space = outputColorSpace(for: source.image)
        let keepAlpha = source.hasAlpha && (format == .png || format == .tiff || format == .webp || format == .heic || format == .avif)
        let rendered = try render(output, colorSpace: space, sixteenBit: source.sixteenBit && format != .jpeg && format != .webp,
                                  keepAlpha: keepAlpha)
        if format == .webp {
            try await writeWebP(rendered, to: file, lossless: isLosslessWebP(file), quality: params.jpegQuality, tools: tools, work: work)
        } else {
            try write(rendered, to: file, format: format, params: params, orientation: source.orientation)
        }
        return (rendered.width, rendered.height)
    }

    static func write(_ image: CGImage, to url: URL, format: MediaFormat, params: MaskParams, orientation: Int?) throws {
        let type: UTType
        var props: [CFString: Any] = [:]
        switch format {
        case .jpeg:
            type = .jpeg
            props[kCGImageDestinationLossyCompressionQuality] = Double(params.jpegQuality) / 100
        case .png:
            type = .png
        case .heic:
            type = .heic
            props[kCGImageDestinationLossyCompressionQuality] = 0.99 // highest the encoder accepts for all inputs
        case .avif:
            type = UTType("public.avif") ?? .heic
            props[kCGImageDestinationLossyCompressionQuality] = 0.99 // AVIF refuses 1.0
        case .tiff:
            type = .tiff
            props[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5] // LZW, lossless
        default:
            throw CleanError(Phrase("mask.skip.format"))
        }
        if let orientation, orientation != 1 { props[kCGImagePropertyOrientation] = orientation }
        let temp = url.deletingLastPathComponent().appendingPathComponent("masked-\(UUID().uuidString).\(url.pathExtension)")
        guard let destination = CGImageDestinationCreateWithURL(temp as CFURL, type.identifier as CFString, 1, nil) else {
            throw CleanError(Phrase("mask.error.write"), details: "no destination for \(type.identifier)")
        }
        CGImageDestinationAddImage(destination, image, props as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: temp)
            throw CleanError(Phrase("mask.error.write"), details: "finalize \(type.identifier)")
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temp, backupItemName: nil, options: [.usingNewMetadataOnly])
    }

    static func isLosslessWebP(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 4096)) ?? Data()
        return head.range(of: Data("VP8L".utf8)) != nil && head.range(of: Data("VP8 ".utf8)) == nil
    }

    /// macOS cannot write WebP: encode with the bundled ffmpeg (libwebp).
    static func writeWebP(_ image: CGImage, to url: URL, lossless: Bool, quality: Int, tools: Tools, work: WorkArea) async throws {
        let png = work.url("webp-source-\(UUID().uuidString).png")
        guard let destination = CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CleanError(Phrase("mask.error.write"))
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CleanError(Phrase("mask.error.write")) }
        let out = work.url("webp-out-\(UUID().uuidString).webp")
        var args = ["-v", "error", "-i", png.path, "-c:v", "libwebp", "-map_metadata", "-1"]
        args += lossless ? ["-lossless", "1", "-compression_level", "6"] : ["-lossless", "0", "-quality", "\(quality)", "-preset", "photo"]
        args += ["-y", out.path]
        let result = try await tools.ffmpeg(args)
        try? FileManager.default.removeItem(at: png)
        guard result.succeeded, SafeWriter.fileSize(out) > 0 else {
            throw CleanError(Phrase("mask.error.write"), details: result.stderrString)
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: out, backupItemName: nil, options: [.usingNewMetadataOnly])
    }

    // MARK: - Preview

    struct Preview {
        /// Original frame.
        let before: CGImage
        /// Original with the same geometry as `after` (aligned for the split view).
        let beforeAligned: CGImage
        let after: CGImage
    }

    /// Before/after images at most `maxDimension` px, using the same parameters as the final result.
    static func preview(url: URL, params: MaskParams, maxDimension: CGFloat = 1400) -> Preview? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let full = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let largest = CGFloat(max(full.width, full.height))
        let factor = min(1, maxDimension / largest)
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(largest * factor),
            kCGImageSourceCreateThumbnailWithTransform: false,
        ]
        guard let small = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else { return nil }
        let pixelScale = Double(small.width) / Double(full.width)
        let alpha = small.alphaInfo
        let hasAlpha = !(alpha == .none || alpha == .noneSkipFirst || alpha == .noneSkipLast)
        let space = outputColorSpace(for: small)
        let output = process(CIImage(cgImage: small), params: params, hasAlpha: hasAlpha, pixelScale: pixelScale)
        let aligned = process(CIImage(cgImage: small), params: params.geometryOnly, hasAlpha: hasAlpha, pixelScale: pixelScale)
        guard let after = try? render(output, colorSpace: space, sixteenBit: false, keepAlpha: true),
              let beforeAligned = try? render(aligned, colorSpace: space, sixteenBit: false, keepAlpha: true) else { return nil }
        return Preview(before: small, beforeAligned: beforeAligned, after: after)
    }
}
