import fontkit from '@pdf-lib/fontkit'
import { PDFDocument, rgb, type PDFFont, type PDFPage } from '@cantoo/pdf-lib'
import regularURL from '@expo-google-fonts/pt-sans/400Regular/PTSans_400Regular.ttf?url'
import italicURL from '@expo-google-fonts/pt-sans/400Regular_Italic/PTSans_400Regular_Italic.ttf?url'
import boldURL from '@expo-google-fonts/pt-sans/700Bold/PTSans_700Bold.ttf?url'
import { finalText, type TextDocument } from './document'

/** PDF from blocks: A4, PT Sans (Latin and Cyrillic), headings bold. No author, program or dates are written. */
const [WIDTH, HEIGHT, MARGIN] = [595, 842, 56]

interface Subset { cff?: unknown; includeGlyph(glyph: unknown): number; encodeStream(): unknown }
/** pdf-lib takes `encode` of this fontkit for another method with the same name: only what it may use is shown to it. */
const adapter = {
  create(data: Uint8Array, name?: string) {
    const font = fontkit.create(data, name) as unknown as { createSubset(): Subset }
    const createSubset = font.createSubset.bind(font)
    font.createSubset = () => {
      const subset = createSubset()
      return { cff: subset.cff, includeGlyph: (glyph) => subset.includeGlyph(glyph), encodeStream: () => subset.encodeStream() }
    }
    return font
  },
} as unknown as typeof fontkit

const load = async (url: string) => new Uint8Array(await (await fetch(url)).arrayBuffer())

/** `missing` = characters that the font does not have (emoji, hieroglyphs): a question mark is printed instead. */
export async function writePDF(document: TextDocument): Promise<{ data: Uint8Array; missing: number }> {
  const pdf = await PDFDocument.create({ updateMetadata: false })
  pdf.registerFontkit(adapter)
  const embed = async (url: string) => {
    const bytes = await load(url)
    const known = fontkit.create(bytes) as unknown as { hasGlyphForCodePoint(code: number): boolean }
    return { font: await pdf.embedFont(bytes, { subset: true }), known }
  }
  const [regular, bold, italic] = [await embed(regularURL), await embed(boldURL), await embed(italicURL)]
  let missing = 0
  const printable = (text: string, face: typeof regular) => Array.from(text.normalize('NFC').replace(/[\t\u00a0\u2000-\u200a\u202f]/g, ' ').replace(/[\u00ad\u200b-\u200f\ufeff]/g, ''), (character) => {
    if (face.known.hasGlyphForCodePoint(character.codePointAt(0)!)) return character
    missing++
    return '?'
  }).join('')

  let page: PDFPage | null = null
  let y = 0
  const draw = (line: string, font: PDFFont, size: number, leading: number, x: number) => {
    if (!page || y - leading < MARGIN) { page = pdf.addPage([WIDTH, HEIGHT]); y = HEIGHT - MARGIN }
    y -= leading
    if (line) page.drawText(line, { x, y: y + leading * 0.25, size, font, color: rgb(0, 0, 0) })
  }
  for (const block of document.blocks) {
    if (block.role === 'image' || block.picture !== undefined) continue
    const isHeading = block.role === 'heading'
    const face = isHeading ? bold : block.role === 'quote' ? italic : regular
    const size = isHeading ? ((block.level ?? 2) <= 1 ? 18 : block.level === 2 ? 15 : 13) : block.role === 'verbatim' ? 10 : 11.5
    const leading = size * 1.42
    const x = MARGIN + (block.role === 'quote' ? 18 : 0)
    if (isHeading && page) y -= size * 0.5
    // A heading does not stay alone at the bottom of a page.
    if (isHeading && y - leading * 3 < MARGIN) page = null
    const text = (block.role === 'listItem' ? '• ' : '') + finalText(block)
    for (const line of text.split('\n').flatMap((raw) => wrap(printable(raw, face), face.font, size, WIDTH - MARGIN - x))) draw(line, face.font, size, leading, x)
    y -= 7
  }
  if (!page) pdf.addPage([WIDTH, HEIGHT])
  pdf.context.trailerInfo.Info = undefined
  return { data: await pdf.save({ updateFieldAppearances: false }), missing }
}

export function wrap(text: string, font: Pick<PDFFont, 'widthOfTextAtSize'>, size: number, width: number): string[] {
  const widths = new Map<string, number>()
  const measure = (piece: string) => { let w = widths.get(piece); if (w === undefined) { w = font.widthOfTextAtSize(piece, size); widths.set(piece, w) } return w }
  const space = measure(' ')
  const lines: string[] = []
  let line = ''
  let used = 0
  for (let word of text.split(' ')) {
    let wide = measure(word)
    if (line && used + space + wide > width) { lines.push(line); line = ''; used = 0 }
    // A word longer than the line (a link) is cut by characters.
    while (wide > width && word.length > 1) {
      let cut = Math.max(1, Math.floor((word.length * width) / wide))
      while (cut > 1 && font.widthOfTextAtSize(word.slice(0, cut), size) > width) cut--
      lines.push(word.slice(0, cut))
      word = word.slice(cut)
      wide = measure(word)
    }
    used = line ? used + space + wide : wide
    line = line ? `${line} ${word}` : word
  }
  return [...lines, line]
}
