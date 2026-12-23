import PDFKit
import XCTest
@testable import Blank

final class TextFormatTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = try TestSupport.makeTempDirectory("BlankTextFormatTests")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Fixtures

    static let pngBytes: Data = {
        let image = (try? FixtureFactory.pattern(width: 80, height: 60)).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        return image ?? Data()
    }()

    static let drawing = """
    <w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="762000" cy="571500"/><wp:docPr id="1" name="Picture 1"/><a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr><pic:cNvPr id="1" name="image1.png"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="rIdImg"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="762000" cy="571500"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing>
    """

    static let table = #"<w:tbl><w:tblPr><w:tblW w:w="0" w:type="auto"/></w:tblPr><w:tr><w:tc><w:p><w:r><w:t>Ячейка таблицы 1</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Цена 100 руб.</w:t></w:r></w:p></w:tc></w:tr></w:tbl>"#

    static func richDocx(at url: URL) throws {
        let body = """
        <w:p w:rsidR="001"><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Заголовок документа</w:t></w:r></w:p>\
        <w:p><w:r w:rsidR="002"><w:t xml:space="preserve">Обычный текст и </w:t></w:r><w:r><w:rPr><w:b/></w:rPr><w:t>жирное слово</w:t></w:r><w:r w:rsidRPr="003"><w:t xml:space="preserve"> в абзаце &amp; символ.</w:t></w:r><w:proofErr w:type="spellStart"/><w:r><w:tab/></w:r><w:hyperlink r:id="rIdLink"><w:r><w:t>ссылка</w:t></w:r></w:hyperlink></w:p>\
        \(table)\
        <w:p><w:r>\(drawing)</w:r><w:r><w:t>Подпись к картинке.</w:t></w:r></w:p>\
        <w:p><w:r><w:t xml:space="preserve">Номер страницы: </w:t></w:r><w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve"> PAGE </w:instrText></w:r><w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>1</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p>\
        <w:p/>
        """
        let document = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><w:body>\(body)<w:sectPr/></w:body></w:document>
        """
        let rels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rIdImg" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/image1.png"/><Relationship Id="rIdLink" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://example.com" TargetMode="External"/></Relationships>
        """
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>
        """
        try ZipPackage.write([
            ZipItem(path: "[Content_Types].xml", data: Data(contentTypes.utf8), isDirectory: false),
            ZipItem(path: "_rels/.rels", data: Data(rootRels.utf8), isDirectory: false),
            ZipItem(path: "word/document.xml", data: Data(document.utf8), isDirectory: false),
            ZipItem(path: "word/_rels/document.xml.rels", data: Data(rels.utf8), isDirectory: false),
            ZipItem(path: "word/media/image1.png", data: pngBytes, isDirectory: false),
        ], to: url)
    }

    static func epub(at url: URL) throws {
        let chapter = """
        <?xml version="1.0" encoding="utf-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Глава</title></head>
        <body><h1>Глава первая</h1>
        <p class="first">Это <em>важный</em> текст с <a href="#n1">ссылкой</a> и картинкой <img src="img.png" alt="x"/> внутри.</p>
        <table><tr><td>Табличный текст</td></tr></table>
        <ul><li>Пункт списка&#160;один.</li></ul>
        <pre>код не трогать</pre>
        </body></html>
        """
        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Книга</dc:title><dc:identifier id="id">x</dc:identifier><dc:language>ru</dc:language></metadata><manifest><item id="c1" href="text/chapter%201.xhtml" media-type="application/xhtml+xml"/><item id="img" href="img.png" media-type="image/png"/></manifest><spine><itemref idref="c1"/></spine></package>
        """
        let container = """
        <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """
        try ZipPackage.write([
            ZipItem(path: "mimetype", data: Data("application/epub+zip".utf8), isDirectory: false, stored: true),
            ZipItem(path: "META-INF/container.xml", data: Data(container.utf8), isDirectory: false),
            ZipItem(path: "OEBPS/content.opf", data: Data(opf.utf8), isDirectory: false),
            ZipItem(path: "OEBPS/text/chapter 1.xhtml", data: Data(chapter.utf8), isDirectory: false),
            ZipItem(path: "OEBPS/img.png", data: pngBytes, isDirectory: false),
        ], to: url)
    }

    /// "Rewrites" every rewritable block by upper-casing letters, keeping structure tokens.
    private func fakeRewrite(_ document: inout TextDocument) {
        for index in document.blocks.indices where document.blocks[index].rewritable {
            document.blocks[index].rewritten = document.blocks[index].text.uppercased()
        }
    }

    // MARK: - Tokenizer

    func testTokenizerIsLossless() throws {
        let samples = [
            "<?xml version=\"1.0\"?><a x='1>2' y=\"q\"><!-- c --><b/>text &amp; more<![CDATA[<raw>]]></a>",
            "<!DOCTYPE html [<!ENTITY e \"x\">]><html><p>a<br/>b</p></html>",
        ]
        for sample in samples {
            let tokens = try XMLTokenizer.tokenize(sample)
            XCTAssertEqual(tokens.map(\.raw).joined(), sample)
        }
        XCTAssertEqual(XMLTokenizer.decodeEntities("a &amp; b &#1071; &#x44F; &nbsp;"), "a & b Я я \u{00A0}")
        XCTAssertNil(XMLTokenizer.decodeEntities("&unknown;"))
        XCTAssertThrowsError(try XMLTokenizer.tokenize("<a attr=\"unterminated>"))
    }

    // MARK: - DOCX

    func testDocxLoadKeepsStructureAndSkipsTables() throws {
        let url = dir.appendingPathComponent("rich.docx")
        try Self.richDocx(at: url)
        let document = try DocxText.load(url)
        let rewritable = document.blocks.filter(\.rewritable)
        XCTAssertEqual(rewritable.first?.role, .heading(1))
        let body = try XCTUnwrap(rewritable.first { $0.plainText.contains("жирное") })
        // Hyperlinks are kept whole (their text is part of the atom) but can be read.
        XCTAssertEqual(StructureToken.strip(body.text), "Обычный текст и жирное слово в абзаце & символ.")
        XCTAssertEqual(body.plainText, "Обычный текст и жирное слово в абзаце & символ.\tссылка")
        // Bold boundary + back to normal + tab + hyperlink = 4 structure tokens.
        XCTAssertEqual(StructureToken.sequence(body.text), [0, 1, 2, 3])
        let table = try XCTUnwrap(document.blocks.first { $0.role == .verbatim })
        XCTAssertFalse(table.rewritable)
        XCTAssertTrue(table.text.contains("Ячейка таблицы 1"))
        XCTAssertFalse(rewritable.contains { $0.plainText.contains("Ячейка") }, "table text must not be rewritten")
    }

    /// Link text, tabs and line breaks are kept as structure; plain formats must still contain them.
    func testPlainFormatsKeepLinkTextTabsAndLineBreaks() throws {
        let url = dir.appendingPathComponent("rich.docx")
        try Self.richDocx(at: url)
        var document = try DocxText.load(url)
        let expected = "Обычный текст и жирное слово в абзаце & символ.\tссылка"
        XCTAssertTrue(document.copyText(rewritten: false).contains(expected), document.copyText(rewritten: false))
        let index = try XCTUnwrap(document.blocks.firstIndex { $0.plainText == expected })
        document.blocks[index].rewritten = document.blocks[index].text.replacingOccurrences(of: "Обычный", with: "Простой")
        for format in [TextExportFormat.txt, .md] {
            let out = dir.appendingPathComponent("links.\(format.fileExtension)")
            try TextExporter.export(document, as: format, original: url, to: out)
            let text = try String(contentsOf: out, encoding: .utf8)
            XCTAssertTrue(text.contains("Простой текст и жирное слово в абзаце & символ.\tссылка"), text)
        }
        XCTAssertEqual(DocxText.shownText("<w:r><w:t>а</w:t><w:br/><w:t>б</w:t><w:br w:type=\"page\"/></w:r>"), "а\nб")
        XCTAssertEqual(DocxText.shownText("<w:del><w:r><w:delText>нет</w:delText></w:r></w:del>"), "")
        XCTAssertEqual(EpubText.shownText("<br/>"), "\n")
        XCTAssertEqual(EpubText.shownText("<em>"), "")
    }

    func testDocxExportWithoutChangesIsByteIdentical() throws {
        let url = dir.appendingPathComponent("rich.docx")
        try Self.richDocx(at: url)
        let document = try DocxText.load(url)
        let out = dir.appendingPathComponent("same.docx")
        try TextExporter.export(document, as: .docx, original: url, to: out)
        let before = try XCTUnwrap(ZipPackage.readEntry(url, path: "word/document.xml"))
        let after = try XCTUnwrap(ZipPackage.readEntry(out, path: "word/document.xml"))
        XCTAssertEqual(before, after)
    }

    func testDocxRewriteKeepsFormattingImagesTablesFields() throws {
        let url = dir.appendingPathComponent("rich.docx")
        try Self.richDocx(at: url)
        var document = try DocxText.load(url)
        fakeRewrite(&document)
        let out = dir.appendingPathComponent("rewritten.docx")
        try TextExporter.export(document, as: .docx, original: url, to: out)

        let xml = String(decoding: try XCTUnwrap(ZipPackage.readEntry(out, path: "word/document.xml")), as: UTF8.self)
        XCTAssertTrue(ContentVerifier.isWellFormedXML(Data(xml.utf8)))
        XCTAssertTrue(xml.contains(Self.table), "table changed")
        XCTAssertTrue(xml.contains("<w:rPr><w:b/></w:rPr><w:t xml:space=\"preserve\">ЖИРНОЕ СЛОВО</w:t>"), "bold run lost")
        XCTAssertTrue(xml.contains("r:embed=\"rIdImg\""), "image lost")
        XCTAssertTrue(xml.contains("<w:hyperlink r:id=\"rIdLink\"><w:r><w:t>ссылка</w:t></w:r></w:hyperlink>"), "link changed")
        XCTAssertTrue(xml.contains("<w:instrText xml:space=\"preserve\"> PAGE </w:instrText>"), "field lost")
        XCTAssertTrue(xml.contains("<w:tab/>"))
        XCTAssertTrue(xml.contains("ЗАГОЛОВОК ДОКУМЕНТА"))
        XCTAssertTrue(xml.contains("&amp; СИМВОЛ."))
        XCTAssertEqual(try ZipPackage.readEntry(out, path: "word/media/image1.png"), Self.pngBytes)

        let reloaded = try DocxText.load(out)
        XCTAssertEqual(reloaded.blocks.filter(\.rewritable).map(\.plainText),
                       document.blocks.filter(\.rewritable).map(\.plainFinal))
    }

    func testDocxRewriteWithBrokenTokensKeepsOriginalParagraph() throws {
        let url = dir.appendingPathComponent("rich.docx")
        try Self.richDocx(at: url)
        var document = try DocxText.load(url)
        let index = try XCTUnwrap(document.blocks.firstIndex { $0.plainText.contains("жирное") })
        document.blocks[index].rewritten = "Токены потеряны"
        let out = dir.appendingPathComponent("broken.docx")
        try TextExporter.export(document, as: .docx, original: url, to: out)
        let xml = String(decoding: try XCTUnwrap(ZipPackage.readEntry(out, path: "word/document.xml")), as: UTF8.self)
        XCTAssertTrue(xml.contains("жирное слово"), "original paragraph must stay")
        XCTAssertFalse(xml.contains("Токены потеряны"))
    }

    // MARK: - EPUB

    func testEpubRoundTrip() throws {
        let url = dir.appendingPathComponent("book.epub")
        try Self.epub(at: url)
        var document = try EpubText.load(url)
        let texts = document.blocks.map(\.plainText)
        XCTAssertTrue(texts.contains("Глава первая"))
        XCTAssertTrue(texts.contains { $0.hasPrefix("Это важный текст с ссылкой и картинкой") })
        XCTAssertFalse(texts.contains("Табличный текст"))
        XCTAssertFalse(texts.contains("код не трогать"))
        XCTAssertTrue(texts.contains("Пункт списка\u{00A0}один."))

        fakeRewrite(&document)
        let out = dir.appendingPathComponent("rewritten.epub")
        try TextExporter.export(document, as: .epub, original: url, to: out)
        let items = try ZipPackage.read(out)
        XCTAssertEqual(items.first?.path, "mimetype")
        XCTAssertEqual(items.first?.stored, true)
        let chapter = String(decoding: try XCTUnwrap(items.first { $0.path == "OEBPS/text/chapter 1.xhtml" }).data, as: UTF8.self)
        XCTAssertTrue(ContentVerifier.isWellFormedXML(Data(chapter.utf8)) || chapter.contains("<!DOCTYPE html>"))
        XCTAssertTrue(chapter.contains("<em>ВАЖНЫЙ</em>"))
        XCTAssertTrue(chapter.contains("<a href=\"#n1\">ССЫЛКОЙ</a>"))
        XCTAssertTrue(chapter.contains("<img src=\"img.png\" alt=\"x\"/>"))
        XCTAssertTrue(chapter.contains("<td>Табличный текст</td>"))
        XCTAssertTrue(chapter.contains("<pre>код не трогать</pre>"))
        XCTAssertTrue(chapter.contains("<p class=\"first\">"))
    }

    // MARK: - PDF / TXT / MD

    func testPDFImport() async throws {
        let url = dir.appendingPathComponent("doc.pdf")
        try await FixtureFactory.makePDF(at: url)
        let document = try PDFText.load(url)
        XCTAssertTrue(document.blocks.contains { $0.plainText.contains("Hello PDF world") })
        XCTAssertEqual(document.warnings.count, 1)
        XCTAssertEqual(TextExportFormat.defaultFor(document.source), .docx)
    }

    func testPDFParagraphGrouping() {
        func line(_ text: String, y: CGFloat, x: CGFloat = 72, width: CGFloat = 450, height: CGFloat = 12) -> PDFText.Line {
            PDFText.Line(text: text, bounds: CGRect(x: x, y: y, width: width, height: height))
        }
        let lines = [
            line("Первая строка абзаца, которая длин-", y: 700),
            line("ная и продолжается.", y: 686, width: 150),
            line("Второй абзац начинается здесь", y: 650),
            line("и заканчивается тут.", y: 636, width: 140),
            line("12", y: 40, width: 10),
        ]
        let paragraphs = PDFText.paragraphs(from: lines)
        XCTAssertEqual(paragraphs.map(\.text), ["Первая строка абзаца, которая длинная и продолжается.",
                                                "Второй абзац начинается здесь и заканчивается тут."])
    }

    func testMarkdownParsingAndExport() {
        let md = "# Заголовок\n\nПервый абзац\nпродолжение.\n\n- пункт один\n- пункт два\n\n```\nlet code = 1\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n> Цитата"
        let blocks = PlainTextFormat.parse(md, markdown: true)
        XCTAssertEqual(blocks.map(\.role), [.heading(1), .paragraph, .listItem, .listItem, .verbatim, .verbatim, .quote])
        XCTAssertEqual(blocks[1].text, "Первый абзац продолжение.")
        XCTAssertFalse(blocks[4].rewritable)
        XCTAssertFalse(blocks[5].rewritable)
        let document = TextDocument(source: .md, sourceName: "a.md", blocks: blocks)
        let out = PlainTextFormat.markdown(document)
        XCTAssertTrue(out.contains("# Заголовок"))
        XCTAssertTrue(out.contains("- пункт один"))
        XCTAssertTrue(out.contains("```\nlet code = 1\n```"))
        XCTAssertTrue(out.contains("| 1 | 2 |"))
    }

    func testTxtCyrillicEncodings() throws {
        let url = dir.appendingPathComponent("cp1251.txt")
        try XCTUnwrap("Привет, мир!\n\nВторой абзац.".data(using: .windowsCP1251)).write(to: url)
        let document = try PlainTextFormat.load(url, format: .txt)
        XCTAssertEqual(document.blocks.map(\.text), ["Привет, мир!", "Второй абзац."])
        let lines = "одна строка\nвторая строка"
        XCTAssertEqual(PlainTextFormat.parse(lines, markdown: false).count, 2, "no blank lines → one paragraph per line")
    }

    func testNewDocxAndPDFFromMarkdown() throws {
        var document = TextDocument(source: .md, sourceName: "a.md",
                                    blocks: PlainTextFormat.parse("# Тема\n\nТекст абзаца <с> & знаками.\n\n- пункт", markdown: true))
        document.blocks[1].rewritten = "Новый текст абзаца <с> & знаками."
        let docx = dir.appendingPathComponent("new.docx")
        try TextExporter.export(document, as: .docx, original: nil, to: docx)
        let reloaded = try DocxText.load(docx)
        XCTAssertEqual(reloaded.blocks.map(\.plainText), ["Тема", "Новый текст абзаца <с> & знаками.", "• пункт"])
        XCTAssertEqual(reloaded.blocks.first?.role, .heading(1))

        let pdf = dir.appendingPathComponent("new.pdf")
        try TextExporter.export(document, as: .pdf, original: nil, to: pdf)
        let pdfDocument = try XCTUnwrap(PDFDocument(url: pdf))
        XCTAssertTrue(pdfDocument.string?.contains("Новый текст абзаца") ?? false)
        let attributes = pdfDocument.documentAttributes ?? [:]
        XCTAssertNil(attributes[PDFDocumentAttribute.authorAttribute])
        XCTAssertNil(try Data(contentsOf: pdf).range(of: Data("Quartz".utf8)), "producer left in the exported PDF")
    }
}
