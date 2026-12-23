import { isToken, token, tokenSequence, type Role } from './document'
import type { Token } from '../engine/xml'

/** Port of StructuredParagraph.swift: a paragraph of a DOCX or EPUB part, split into text spans and structure atoms. */
export type Atom =
  /** Formatting changes here; nothing is written. */
  | { kind: 'boundary' }
  /** Raw XML written back as is (image, link, tab, footnote…), wrapped in a run when `wrap` is not null. */
  | { kind: 'raw'; xml: string; wrap: string | null }

export interface Structured {
  /** Token range of the whole paragraph element. */
  start: number
  end: number
  prefix: string
  suffix: string
  atoms: Atom[]
  /** Formatting of each span; one more than atoms. */
  formats: string[]
  text: string
  rewritable: boolean
  role: Role
  level?: number
}

/** Paragraph XML from new text; null when the structure tokens are not all there exactly once in the same order. */
export function rebuild(paragraph: Structured, text: string, span: (text: string, format: string) => string): string | null {
  const sequence = tokenSequence(text)
  if (sequence.length !== paragraph.atoms.length || sequence.some((value, i) => value !== i)) return null
  const spans: string[] = ['']
  for (const character of text) {
    if (isToken(character)) spans.push('')
    else spans[spans.length - 1] += character
  }
  let out = paragraph.prefix
  spans.forEach((piece, i) => {
    const clean = piece.replaceAll('\n', ' ')
    if (clean) out += span(clean, paragraph.formats[i] ?? '')
    const atom = paragraph.atoms[i]
    if (atom?.kind === 'raw') out += atom.wrap === null ? atom.xml : `<w:r>${atom.wrap}${atom.xml}</w:r>`
  })
  return out + paragraph.suffix
}

/** Plain text of the atoms that have one, for the screen and for formats without this structure. */
export function shownAtoms(paragraph: Structured, textOf: (xml: string) => string): { shown?: Record<number, string> } {
  const entries = paragraph.atoms.flatMap((atom, i) => { const text = atom.kind === 'raw' ? textOf(atom.xml) : ''; return text ? [[i, text] as const] : [] })
  return entries.length ? { shown: Object.fromEntries(entries) } : {}
}

/** Small differences of formatting (session IDs, spaces) do not split spans. */
const canonical = (format: string) => format.replace(/\s+w:rsid[A-Za-z]*="[^"]*"/g, '').replace(/\s+/g, ' ')

export class ParagraphBuilder {
  text = ''
  readonly atoms: Atom[] = []
  readonly formats: string[] = ['']
  private current: string | null = null
  private hasText = false

  addText(text: string, format: string) {
    if (!text) return
    if (this.hasText && this.current !== null && canonical(this.current) !== canonical(format)) {
      this.push({ kind: 'boundary' }, format)
    } else if (!this.hasText) this.formats[this.formats.length - 1] = format
    this.text += text
    this.hasText = true
    this.current = format
  }

  addAtom(xml: string, wrap: string | null) {
    this.push({ kind: 'raw', xml, wrap }, this.current ?? '')
    this.hasText = false
  }

  private push(atom: Atom, format: string) {
    this.atoms.push(atom)
    this.text += token(this.atoms.length - 1)
    this.formats.push(format)
  }
}

/** Joins the tokens, putting new XML in place of the replaced ranges. */
export function applyReplacements(tokens: Token[], replacements: { start: number; end: number; xml: string }[]): string {
  const sorted = [...replacements].sort((a, b) => a.start - b.start)
  let out = ''
  let next = 0
  for (let i = 0; i < tokens.length; i++) {
    const replacement = sorted[next]
    if (replacement?.start === i) { out += replacement.xml; i = replacement.end; next++ } else out += tokens[i]!.raw
  }
  return out
}
