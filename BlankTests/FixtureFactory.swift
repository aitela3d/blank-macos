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

    // MARK: - Excel and PowerPoint

    private static let xml = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n"
    private static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private static let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let extensions = #"xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships""#

    /// "xl/workbook.xml": [("worksheet", "worksheets/sheet1.xml")] → the .rels part. Links outside have "!" in front.
    private static func rels(_ links: [(type: String, target: String)]) -> String {
        let list = links.enumerated().map { index, link in
            let type = link.type.hasPrefix("http") ? link.type : "\(office)/\(link.type)"
            let external = link.target.hasPrefix("!")
            return #"<Relationship Id="rId\#(index + 1)" Type="\#(type)" Target="\#(external ? String(link.target.dropFirst()) : link.target)"\#(external ? #" TargetMode="External""# : "")/>"#
        }.joined()
        return xml + #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\#(list)</Relationships>"#
    }

    private static func contentTypes(_ overrides: [(part: String, type: String)]) -> String {
        let defaults = ["rels": "application/vnd.openxmlformats-package.relationships+xml", "xml": "application/xml", "jpeg": "image/jpeg", "mp4": "video/mp4",
                        "bin": "application/vnd.openxmlformats-officedocument.spreadsheetml.printerSettings", "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                        "vml": "application/vnd.openxmlformats-officedocument.vmlDrawing"]
            .sorted { $0.key < $1.key }.map { #"<Default Extension="\#($0.key)" ContentType="\#($0.value)"/>"# }.joined()
        let list = overrides.map { #"<Override PartName="/\#($0.part)" ContentType="application/\#($0.type)+xml"/>"# }.joined()
        return xml + #"<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\#(defaults)\#(list)</Types>"#
    }

    private static func properties(application: String) -> [(String, String)] {
        [("docProps/core.xml", xml + #"<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><dc:title>Secret plan</dc:title><dc:creator>Ivan Testov</dc:creator><cp:lastModifiedBy>Petr Editor</cp:lastModifiedBy><dcterms:created xsi:type="dcterms:W3CDTF">2024-05-01T09:00:00Z</dcterms:created><dcterms:modified xsi:type="dcterms:W3CDTF">2024-05-03T12:00:00Z</dcterms:modified></cp:coreProperties>"#),
         ("docProps/app.xml", xml + #"<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"><Application>\#(application)</Application><AppVersion>16.0300</AppVersion><Company>Testov LLC</Company></Properties>"#),
         ("docProps/custom.xml", xml + #"<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/custom-properties" xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes"><property fmtid="{D5CDD505-2E9C-101B-9397-08002B2CF9AE}" pid="2" name="ProjectCode"><vt:lpwstr>ALPHA-7</vt:lpwstr></property></Properties>"#),
         ("docMetadata/LabelInfo.xml", xml + #"<clbl:labelList xmlns:clbl="http://schemas.microsoft.com/office/2020/mipLabelMetadata"><clbl:label id="{5C0D6A1E-1111-2222-3333-444455556666}" enabled="1" method="Standard" siteId="{TENANT-TESTOV}"/></clbl:labelList>"#),
         ("customXml/item1.xml", #"<p:properties xmlns:p="http://schemas.microsoft.com/office/2006/metadata/properties"><documentManagement><Owner xmlns="urn:x"><UserInfo><DisplayName>Olga Sharepointova</DisplayName></UserInfo></Owner></documentManagement></p:properties>"#),
         ("_rels/.rels", "")]
    }

    private static let packageLinks: [(String, String)] = [
        ("http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties", "docProps/core.xml"),
        ("extended-properties", "docProps/app.xml"), ("custom-properties", "docProps/custom.xml"),
        ("http://schemas.openxmlformats.org/package/2006/relationships/metadata/thumbnail", "docProps/thumbnail.jpeg"),
        ("http://schemas.microsoft.com/office/2020/02/relationships/classificationlabels", "docMetadata/LabelInfo.xml"),
    ]
    private static let packageTypes: [(String, String)] = [
        ("docProps/core.xml", "vnd.openxmlformats-package.core-properties"), ("docProps/app.xml", "vnd.openxmlformats-officedocument.extended-properties"),
        ("docProps/custom.xml", "vnd.openxmlformats-officedocument.custom-properties"), ("docMetadata/LabelInfo.xml", "vnd.ms-office.classificationlabels"),
    ]

    private static func write(_ parts: [(String, String)], binary: [(String, Data)], mainPart: String, mainType: String, types: [(String, String)], to url: URL) throws {
        var items = [ZipItem(path: "[Content_Types].xml", data: Data(contentTypes([(mainPart, mainType)] + packageTypes + types).utf8), isDirectory: false)]
        for (path, text) in parts {
            let content = path == "_rels/.rels" ? rels([("officeDocument", mainPart)] + packageLinks) : text
            items.append(ZipItem(path: path, data: Data(content.utf8), isDirectory: false))
        }
        items += binary.map { ZipItem(path: $0.0, data: $0.1, isDirectory: false) }
        try ZipPackage.write(items, to: url)
    }

    /// The start of what Windows stores for a printer: its name in 32 UTF-16 characters.
    static func printerSettings(_ name: String) -> Data {
        var data = Data(name.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        data.append(Data(count: 220 - data.count))
        return data
    }

    /// A workbook with everything personal that Excel writes: folder path, note and discussion authors, printer,
    /// linked file, scenario, pivot table user, history of a shared workbook.
    static func makeXlsx(at url: URL, photo: Data) throws {
        let note = #"<comment ref="A1" authorId="0" shapeId="0"><text><r><rPr><b/><sz val="9"/></rPr><t>Anna Reviewer:</t></r><r><rPr><sz val="9"/></rPr><t xml:space="preserve">&#10;Check this number</t></r></text></comment>"#
        let placeholder = #"<comment ref="B1" authorId="1" shapeId="0" xr:uid="{7D1B0E8A-0001-4C5C-9D3E-1234567890AB}"><text><t>[Threaded comment] Is it final?</t></text></comment>"#
        let sheet = xml + #"<worksheet xmlns="\#(main)" \#(extensions)><sheetPr><pageSetUpPr fitToPage="1"/></sheetPr><dimension ref="A1:B2"/><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row><row r="2"><c r="A2"><v>42</v></c><c r="B2"><f>[1]Prices!$A$1+A2</f><v>50</v></c></row></sheetData><scenarios current="0"><scenario name="Best" locked="1" count="1" user="Ivan Testov" comment="Created by Ivan Testov on 5/1/2024"><inputCells r="A2" val="1"/></scenario></scenarios><hyperlinks><hyperlink ref="A1" r:id="rId4"/></hyperlinks><pageMargins left="0.7" right="0.7" top="0.75" bottom="0.75" header="0.3" footer="0.3"/><pageSetup paperSize="9" orientation="landscape" r:id="rId1"/><headerFooter><oddHeader>&amp;CReport</oddHeader></headerFooter><drawing r:id="rId2"/><legacyDrawing r:id="rId3"/></worksheet>"#
        let parts = properties(application: "Microsoft Excel") + [
            ("xl/workbook.xml", xml + #"<workbook xmlns="\#(main)" \#(extensions) mc:Ignorable="x15 xr" xmlns:x15="http://schemas.microsoft.com/office/spreadsheetml/2010/11/main" xmlns:xr="http://schemas.microsoft.com/office/spreadsheetml/2014/revision"><fileVersion appName="xl" lastEdited="7" lowestEdited="7" rupBuild="26026"/><fileSharing readOnlyRecommended="1" userName="Ivan Testov"/><workbookPr defaultThemeVersion="166925"/><mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"><mc:Choice Requires="x15"><x15ac:absPath url="C:\Users\ivan.testov\Documents\Клиенты\" xmlns:x15ac="http://schemas.microsoft.com/office/spreadsheetml/2010/11/ac"/></mc:Choice></mc:AlternateContent><xr:revisionPtr revIDLastSave="0" documentId="13_ncr:1_{0F3E1D2C-AAAA-BBBB-CCCC-DDDDEEEEFFFF}" xr6:coauthVersionLast="47" xmlns:xr6="http://schemas.microsoft.com/office/spreadsheetml/2016/revision6"/><bookViews><workbookView xWindow="0" yWindow="0" windowWidth="28800" windowHeight="12300"/></bookViews><sheets><sheet name="Бюджет" sheetId="1" r:id="rId1"/></sheets><externalReferences><externalReference r:id="rId2"/></externalReferences><definedNames><definedName name="Total">Бюджет!$B$2</definedName></definedNames><calcPr calcId="191029"/><customWorkbookViews><customWorkbookView name="Ivan Testov - Personal View" guid="{6DCD2A0F-1111-2222-3333-444455556666}" windowWidth="1" windowHeight="1" activeSheetId="1"/></customWorkbookViews><pivotCaches><pivotCache cacheId="1" r:id="rId6"/></pivotCaches></workbook>"#),
            ("xl/_rels/workbook.xml.rels", rels([("worksheet", "worksheets/sheet1.xml"), ("externalLink", "externalLinks/externalLink1.xml"), ("sharedStrings", "sharedStrings.xml"), ("styles", "styles.xml"),
                                                ("http://schemas.microsoft.com/office/2017/10/relationships/person", "persons/person.xml"), ("pivotCacheDefinition", "pivotCache/pivotCacheDefinition1.xml"),
                                                ("connections", "connections.xml"), ("revisionHeaders", "revisions/revisionHeaders.xml"), ("customXml", "../customXml/item1.xml")])),
            ("xl/worksheets/sheet1.xml", sheet),
            ("xl/worksheets/_rels/sheet1.xml.rels", rels([("printerSettings", "../printerSettings/printerSettings1.bin"), ("drawing", "../drawings/drawing1.xml"), ("vmlDrawing", "../drawings/vmlDrawing1.vml"),
                                                         ("hyperlink", "!https://example.com/plan"), ("comments", "../comments1.xml"), ("http://schemas.microsoft.com/office/2017/10/relationships/threadedComment", "../threadedComments/threadedComment1.xml")])),
            ("xl/sharedStrings.xml", xml + #"<sst xmlns="\#(main)" count="2" uniqueCount="2"><si><t>Доход Ivan Testov &amp; Co</t></si><si><t>Итого</t></si></sst>"#),
            ("xl/styles.xml", xml + #"<styleSheet xmlns="\#(main)"><fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf/></cellStyleXfs><cellXfs count="1"><xf xfId="0"/></cellXfs></styleSheet>"#),
            ("xl/comments1.xml", xml + #"<comments xmlns="\#(main)" \#(extensions) mc:Ignorable="xr" xmlns:xr="http://schemas.microsoft.com/office/spreadsheetml/2014/revision"><authors><author>Anna Reviewer</author><author>tc={7D1B0E8A-0001-4C5C-9D3E-1234567890AB}</author></authors><commentList>\#(note)\#(placeholder)</commentList></comments>"#),
            ("xl/threadedComments/threadedComment1.xml", xml + #"<ThreadedComments xmlns="http://schemas.microsoft.com/office/spreadsheetml/2018/threadedcomments"><threadedComment ref="B1" dT="2024-05-03T11:22:33.44" personId="{AAAAAAAA-0000-4000-8000-000000000001}" id="{7D1B0E8A-0001-4C5C-9D3E-1234567890AB}"><text>Is it final?</text></threadedComment></ThreadedComments>"#),
            ("xl/persons/person.xml", xml + #"<personList xmlns="http://schemas.microsoft.com/office/spreadsheetml/2018/threadedcomments"><person displayName="Boris Commenter" id="{AAAAAAAA-0000-4000-8000-000000000001}" userId="S::boris@testov.com::1234" providerId="AD"/></personList>"#),
            ("xl/drawings/drawing1.xml", xml + #"<xdr:wsDr xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><xdr:oneCellAnchor><xdr:from><xdr:col>3</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>3</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from><xdr:ext cx="900000" cy="600000"/><xdr:pic><xdr:nvPicPr><xdr:cNvPr id="2" name="Picture 1" descr="C:\Users\ivan.testov\Pictures\home.jpg"/><xdr:cNvPicPr/></xdr:nvPicPr><xdr:blipFill><a:blip xmlns:r="\#(office)" r:embed="rId1"/><a:stretch><a:fillRect/></a:stretch></xdr:blipFill><xdr:spPr><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></xdr:spPr></xdr:pic><xdr:clientData/></xdr:oneCellAnchor></xdr:wsDr>"#),
            ("xl/drawings/_rels/drawing1.xml.rels", rels([("image", "../media/image1.jpeg")])),
            ("xl/drawings/vmlDrawing1.vml", #"<xml xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office"><v:shape id="_x0000_s1025"><v:imagedata o:title="логотип Testov"/></v:shape></xml>"#),
            ("xl/externalLinks/externalLink1.xml", xml + #"<externalLink xmlns="\#(main)"><externalBook xmlns:r="\#(office)" r:id="rId1"><sheetNames><sheetName val="Prices"/></sheetNames><sheetDataSet><sheetData sheetId="0"><row r="1"><cell r="A1"><v>8</v></cell></row></sheetData></sheetDataSet></externalBook></externalLink>"#),
            ("xl/externalLinks/_rels/externalLink1.xml.rels", rels([("externalLinkPath", "!file:///C:\\Users\\ivan.testov\\Documents\\prices.xlsx")])),
            ("xl/connections.xml", xml + #"<connections xmlns="\#(main)"><connection id="1" sourceFile="C:\Users\ivan.testov\Data\base.accdb" name="base" type="5" refreshedVersion="8"><dbPr connection="Provider=Microsoft.ACE.OLEDB.12.0;Data Source=C:\Users\ivan.testov\Data\base.accdb;Mode=Read" command="Orders"/></connection></connections>"#),
            ("xl/pivotCache/pivotCacheDefinition1.xml", xml + #"<pivotCacheDefinition xmlns="\#(main)" refreshedBy="Ivan Testov" refreshedDate="45413.5" createdVersion="8" refreshedVersion="8" recordCount="0"><cacheSource type="worksheet"><worksheetSource ref="A1:B2" sheet="Бюджет"/></cacheSource><cacheFields count="0"/></pivotCacheDefinition>"#),
            ("xl/revisions/revisionHeaders.xml", xml + #"<headers xmlns="\#(main)" guid="{6DCD2A0F-1111-2222-3333-444455556667}"><header guid="{6DCD2A0F-1111-2222-3333-444455556667}" dateTime="2024-05-02T10:00:00" maxSheetId="2" userName="Petr Editor"/></headers>"#),
        ]
        let sheetML = "vnd.openxmlformats-officedocument.spreadsheetml."
        try write(parts, binary: [("xl/media/image1.jpeg", photo), ("docProps/thumbnail.jpeg", photo), ("xl/printerSettings/printerSettings1.bin", printerSettings("\\\\TESTOV-SRV\\HP LaserJet"))],
                  mainPart: "xl/workbook.xml", mainType: sheetML + "sheet.main", types: [
                    ("xl/worksheets/sheet1.xml", sheetML + "worksheet"), ("xl/sharedStrings.xml", sheetML + "sharedStrings"), ("xl/styles.xml", sheetML + "styles"), ("xl/comments1.xml", sheetML + "comments"),
                    ("xl/threadedComments/threadedComment1.xml", "vnd.ms-excel.threadedcomments"), ("xl/persons/person.xml", "vnd.ms-excel.person"), ("xl/drawings/drawing1.xml", "vnd.openxmlformats-officedocument.drawing"),
                    ("xl/externalLinks/externalLink1.xml", sheetML + "externalLink"), ("xl/connections.xml", sheetML + "connections"), ("xl/pivotCache/pivotCacheDefinition1.xml", sheetML + "pivotCacheDefinition"),
                    ("xl/revisions/revisionHeaders.xml", sheetML + "revisionHeaders")], to: url)
    }

    /// A presentation with notes of both kinds, history of changes, a linked video, an inserted workbook, photo and video.
    static func makePptx(at url: URL, photo: Data, video: Data, workbook: Data) throws {
        let spaces = #"xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="\#(office)" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main""#
        let empty = #"<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>"#
        func text(_ id: Int, _ name: String, _ text: String) -> String {
            #"<p:sp><p:nvSpPr><p:cNvPr id="\#(id)" name="\#(name)"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="600000" y="600000"/><a:ext cx="6000000" cy="900000"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr><p:txBody><a:bodyPr/><a:p><a:r><a:rPr lang="ru-RU"/><a:t>\#(text)</a:t></a:r></a:p></p:txBody></p:sp>"#
        }
        func picture(_ id: Int, _ name: String, _ alt: String, _ embed: String, media: String = "") -> String {
            #"<p:pic><p:nvPicPr><p:cNvPr id="\#(id)" name="\#(name)" descr="\#(alt)"/><p:cNvPicPr/><p:nvPr>\#(media)</p:nvPr></p:nvPicPr><p:blipFill><a:blip r:embed="\#(embed)"/><a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr><a:xfrm><a:off x="\#(id * 900_000)" y="2400000"/><a:ext cx="1200000" cy="900000"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>"#
        }
        let slide = text(2, "Title 1/2", "Отчёт Ivan Testov &amp; Co") + picture(3, "Picture 3", "отпуск 2024.jpg", "rId2")
            + picture(4, #"C:\Users\ivan.testov\clip.mp4"#, "График продаж", "rId2", media: #"<a:videoFile r:link="rId3"/>"#)
            + picture(5, "Video 5", "", "rId2", media: #"<a:videoFile r:link="rId4"/>"#)
            + #"<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="6" name="Table"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr><p:xfrm><a:off x="600000" y="4000000"/><a:ext cx="2000000" cy="900000"/></p:xfrm><a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/presentationml/2006/ole"><p:oleObj r:id="rId5" progId="Excel.Sheet.12"><p:embed/></p:oleObj></a:graphicData></a:graphic></p:graphicFrame>"#
        let master = #"<p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="FFFFFF"/></a:solidFill><a:effectLst/></p:bgPr></p:bg><p:spTree>\#(empty)</p:spTree></p:cSld>"#
        let fonts = #"<a:latin typeface="Arial"/><a:ea typeface=""/><a:cs typeface=""/>"#
        let line = #"<a:ln><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln>"#
        let fill = #"<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>"#
        let colors = [("dk1", "000000"), ("lt1", "FFFFFF"), ("dk2", "222222"), ("lt2", "EEEEEE"), ("accent1", "C2453D"), ("accent2", "3366CC"), ("accent3", "33AA55"), ("accent4", "AA8833"), ("accent5", "8833AA"), ("accent6", "33AAAA"), ("hlink", "0000FF"), ("folHlink", "800080")]
            .map { #"<a:\#($0.0)><a:srgbClr val="\#($0.1)"/></a:\#($0.0)>"# }.joined()
        let parts = properties(application: "Microsoft Office PowerPoint") + [
            ("ppt/presentation.xml", xml + #"<p:presentation \#(spaces)><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst><p:sldIdLst><p:sldId id="256" r:id="rId2"/></p:sldIdLst><p:sldSz cx="9144000" cy="6858000" type="screen4x3"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>"#),
            ("ppt/_rels/presentation.xml.rels", rels([("slideMaster", "slideMasters/slideMaster1.xml"), ("slide", "slides/slide1.xml"), ("commentAuthors", "commentAuthors.xml"), ("theme", "theme/theme1.xml"),
                                                     ("http://schemas.microsoft.com/office/2018/10/relationships/authors", "authors.xml"), ("http://schemas.microsoft.com/office/2016/11/relationships/changesInfo", "changesInfos/changesInfo1.xml"),
                                                     ("http://schemas.microsoft.com/office/2015/10/relationships/revisionInfo", "revisionInfo.xml"), ("printerSettings", "printerSettings/printerSettings1.bin"), ("customXml", "../customXml/item1.xml")])),
            ("ppt/slides/slide1.xml", xml + #"<p:sld \#(spaces)><p:cSld><p:spTree>\#(empty)\#(slide)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>"#),
            ("ppt/slides/_rels/slide1.xml.rels", rels([("slideLayout", "../slideLayouts/slideLayout1.xml"), ("image", "../media/image1.jpeg"), ("video", "!file:///C:\\Users\\ivan.testov\\Videos\\party.mp4"), ("video", "../media/media1.mp4"),
                                                      ("package", "../embeddings/Microsoft_Excel_Sheet1.xlsx"), ("comments", "../comments/comment1.xml"), ("http://schemas.microsoft.com/office/2018/10/relationships/comments", "../comments/modernComment_100_0.xml")])),
            ("ppt/slideLayouts/slideLayout1.xml", xml + #"<p:sldLayout \#(spaces) type="blank"><p:cSld name="Blank"><p:spTree>\#(empty)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>"#),
            ("ppt/slideLayouts/_rels/slideLayout1.xml.rels", rels([("slideMaster", "../slideMasters/slideMaster1.xml")])),
            ("ppt/slideMasters/slideMaster1.xml", xml + #"<p:sldMaster \#(spaces)>\#(master)<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/><p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst></p:sldMaster>"#),
            ("ppt/slideMasters/_rels/slideMaster1.xml.rels", rels([("slideLayout", "../slideLayouts/slideLayout1.xml"), ("theme", "../theme/theme1.xml")])),
            ("ppt/theme/theme1.xml", xml + #"<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="Office"><a:themeElements><a:clrScheme name="Office">\#(colors)</a:clrScheme><a:fontScheme name="Office"><a:majorFont>\#(fonts)</a:majorFont><a:minorFont>\#(fonts)</a:minorFont></a:fontScheme><a:fmtScheme name="Office"><a:fillStyleLst>\#(fill)\#(fill)\#(fill)</a:fillStyleLst><a:lnStyleLst>\#(line)\#(line)\#(line)</a:lnStyleLst><a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst><a:bgFillStyleLst>\#(fill)\#(fill)\#(fill)</a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>"#),
            ("ppt/commentAuthors.xml", xml + #"<p:cmAuthorLst \#(spaces)><p:cmAuthor id="0" name="Anna Reviewer" initials="AR" lastIdx="1" clrIdx="0"><p:extLst><p:ext uri="{19B8F6BF-5375-455C-9EA6-DF929625EA0E}"><p15:presenceInfo xmlns:p15="http://schemas.microsoft.com/office/powerpoint/2012/main" userId="S::anna@testov.com::77" providerId="AD"/></p:ext></p:extLst></p:cmAuthor></p:cmAuthorLst>"#),
            ("ppt/comments/comment1.xml", xml + #"<p:cmLst \#(spaces)><p:cm authorId="0" dt="2024-05-03T11:22:33.000" idx="1"><p:pos x="10" y="10"/><p:text>Поправить цвет</p:text><p:extLst><p:ext uri="{C676402C-5697-4E1C-873F-D02D1690AC5C}"><p15:threadingInfo xmlns:p15="http://schemas.microsoft.com/office/powerpoint/2012/main" timeZoneBias="-180"/></p:ext></p:extLst></p:cm></p:cmLst>"#),
            ("ppt/authors.xml", xml + #"<p188:authorLst xmlns:p188="http://schemas.microsoft.com/office/powerpoint/2018/8/main"><p188:author id="{BBBBBBBB-0000-4000-8000-000000000001}" name="Boris Commenter" initials="BC" userId="S::boris@testov.com::1234" providerId="AD"/></p188:authorLst>"#),
            ("ppt/comments/modernComment_100_0.xml", xml + #"<p188:cmLst xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:p188="http://schemas.microsoft.com/office/powerpoint/2018/8/main"><p188:cm id="{CCCCCCCC-0000-4000-8000-000000000001}" authorId="{BBBBBBBB-0000-4000-8000-000000000001}" created="2024-05-03T12:00:00.123"><p188:txBody><a:bodyPr/><a:p><a:r><a:t>Готово?</a:t></a:r></a:p></p188:txBody></p188:cm></p188:cmLst>"#),
            ("ppt/changesInfos/changesInfo1.xml", xml + #"<pc:chgInfo xmlns:pc="http://schemas.microsoft.com/office/powerpoint/2013/main/command"><pc:docChgLst><pc:chgData name="Petr Editor" userId="42" providerId="AD"/></pc:docChgLst></pc:chgInfo>"#),
            ("ppt/revisionInfo.xml", xml + #"<p1510:revInfo xmlns:p1510="http://schemas.microsoft.com/office/powerpoint/2015/10/main"><p1510:revLst><p1510:client id="{DDDDDDDD-0000-4000-8000-000000000001}" v="4" dt="2024-05-03T12:10:00.000"/></p1510:revLst></p1510:revInfo>"#),
        ]
        let show = "vnd.openxmlformats-officedocument.presentationml."
        try write(parts, binary: [("ppt/media/image1.jpeg", photo), ("docProps/thumbnail.jpeg", photo), ("ppt/media/media1.mp4", video), ("ppt/embeddings/Microsoft_Excel_Sheet1.xlsx", workbook),
                                  ("ppt/printerSettings/printerSettings1.bin", printerSettings("TESTOV-SRV Canon"))],
                  mainPart: "ppt/presentation.xml", mainType: show + "presentation.main", types: [
                    ("ppt/slides/slide1.xml", show + "slide"), ("ppt/slideLayouts/slideLayout1.xml", show + "slideLayout"), ("ppt/slideMasters/slideMaster1.xml", show + "slideMaster"), ("ppt/theme/theme1.xml", "vnd.openxmlformats-officedocument.theme"),
                    ("ppt/commentAuthors.xml", show + "commentAuthors"), ("ppt/comments/comment1.xml", show + "comments"), ("ppt/authors.xml", "vnd.ms-powerpoint.authors"), ("ppt/comments/modernComment_100_0.xml", "vnd.ms-powerpoint.comments"),
                    ("ppt/changesInfos/changesInfo1.xml", "vnd.ms-powerpoint.changesinfo"), ("ppt/revisionInfo.xml", "vnd.ms-powerpoint.revisioninfo")], to: url)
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
        var tags = ["-metadata", "title=Secret song", "-metadata", "artist=Ivan Testov", "-metadata", "album=Home",
                    "-metadata", "date=2024", "-metadata", "comment=recorded at home", "-metadata", "encoder=FixtureRec"]
        if [.mp3, .flac, .ogg, .opus].contains(format) { tags += ["-metadata", "location=+55.7512+037.6184/"] }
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
