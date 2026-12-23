import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Animated GIF, WebP, PNG, HEIC and AVIF: macOS decodes the frames one by one (with transparency and
/// exact timing), and ffmpeg makes a new animation or a video from them.
enum Animation {
    static let maxFrames = 6000

    private static func open(_ url: URL) -> CGImageSource? {
        CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    static func isAnimated(_ url: URL) -> Bool {
        guard let source = open(url), CGImageSourceGetCount(source) > 1 else { return false }
        return delay(source, index: 0) != nil
    }

    /// Seconds one frame is shown; nil when the file is not an animation.
    private static func delay(_ source: CGImageSource, index: Int) -> Double? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else { return nil }
        let keys: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
            (kCGImagePropertyAVISDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
        ]
        for (dictionary, unclamped, clamped) in keys {
            guard let values = props[dictionary] as? [CFString: Any],
                  let value = (values[unclamped] ?? values[clamped]) as? NSNumber else { continue }
            // Browsers show frames without a sensible time for 0.1 s.
            return value.doubleValue < 0.011 ? 0.1 : value.doubleValue
        }
        return nil
    }

    struct Frames {
        /// ffmpeg "concat" list of the frames with their times.
        let list: URL
        let duration: Double
        let hasAlpha: Bool
    }

    /// Saves every frame as a PNG in the work area. `opaque`: transparent parts become white.
    static func extract(_ url: URL, opaque: Bool, work: WorkArea) throws -> Frames {
        guard let source = open(url) else { throw CleanError(Phrase("clean.error.decode.original")) }
        let count = CGImageSourceGetCount(source)
        guard count <= maxFrames else { throw CleanError(Phrase("convert.error.frames", maxFrames)) }
        let folder = work.url("frames")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var list = "ffconcat version 1.0\n"
        var total = 0.0
        var hasAlpha = false
        for index in 0..<count {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let raw = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCache: false] as CFDictionary) else {
                    throw CleanError(Phrase("clean.error.decode.original"), details: "frame \(index + 1)")
                }
                let image = try ImageConverter.prepared(raw, orientation: .up, traits: ImageConverter.Traits(alpha: !opaque))
                hasAlpha = hasAlpha || ImageConverter.hasAlpha(image)
                let name = "\(index).png"
                guard let destination = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL,
                                                                        UTType.png.identifier as CFString, 1, nil) else {
                    throw CleanError(Phrase("convert.error.write"))
                }
                CGImageDestinationAddImage(destination, image, nil)
                guard CGImageDestinationFinalize(destination) else { throw CleanError(Phrase("convert.error.write"), details: name) }
                let time = delay(source, index: index) ?? 0.1
                total += time
                list += "file \(name)\noption framerate 1000\nduration \(String(format: "%.3f", time))\n"
            }
        }
        // The last frame needs a second mention, otherwise its time is ignored.
        list += "file \(count - 1).png\noption framerate 1000\n"
        let listURL = folder.appendingPathComponent("list.ffconcat")
        try Data(list.utf8).write(to: listURL)
        return Frames(list: listURL, duration: total, hasAlpha: hasAlpha)
    }
}
