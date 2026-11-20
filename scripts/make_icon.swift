// Renders the app icon (graphite squircle, thin light ring, small muted-red dot) into
// Blank/Resources/Assets.xcassets/AppIcon.appiconset in all macOS sizes.
// Usage: swift scripts/make_icon.swift
import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let iconSet = root.appendingPathComponent("Blank/Resources/Assets.xcassets/AppIcon.appiconset")

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

func render(pixels: Int) -> CGImage? {
    let s = CGFloat(pixels)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS icon grid: 824/1024 body, centered, continuous corners.
    let inset = s * 100 / 1024
    let body = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = body.width * 0.225
    let squircle = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: body).cgPath

    // Soft drop shadow.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: color(0x000000, 0.45))
    ctx.addPath(squircle)
    ctx.setFillColor(color(0x26262A))
    ctx.fillPath()
    ctx.restoreGState()

    // Graphite gradient body.
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    if let gradient = CGGradient(colorsSpace: space, colors: [color(0x3A3A3F), color(0x1E1E21)] as CFArray, locations: [0, 1]) {
        ctx.drawLinearGradient(gradient, start: CGPoint(x: body.midX, y: body.maxY), end: CGPoint(x: body.midX, y: body.minY), options: [])
    }
    // Subtle inner top highlight.
    ctx.setStrokeColor(color(0xFFFFFF, 0.08))
    ctx.setLineWidth(max(1, s * 0.004))
    ctx.addPath(squircle)
    ctx.strokePath()
    ctx.restoreGState()

    // Thin light ring.
    let center = CGPoint(x: body.midX, y: body.midY)
    let ringRadius = body.width * 0.27
    let ringWidth = max(1, body.width * (pixels <= 32 ? 0.05 : 0.032))
    ctx.setStrokeColor(color(0xE8E8EA, 0.92))
    ctx.setLineWidth(ringWidth)
    ctx.addEllipse(in: CGRect(x: center.x - ringRadius, y: center.y - ringRadius, width: ringRadius * 2, height: ringRadius * 2))
    ctx.strokePath()

    // Small muted-red dot in the center.
    let dotRadius = body.width * (pixels <= 32 ? 0.075 : 0.055)
    ctx.setFillColor(color(0xC2453D))
    ctx.fillEllipse(in: CGRect(x: center.x - dotRadius, y: center.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2))

    return ctx.makeImage()
}

func writePNG(_ image: CGImage, to url: URL) -> Bool {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(dest, image, nil)
    return CGImageDestinationFinalize(dest)
}

try? FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        guard let image = render(pixels: pixels), writePNG(image, to: iconSet.appendingPathComponent(name)) else {
            FileHandle.standardError.write(Data("failed to render \(name)\n".utf8))
            exit(1)
        }
        images.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
if let data = try? JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]) {
    try? data.write(to: iconSet.appendingPathComponent("Contents.json"))
}
print("Icon written to \(iconSet.path)")
