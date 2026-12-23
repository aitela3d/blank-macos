// Draws the icons of the phone version: the picture of the Mac icon on a full square (iOS rounds the corners itself).
// Usage: swift scripts/make-icons.swift   (writes into public/)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("public")

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func render(_ pixels: Int) -> CGImage? {
    let s = CGFloat(pixels)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
          let gradient = CGGradient(colorsSpace: space, colors: [color(0x3A3A3F), color(0x1E1E21)] as CFArray, locations: [0, 1]) else { return nil }
    ctx.drawLinearGradient(gradient, start: CGPoint(x: s / 2, y: s), end: CGPoint(x: s / 2, y: 0), options: [])
    let ring = s * 0.27, dot = s * 0.058
    ctx.setStrokeColor(color(0xE8E8EA, 0.92))
    ctx.setLineWidth(max(1, s * 0.034))
    ctx.strokeEllipse(in: CGRect(x: s / 2 - ring, y: s / 2 - ring, width: ring * 2, height: ring * 2))
    ctx.setFillColor(color(0xC2453D))
    ctx.fillEllipse(in: CGRect(x: s / 2 - dot, y: s / 2 - dot, width: dot * 2, height: dot * 2))
    return ctx.makeImage()
}

for (name, pixels) in [("icon.png", 64), ("apple-touch-icon.png", 180), ("icon-192.png", 192), ("icon-512.png", 512)] {
    let url = folder.appendingPathComponent(name)
    guard let image = render(pixels), let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { exit(1) }
    CGImageDestinationAddImage(file, image, nil)
    guard CGImageDestinationFinalize(file) else { exit(1) }
}
