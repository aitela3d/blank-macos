import CoreGraphics
import Foundation

/// Structural similarity (Wang et al. 2004) on luminance, with the reference implementation's
/// automatic downsampling (factor = max(1, round(min(h, w) / 256))), 11×11 Gaussian window σ = 1.5.
enum SSIM {
    static func luminance(_ image: CGImage) -> (width: Int, height: Int, values: [Double])? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var values = [Double](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            values[i] = 0.299 * Double(pixels[i * 4]) + 0.587 * Double(pixels[i * 4 + 1]) + 0.114 * Double(pixels[i * 4 + 2])
        }
        return (width, height, values)
    }

    static func compute(_ a: CGImage, _ b: CGImage) -> Double? {
        guard let la = luminance(a), let lb = luminance(b) else { return nil }
        let width = min(la.width, lb.width), height = min(la.height, lb.height)
        func crop(_ l: (width: Int, height: Int, values: [Double])) -> [Double] {
            var out = [Double](repeating: 0, count: width * height)
            for y in 0..<height { for x in 0..<width { out[y * width + x] = l.values[y * l.width + x] } }
            return out
        }
        var x = crop(la), y = crop(lb)
        var w = width, h = height
        let factor = max(1, Int((Double(min(w, h)) / 256).rounded()))
        if factor > 1 {
            x = downsample(x, w, h, factor)
            y = downsample(y, w, h, factor)
            w /= factor
            h /= factor
        }
        return ssim(x, y, w, h)
    }

    private static func downsample(_ v: [Double], _ w: Int, _ h: Int, _ f: Int) -> [Double] {
        let nw = w / f, nh = h / f
        var out = [Double](repeating: 0, count: nw * nh)
        for y in 0..<nh {
            for x in 0..<nw {
                var sum = 0.0
                for dy in 0..<f { for dx in 0..<f { sum += v[(y * f + dy) * w + x * f + dx] } }
                out[y * nw + x] = sum / Double(f * f)
            }
        }
        return out
    }

    private static func ssim(_ x: [Double], _ y: [Double], _ w: Int, _ h: Int) -> Double {
        let radius = 5
        var kernel = [Double]()
        let twoSigmaSquared = 2.0 * 1.5 * 1.5
        for dy in -radius...radius {
            for dx in -radius...radius {
                let distance = Double(dx * dx + dy * dy)
                kernel.append(Foundation.exp(-distance / twoSigmaSquared))
            }
        }
        let total = kernel.reduce(0, +)
        kernel = kernel.map { $0 / total }
        let c1: Double = (0.01 * 255) * (0.01 * 255)
        let c2: Double = (0.03 * 255) * (0.03 * 255)
        var sum = 0.0
        var count = 0
        for cy in radius..<(h - radius) {
            for cx in radius..<(w - radius) {
                var mx = 0.0, my = 0.0, sxx = 0.0, syy = 0.0, sxy = 0.0
                var k = 0
                for dy in -radius...radius {
                    let row = (cy + dy) * w
                    for dx in -radius...radius {
                        let a = x[row + cx + dx], b = y[row + cx + dx], g = kernel[k]
                        mx += g * a; my += g * b; sxx += g * a * a; syy += g * b * b; sxy += g * a * b
                        k += 1
                    }
                }
                let vx = sxx - mx * mx, vy = syy - my * my, cov = sxy - mx * my
                sum += ((2 * mx * my + c1) * (2 * cov + c2)) / ((mx * mx + my * my + c1) * (vx + vy + c2))
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 0
    }
}
