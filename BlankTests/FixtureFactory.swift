import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Blank

/// Creates test files of every supported format, with realistic metadata, entirely locally.
enum FixtureFactory {
    enum FixtureError: Error { case cannotCreate(String) }

    static let latitude = 55.751244
    static let longitude = 37.618423

    // MARK: - Images

    /// Deterministic "photo-like" picture: gradients, shapes and fine texture.
    static func pattern(width: Int = 800, height: Int = 600, seed: UInt32 = 1) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw FixtureError.cannotCreate("context")
        }
        let w = CGFloat(width), h = CGFloat(height)
        if let gradient = CGGradient(colorsSpace: space,
                                     colors: [CGColor(srgbRed: 0.15, green: 0.35, blue: 0.6, alpha: 1),
                                              CGColor(srgbRed: 0.9, green: 0.7, blue: 0.4, alpha: 1)] as CFArray,
                                     locations: [0, 1]) {
            ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: w, y: h), options: [])
        }
        var state = seed
        func rnd() -> CGFloat {
            state = state &* 1_664_525 &+ 1_013_904_223
            return CGFloat(state >> 8) / CGFloat(1 << 24)
        }
        for _ in 0..<40 {
            ctx.setFillColor(CGColor(srgbRed: rnd(), green: rnd(), blue: rnd(), alpha: 0.6))
            let r = CGRect(x: rnd() * w, y: rnd() * h, width: 20 + rnd() * w / 4, height: 20 + rnd() * h / 4)
            if rnd() > 0.5 { ctx.fillEllipse(in: r) } else { ctx.fill(r) }
        }
        // Fine texture so the picture is not flat (realistic for SSIM).
        for y in stride(from: 0, to: height, by: 3) {
            for x in stride(from: 0, to: width, by: 3) {
                ctx.setFillColor(CGColor(gray: rnd(), alpha: 0.08))
                ctx.fill(CGRect(x: x, y: y, width: 3, height: 3))
            }
        }
        guard let image = ctx.makeImage() else { throw FixtureError.cannotCreate("image") }
        return image
    }

    static func writeImage(_ image: CGImage, to url: URL, type: UTType, properties: [CFString: Any] = [:]) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw FixtureError.cannotCreate("destination \(type.identifier)")
        }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw FixtureError.cannotCreate("finalize \(type.identifier)") }
    }

    /// EXIF/TIFF/GPS properties written through ImageIO.
    static func cameraProperties(orientation: Int = 1) -> [CFString: Any] {
        [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "TestMake",
                kCGImagePropertyTIFFModel: "TestCam 3000",
                kCGImagePropertyTIFFArtist: "Ivan Testov",
                kCGImagePropertyTIFFSoftware: "FixtureFactory 1.0",
                kCGImagePropertyTIFFDateTime: "2024:05:01 12:34:56",
            ] as [CFString: Any],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2024:05:01 12:34:56",
                kCGImagePropertyExifLensModel: "Test Lens 50mm",
                kCGImagePropertyExifBodySerialNumber: "SN123456",
                kCGImagePropertyExifISOSpeedRatings: [200],
                kCGImagePropertyExifFNumber: 2.8,
                kCGImagePropertyExifExposureTime: 0.01,
                kCGImagePropertyExifFocalLength: 50.0,
            ] as [CFString: Any],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: latitude,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: longitude,
                kCGImagePropertyGPSLongitudeRef: "E",
                kCGImagePropertyGPSAltitude: 150.0,
            ] as [CFString: Any],
        ]
    }

    static func makeJPEG(at url: URL, width: Int = 800, height: Int = 600, orientation: Int = 1) throws {
        var props = cameraProperties(orientation: orientation)
        props[kCGImageDestinationLossyCompressionQuality] = 0.92
        try writeImage(try pattern(width: width, height: height), to: url, type: .jpeg, properties: props)
    }

    /// PNG with a ComfyUI-style "prompt"/"workflow" tEXt chunk and a camera eXIf block.
    static func makeAIPNG(at url: URL) throws {
        try writeImage(try pattern(width: 512, height: 384, seed: 7), to: url, type: .png, properties: cameraProperties())
        let prompt = #"{"3": {"class_type": "KSampler", "inputs": {"seed": 42, "steps": 20, "cfg": 7.0}}, "6": {"class_type": "CLIPTextEncode", "inputs": {"text": "a cat in space"}}}"#
        let workflow = #"{"last_node_id": 9, "nodes": [{"id": 3, "type": "KSampler"}], "version": 0.4}"#
        try insertPNGChunks(into: url, chunks: [
            pngTextChunk(keyword: "prompt", text: prompt),
            pngTextChunk(keyword: "workflow", text: workflow),
            pngTextChunk(keyword: "parameters", text: "a cat in space\nNegative prompt: blurry\nSteps: 20, Sampler: Euler a, CFG scale: 7"),
        ])
    }

    static func pngTextChunk(keyword: String, text: String) -> Data {
        var payload = Data(keyword.utf8)
        payload.append(0)
        payload.append(Data(text.utf8))
        return pngChunk(type: "tEXt", data: payload)
    }

    static func pngChunk(type: String, data: Data) -> Data {
        var chunk = Data()
        var length = UInt32(data.count).bigEndian
        chunk.append(Data(bytes: &length, count: 4))
        let typeAndData = Data(type.utf8) + data
        chunk.append(typeAndData)
        var crc = CRC32.checksum(typeAndData).bigEndian
        chunk.append(Data(bytes: &crc, count: 4))
        return chunk
    }

    /// Inserts chunks right before IEND.
    static func insertPNGChunks(into url: URL, chunks: [Data]) throws {
        var data = try Data(contentsOf: url)
        guard let iend = data.range(of: Data("IEND".utf8)) else { throw FixtureError.cannotCreate("IEND") }
        let insertAt = iend.lowerBound - 4 // length field precedes the type
        data.insert(contentsOf: chunks.reduce(Data(), +), at: insertAt)
        try data.write(to: url)
    }

    // MARK: - exiftool writes (bundled tool)

    static func exiftoolWrite(_ args: [String], file: URL) async throws {
        guard let tools = Tools.bundled() else { throw FixtureError.cannotCreate("tools") }
        let result = try await tools.exiftool(["-overwrite_original", "-m"] + args + [file.path])
        guard result.succeeded else { throw FixtureError.cannotCreate("exiftool: \(result.stderrString)") }
    }

    // MARK: - DOCX

    static func makeDocx(at url: URL, paragraphs: [String] = ["Hello world.", "Второй абзац текста."]) throws {
        let body = paragraphs.map {
            #"<w:p w:rsidR="00A1B2C3" w:rsidRDefault="00A1B2C3"><w:r w:rsidRPr="00D4E5F6"><w:t xml:space="preserve">\#($0)</w:t></w:r></w:p>"#
        }.joined()
        let document = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><w:body>\(body)<w:p><w:ins w:id="1" w:author="Petr Editor" w:date="2024-05-02T10:00:00Z"><w:r><w:t>Inserted.</w:t></w:r></w:ins><w:commentRangeStart w:id="0"/><w:r><w:t>Commented</w:t></w:r><w:commentRangeEnd w:id="0"/><w:r><w:commentReference w:id="0"/></w:r></w:p><w:sectPr w:rsidR="00A1B2C3"/></w:body></w:document>
        """
        let comments = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:comments xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:comment w:id="0" w:author="Anna Reviewer" w:date="2024-05-03T11:00:00Z" w:initials="AR"><w:p><w:r><w:t>Nice</w:t></w:r></w:p></w:comment></w:comments>
        """
        let settings = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:settings xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:zoom w:percent="100"/><w:rsids><w:rsidRoot w:val="00A1B2C3"/><w:rsid w:val="00A1B2C3"/><w:rsid w:val="00D4E5F6"/></w:rsids></w:settings>
        """
        let people = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w15:people xmlns:w15="http://schemas.microsoft.com/office/word/2012/wordml"><w15:person w15:author="Anna Reviewer"><w15:presenceInfo w15:providerId="None" w15:userId="Anna Reviewer"/></w15:person></w15:people>
        """
        let core = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><dc:title>Secret plan</dc:title><dc:creator>Ivan Testov</dc:creator><cp:lastModifiedBy>Petr Editor</cp:lastModifiedBy><cp:revision>7</cp:revision><dcterms:created xsi:type="dcterms:W3CDTF">2024-05-01T09:00:00Z</dcterms:created><dcterms:modified xsi:type="dcterms:W3CDTF">2024-05-03T12:00:00Z</dcterms:modified></cp:coreProperties>
        """
        let app = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"><Application>Microsoft Office Word</Application><AppVersion>16.0000</AppVersion><Company>Testov LLC</Company><TotalTime>42</TotalTime><Pages>1</Pages></Properties>
        """
        let custom = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/custom-properties" xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes"><property fmtid="{D5CDD505-2E9C-101B-9397-08002B2CF9AE}" pid="2" name="ProjectCode"><vt:lpwstr>ALPHA-7</vt:lpwstr></property></Properties>
        """
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/comments.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.comments+xml"/><Override PartName="/word/settings.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml"/><Override PartName="/word/people.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.people+xml"/><Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/><Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/><Override PartName="/docProps/custom.xml" ContentType="application/vnd.openxmlformats-officedocument.custom-properties+xml"/></Types>
        """
        let rels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/><Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/><Relationship Id="rId4" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/custom-properties" Target="docProps/custom.xml"/></Relationships>
        """
        let docRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments" Target="comments.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings" Target="settings.xml"/><Relationship Id="rId3" Type="http://schemas.microsoft.com/office/2011/relationships/people" Target="people.xml"/></Relationships>
        """
        let items: [ZipItem] = [
            ZipItem(path: "[Content_Types].xml", data: Data(contentTypes.utf8), isDirectory: false),
            ZipItem(path: "_rels/.rels", data: Data(rels.utf8), isDirectory: false),
            ZipItem(path: "word/document.xml", data: Data(document.utf8), isDirectory: false),
            ZipItem(path: "word/_rels/document.xml.rels", data: Data(docRels.utf8), isDirectory: false),
            ZipItem(path: "word/comments.xml", data: Data(comments.utf8), isDirectory: false),
            ZipItem(path: "word/settings.xml", data: Data(settings.utf8), isDirectory: false),
            ZipItem(path: "word/people.xml", data: Data(people.utf8), isDirectory: false),
            ZipItem(path: "docProps/core.xml", data: Data(core.utf8), isDirectory: false),
            ZipItem(path: "docProps/app.xml", data: Data(app.utf8), isDirectory: false),
            ZipItem(path: "docProps/custom.xml", data: Data(custom.utf8), isDirectory: false),
        ]
        try ZipPackage.write(items, to: url)
    }

    // MARK: - Video / audio (bundled ffmpeg)

    static func ffmpeg(_ args: [String]) async throws {
        guard let tools = Tools.bundled() else { throw FixtureError.cannotCreate("tools") }
        let result = try await tools.ffmpeg(["-v", "error", "-y"] + args)
        guard result.succeeded else { throw FixtureError.cannotCreate("ffmpeg: \(result.stderrString)") }
    }

    static let mediaTags = [
        "-metadata", "title=Secret clip", "-metadata", "artist=Ivan Testov", "-metadata", "comment=shot at home",
        "-metadata", "creation_time=2024-05-01T10:00:00Z", "-metadata", "encoder=FixtureCam 1.0",
    ]

    /// Video with metadata, a GPS location (where the container supports it) and audio.
    static func makeVideo(at url: URL, format: MediaFormat, seconds: Double = 1) async throws {
        let inputs = ["-f", "lavfi", "-i", "testsrc2=duration=\(seconds):size=320x240:rate=25",
                      "-f", "lavfi", "-i", "sine=frequency=440:duration=\(seconds)"]
        var codec: [String]
        switch format {
        case .webm: codec = ["-c:v", "libvpx-vp9", "-b:v", "300k", "-c:a", "libopus"]
        case .avi: codec = ["-c:v", "mpeg4", "-q:v", "5", "-c:a", "libmp3lame"]
        case .mkv: codec = ["-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac", "-metadata:s:a:0", "language=rus", "-metadata:s:v:0", "title=Camera track"]
        case .mpeg: codec = ["-c:v", "mpeg2video", "-q:v", "4", "-c:a", "mp2"]
        default: codec = ["-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac"]
        }
        var tags = mediaTags
        if format.isQuickTimeFamily || format == .mkv || format == .webm {
            tags += ["-metadata", "location=+55.7512+037.6184/"]
        }
        let extra = format.isQuickTimeFamily ? ["-movflags", "+use_metadata_tags"] : []
        try await ffmpeg(inputs + codec + tags + extra + ["-shortest", url.path])
    }

    static func makeAudio(at url: URL, format: MediaFormat) async throws {
        let codec: [String] = switch format {
        case .mp3: ["-c:a", "libmp3lame", "-b:a", "128k"]
        case .wav: ["-c:a", "pcm_s16le", "-write_bext", "1", "-metadata", "originator=IvanRec", "-metadata", "description=Secret take"]
        case .flac: ["-c:a", "flac"]
        case .ogg: ["-c:a", "libvorbis", "-q:a", "3"]
        case .opus: ["-c:a", "libopus", "-b:a", "64k"]
        case .aiff: ["-c:a", "pcm_s16be", "-write_id3v2", "1"]
        default: ["-c:a", "aac", "-b:a", "128k"]
        }
        let tags = ["-metadata", "title=Secret song", "-metadata", "artist=Ivan Testov", "-metadata", "album=Home",
                    "-metadata", "date=2024", "-metadata", "comment=recorded at home", "-metadata", "encoder=FixtureRec"]
        try await ffmpeg(["-f", "lavfi", "-i", "sine=frequency=440:duration=1"] + codec + tags + [url.path])
    }

    /// Inkscape-style SVG with an exporter comment, RDF metadata, editor attributes holding a
    /// home-folder path and a document title.
    static func makeSVG(at url: URL) throws {
        let svg = """
        <?xml version="1.0" encoding="UTF-8" standalone="no"?>
        <!-- Created with Inkscape (http://www.inkscape.org/) -->
        <svg width="200" height="120" viewBox="0 0 200 120" version="1.1" id="svg5"
           inkscape:version="1.3.2 (091e20e, 2023-11-25)" sodipodi:docname="Секретный логотип.svg"
           inkscape:export-filename="/Users/ivan/Desktop/logo.png" aria-label="Logo of Ivan Testov"
           xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape"
           xmlns:sodipodi="http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd"
           xmlns="http://www.w3.org/2000/svg" xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
           xmlns:cc="http://creativecommons.org/ns#" xmlns:dc="http://purl.org/dc/elements/1.1/">
          <sodipodi:namedview id="namedview7" pagecolor="#ffffff" inkscape:zoom="2.5" inkscape:current-layer="layer1" />
          <title id="title1">Logo of Ivan Testov</title>
          <metadata id="metadata1"><rdf:RDF><cc:Work rdf:about="">
            <dc:creator><cc:Agent><dc:title>Ivan Testov</dc:title></cc:Agent></dc:creator>
            <dc:date>2024-05-01</dc:date><dc:description>Made at home in Moscow</dc:description>
          </cc:Work></rdf:RDF></metadata>
          <defs id="defs2"><linearGradient id="g"><stop offset="0" stop-color="#c2453d"/><stop offset="1" stop-color="#1c1c1e"/></linearGradient></defs>
          <g inkscape:label="Слой 1" inkscape:groupmode="layer" id="layer1">
            <rect x="10" y="10" width="180" height="100" rx="12" fill="url(#g)" id="rect1" />
            <circle cx="60" cy="60" r="30" fill="#ffffff" sodipodi:nodetypes="cc" id="c1" />
            <text x="100" y="70" font-size="20" fill="#fff" id="t1"><title>Tooltip stays</title>Blank</text>
          </g>
        </svg>
        """
        try Data(svg.utf8).write(to: url)
    }

    // MARK: - PDF

    static func makePDF(at url: URL, pages: Int = 2) async throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let info: [CFString: Any] = [
            kCGPDFContextAuthor: "Ivan Testov",
            kCGPDFContextCreator: "FixtureWriter 2.0",
            kCGPDFContextTitle: "Secret report",
            kCGPDFContextSubject: "Budget",
            kCGPDFContextKeywords: ["private", "plan"],
        ]
        guard let context = CGContext(url as CFURL, mediaBox: &box, info as CFDictionary) else {
            throw FixtureError.cannotCreate("pdf")
        }
        for page in 0..<pages {
            context.beginPDFPage(nil)
            let text = NSAttributedString(string: "Page \(page + 1). Hello PDF world, привет мир.",
                                          attributes: [.font: NSFont.systemFont(ofSize: 18)])
            let line = CTLineCreateWithAttributedString(text)
            context.textPosition = CGPoint(x: 72, y: 760)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        // Incremental XMP update (the kind of history exiftool alone cannot erase).
        try await exiftoolWrite(["-XMP-dc:Creator=Ivan Testov", "-XMP-xmp:CreatorTool=Secret Tool"], file: url)
    }

    /// Minimal ReportLab-style PDF: non-embedded Helvetica with WinAnsiEncoding ("€" is byte 0x80).
    /// A Quartz rebuild re-encodes the font and turns "€" into "¤", so it must be cleaned in place.
    static func makeLegacyFontPDF(at url: URL, author: String = "Ivan Testov", title: String = "Secret (draft) report") throws {
        let content = "BT /F1 18 Tf 72 760 Td (Price: 100 \\200, 5 \\243, smart \\223quotes\\224) Tj ET"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Author (\(author)) /Title (\(title)) /Producer (ReportLab PDF Library) /CreationDate (D:20240501120000+00'00') >>",
        ]
        var pdf = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, body) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(body)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 6 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        try Data(pdf.utf8).write(to: url)
    }

    // MARK: - Extended attributes

    static func addDownloadXattrs(to url: URL) throws {
        let quarantine = "0083;\(String(Int(Date().timeIntervalSince1970), radix: 16));Safari;3B1E8C2A-0000-4000-8000-000000000000"
        guard XAttr.set("com.apple.quarantine", value: Data(quarantine.utf8), on: url) else { throw FixtureError.cannotCreate("quarantine") }
        let whereFroms = try PropertyListSerialization.data(fromPropertyList: ["https://example.com/photo.jpg", "https://example.com/"], format: .binary, options: 0)
        guard XAttr.set("com.apple.metadata:kMDItemWhereFroms", value: whereFroms, on: url) else { throw FixtureError.cannotCreate("wherefroms") }
        let tags = try PropertyListSerialization.data(fromPropertyList: ["Secret\n6"], format: .binary, options: 0)
        guard XAttr.set("com.apple.metadata:_kMDItemUserTags", value: tags, on: url) else { throw FixtureError.cannotCreate("tags") }
    }
}
