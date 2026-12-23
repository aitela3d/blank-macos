import { openPDF, type PDFTextItem } from '../engine/pdfjs'
import { msg } from '../engine/types'
import { countWords, ImportError, type Block, type Imported } from './document'

/** Port of PDFText.swift: paragraphs are rebuilt from the geometry of the lines; the layout is not kept. */
export interface Line { text: string; left: number; right: number; bottom: number; top: number }

/** Joins the pieces of text that stand on one line. */
export function linesOf(items: PDFTextItem[]): Line[] {
  const lines: Line[] = []
  let current: (Line & { baseline: number }) | null = null
  for (const item of items) {
    if (!item.str) continue
    const [, , c = 0, d = 0, left = 0, baseline = 0] = item.transform
    const size = Math.hypot(c, d) || item.height || 1
    const right = left + item.width
    const previous: (Line & { baseline: number }) | null = current
    if (previous && Math.abs(previous.baseline - baseline) < size * 0.4 && left >= previous.left - size) {
      const gap = left - previous.right
      previous.text += (gap > size * 0.18 && !/\s$/.test(previous.text) && !/^\s/.test(item.str) ? ' ' : '') + item.str
      previous.right = Math.max(previous.right, right)
      previous.top = Math.max(previous.top, baseline + size * 0.95)
    } else {
      if (!item.str.trim()) continue
      current = { text: item.str, left, right, baseline, bottom: baseline - size * 0.25, top: baseline + size * 0.95 }
      lines.push(current)
    }
  }
  return lines.map(({ text, left, right, bottom, top }) => ({ text: text.replace(/\s+/g, ' ').trim(), left, right, bottom, top })).filter((line) => line.text)
}

/**
 * A larger gap, an indent or a short line that ends a sentence starts a new paragraph; words split at the end of a
 * line are joined.
 */
export function paragraphsOf(lines: Line[]): { text: string; heading: boolean }[] {
  if (lines.length === 0) return []
  const sorted = (values: number[]) => values.sort((a, b) => a - b)
  const lineHeight = Math.max(sorted(lines.map((line) => line.top - line.bottom))[Math.floor(lines.length / 2)]!, 1)
  const margin = sorted(lines.map((line) => line.left))[Math.floor(lines.length / 4)]!
  const widest = Math.max(...lines.map((line) => line.right - line.left))
  const out: { text: string; heading: boolean }[] = []
  let previous: Line | null = null
  for (const line of lines) {
    if (/^\d{1,4}$/.test(line.text)) continue // page numbers
    const heading = line.top - line.bottom > lineHeight * 1.35 && line.text.length < 120
    const current = out.at(-1)
    let starts = !current || !previous || heading || current.heading
    if (previous && !starts) {
      const gap = previous.bottom - line.top
      const isIndented = line.left > margin + lineHeight * 0.9 && previous.left <= margin + lineHeight * 0.9
      const isShort = previous.right - previous.left < widest * 0.82
      // A jump up or far down is a new column or block.
      starts = gap > lineHeight * 0.75 || gap < -lineHeight * 2 || isIndented || (isShort && /[.!?:…»"”]$/.test(previous.text))
    }
    if (starts || !current) out.push({ text: line.text, heading })
    else if (/\p{L}-$/u.test(current.text) && /^\p{Ll}/u.test(line.text)) current.text = current.text.slice(0, -1) + line.text
    else current.text += ` ${line.text}`
    previous = line
  }
  return out
}

export async function loadPDF(data: Uint8Array, sourceName: string): Promise<Imported> {
  let pdf: Awaited<ReturnType<typeof openPDF>>
  try { pdf = await openPDF(data) } catch (error) {
    throw new ImportError(msg(error instanceof Error && error.name === 'PasswordException' ? 'text.error.pdf.locked' : 'text.error.import'), String(error))
  }
  const blocks: Block[] = []
  const pictures: Blob[] = []
  try {
    const { pagePhotos } = await import('../engine/pdf')
    const photos = await pagePhotos(data).catch(() => [])
    for (let i = 1; i <= pdf.document.numPages; i++) {
      const page = await pdf.document.getPage(i)
      const content = await page.getTextContent()
      for (const { text, heading } of paragraphsOf(linesOf(content.items.filter((item): item is typeof item & PDFTextItem => 'str' in item)))) {
        blocks.push({ id: blocks.length, role: heading ? 'heading' : 'paragraph', ...(heading ? { level: 2 } : {}), text, rewritable: countWords(text) > 0, prefix: '' })
      }
      for (const photo of photos[i - 1] ?? []) {
        blocks.push({ id: blocks.length, role: 'image', text: '', rewritable: false, prefix: '', picture: pictures.length })
        pictures.push(new Blob([photo as BlobPart], { type: 'image/jpeg' }))
      }
      page.cleanup()
    }
  } finally { await pdf.close() }
  return { document: { source: 'pdf', sourceName, blocks, warnings: [msg('text.warning.pdf.layout')] }, original: null, pictures }
}
