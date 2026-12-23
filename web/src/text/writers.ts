import { encodeText } from '../engine/bytes'
import { emptyApp, emptyCore } from '../engine/office'
import { escapeText } from '../engine/xml'
import type { Part } from '../engine/zip'
import { finalText, type TextDocument } from './document'

/** Port of DocxWriter: a new DOCX from blocks. Headings use Word's built-in styles; no author or dates are written. */
const head = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
const office = 'http://schemas.openxmlformats.org/officeDocument/2006'
const packageNames = 'http://schemas.openxmlformats.org/package/2006'

export interface Picture { data: Uint8Array; width: number; height: number }

export function newDocx(document: TextDocument, pictures: (Picture | null)[]): Part[] {
  let body = ''
  let relationships = ''
  const media: Part[] = []
  const paragraph = (text: string, style = '') =>
    `<w:p>${style ? `<w:pPr><w:pStyle w:val="${style}"/></w:pPr>` : ''}<w:r>${text.split('\n').map((line) => `<w:t xml:space="preserve">${escapeText(line)}</w:t>`).join('<w:br/>')}</w:r></w:p>`
  for (const block of document.blocks) {
    const text = finalText(block)
    const picture = block.picture === undefined ? null : pictures[block.picture]
    if (picture) {
      const id = media.length + 1
      media.push({ path: `word/media/image${id}.jpg`, data: picture.data })
      relationships += `<Relationship Id="rIdImg${id}" Type="${office}/relationships/image" Target="media/image${id}.jpg"/>`
      body += imageParagraph(id, picture)
    } else if (block.role === 'heading') body += paragraph(text, `Heading${Math.min(Math.max(block.level ?? 2, 1), 3)}`)
    else if (block.role === 'listItem') body += paragraph(`• ${text}`)
    else if (block.role === 'quote') body += paragraph(text, 'Quote')
    else if (block.role === 'verbatim') body += text.split('\n').map((line) => paragraph(line)).join('')
    else if (block.picture === undefined && text) body += paragraph(text)
  }
  const xml = `${head}<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="${office}/relationships" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><w:body>${body}<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1134" w:right="1134" w:bottom="1134" w:left="1134" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr></w:body></w:document>`
  const part = (path: string, text: string): Part => ({ path, data: encodeText(text) })
  return [
    part('[Content_Types].xml', `${head}<Types xmlns="${packageNames}/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="jpg" ContentType="image/jpeg"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/><Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/><Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/></Types>`),
    part('_rels/.rels', `${head}<Relationships xmlns="${packageNames}/relationships"><Relationship Id="rId1" Type="${office}/relationships/officeDocument" Target="word/document.xml"/><Relationship Id="rId2" Type="${packageNames}/relationships/metadata/core-properties" Target="docProps/core.xml"/><Relationship Id="rId3" Type="${office}/relationships/extended-properties" Target="docProps/app.xml"/></Relationships>`),
    part('word/document.xml', xml),
    part('word/styles.xml', styles),
    part('word/_rels/document.xml.rels', `${head}<Relationships xmlns="${packageNames}/relationships"><Relationship Id="rIdStyles" Type="${office}/relationships/styles" Target="styles.xml"/>${relationships}</Relationships>`),
    part('docProps/core.xml', emptyCore), part('docProps/app.xml', emptyApp), ...media,
  ]
}

function imageParagraph(id: number, { width, height }: Picture): string {
  // Fits into 16 cm; 9525 units per pixel.
  const scale = Math.min(1, 5_760_000 / (width * 9525))
  const [cx, cy] = [Math.round(width * 9525 * scale), Math.round(height * 9525 * scale)]
  return `<w:p><w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="${cx}" cy="${cy}"/><wp:docPr id="${id}" name="Image ${id}"/><a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr><pic:cNvPr id="${id}" name="image${id}.jpg"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="rIdImg${id}"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="${cx}" cy="${cy}"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>`
}

const style = (id: string, title: string, paragraph: string, run: string) =>
  `<w:style w:type="paragraph" w:styleId="${id}"><w:name w:val="${title}"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:pPr>${paragraph}</w:pPr><w:rPr>${run}</w:rPr></w:style>`
const styles = `${head}<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:cs="Calibri" w:eastAsia="Calibri"/><w:sz w:val="22"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>${
  style('Heading1', 'heading 1', '<w:keepNext/><w:spacing w:before="240" w:after="120"/><w:outlineLvl w:val="0"/>', '<w:b/><w:sz w:val="32"/>')}${
  style('Heading2', 'heading 2', '<w:keepNext/><w:spacing w:before="200" w:after="100"/><w:outlineLvl w:val="1"/>', '<w:b/><w:sz w:val="28"/>')}${
  style('Heading3', 'heading 3', '<w:keepNext/><w:outlineLvl w:val="2"/>', '<w:b/><w:sz w:val="24"/>')}${
  style('Quote', 'Quote', '<w:ind w:left="567"/>', '<w:i/>')}</w:styles>`
