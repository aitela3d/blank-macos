import { zipSync, strToU8 } from 'fflate'

const word = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"'
const xml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
const pack = (files: Record<string, string>) => Buffer.from(zipSync(Object.fromEntries(Object.entries(files).map(([path, text]) => [path, strToU8(text)]))))

/** Heading, bold part in the middle of a sentence, a link, a tab, a table, a footnote mark, tracked changes and metadata. */
export const docx = () => pack({
  '[Content_Types].xml': `${xml}<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>`,
  '_rels/.rels': `${xml}<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>`,
  'word/document.xml': `${xml}<w:document ${word}><w:body><w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Отчёт о поездке</w:t></w:r></w:p>`
    + '<w:p w:rsidR="00A1"><w:r><w:t xml:space="preserve">Мы приехали в город </w:t></w:r><w:r><w:rPr><w:b/></w:rPr><w:t>рано утром</w:t></w:r><w:r><w:t xml:space="preserve"> и сразу пошли в музей &amp; кафе за 1 250 ₽.</w:t></w:r></w:p>'
    + '<w:p><w:r><w:t xml:space="preserve">Сайт музея </w:t></w:r><w:hyperlink r:id="rId9"><w:r><w:t>открыт здесь</w:t></w:r></w:hyperlink><w:r><w:tab/><w:t>каждый день.</w:t></w:r></w:p>'
    + '<w:tbl><w:tr><w:tc><w:p><w:r><w:t>Билет</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>300</w:t></w:r></w:p></w:tc></w:tr></w:tbl>'
    + '<w:p><w:ins w:id="1" w:author="Анна"><w:r><w:t>Вставленная фраза с автором.</w:t></w:r></w:ins></w:p><w:sectPr/></w:body></w:document>',
  'docProps/core.xml': `${xml}<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:creator>Анна Автор</dc:creator></cp:coreProperties>`,
})

export const epub = () => pack({
  mimetype: 'application/epub+zip',
  'META-INF/container.xml': `${xml}<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>`,
  'OEBPS/content.opf': `${xml}<package xmlns="http://www.idpf.org/2007/opf" version="3.0"><manifest><item id="two" href="text/second%20part.xhtml" media-type="application/xhtml+xml"/><item id="one" href="text/first.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="one"/><itemref idref="two"/></spine></package>`,
  'OEBPS/text/first.xhtml': '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Не трогать</title></head><body><h1>Глава первая</h1><p>Дом стоял <em>у самой реки</em> и молчал.</p><pre>код остаётся</pre></body></html>',
  'OEBPS/text/second part.xhtml': '<html xmlns="http://www.w3.org/1999/xhtml"><body><p>Утром пришёл почтальон.<br/>Он принёс письмо.</p></body></html>',
})

export const essay = `Важно отметить, что город просыпается рано — ещё до рассвета. Улицы наполняются людьми, и каждый спешит по своим делам. Магазины открываются один за другим, и продавцы приветствуют гостей.

В 2024 году здесь построили мост за 12,5 млн рублей. Архитектор сказал: «Это лучший мой проект». Жители согласились с ним почти сразу.

Вечером город затихает. Окна гаснут одно за другим, и на улицах становится пусто и спокойно.`
