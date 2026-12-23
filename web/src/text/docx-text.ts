import { decodeText, encodeText } from '../engine/bytes'
import { attribute, decodeEntities, escapeText, isWellFormed, matchingEnd, tokenize, type Token } from '../engine/xml'
import { emptyApp, emptyCore } from '../engine/office'
import { msg } from '../engine/types'
import type { Part } from '../engine/zip'
import { countWords, ImportError, plainText, stripTokens, TOKEN_LIMIT, type Block, type Role, type TextDocument } from './document'
import { applyReplacements, ParagraphBuilder, rebuild, shownAtoms, type Structured } from './structured'

/**
 * Port of DocxText.swift. Only paragraph text is rewritten in place; tables, styles, pictures, headers and everything
 * else are copied byte for byte.
 */
const parents = new Set(['w:tbl', 'w:txbxContent', 'w:p', 'mc:Fallback'])
const tracked = new Set(['w:ins', 'w:del', 'w:moveFrom', 'w:moveTo'])
const dropped = new Set(['w:proofErr', 'w:lastRenderedPageBreak'])

export function mainPart(parts: Part[]): string {
  const rels = parts.find((part) => part.path === '_rels/.rels')
  const xml = rels ? decodeText(rels.data) : ''
  const tag = [...xml.matchAll(/<Relationship\b[^>]*>/g)].map((m) => m[0]).find((raw) => attribute('Type', raw)?.endsWith('/officeDocument'))
  return (tag && attribute('Target', tag)?.replace(/^\//, '')) || 'word/document.xml'
}

type Element = { kind: 'paragraph'; paragraph: Structured } | { kind: 'table'; text: string }

/** Paragraphs outside tables and top-level tables, in document order. */
export function elements(tokens: Token[]): Element[] {
  const out: Element[] = []
  const stack: string[] = []
  for (let i = 0; i < tokens.length; i++) {
    const { kind, name = '' } = tokens[i]!
    const closed = () => { const end = matchingEnd(tokens, i); return end < 0 ? i : end }
    if (kind === 'start') {
      if (name === 'w:tbl' && !stack.includes('w:tbl')) { const end = closed(); out.push({ kind: 'table', text: tableText(tokens.slice(i, end + 1)) }); i = end; continue }
      if (name === 'w:p' && !stack.some((parent) => parents.has(parent))) { const end = closed(); out.push({ kind: 'paragraph', paragraph: parseParagraph(tokens, i, end) }); i = end; continue }
      stack.push(name)
    } else if (kind === 'end') {
      const last = stack.lastIndexOf(name)
      if (last >= 0) stack.length = last
    }
  }
  return out
}

function tableText(tokens: Token[]): string {
  const rows: string[][] = [[]]
  let cell = ''
  let inText = false
  for (const { kind, name, raw } of tokens) {
    if (name === 'w:t') inText = kind === 'start'
    else if (kind === 'end' && name === 'w:tc') { rows.at(-1)!.push(cell.trim()); cell = '' }
    else if (kind === 'end' && name === 'w:tr') rows.push([])
    else if (kind === 'text' && inText) cell += decodeEntities(raw) ?? raw
  }
  return rows.filter((row) => row.length).map((row) => row.join(' | ')).join('\n').trim()
}

const rawOf = (tokens: Token[], from: number, to: number) => { let out = ''; for (let i = from; i <= to; i++) out += tokens[i]!.raw; return out }

function parseParagraph(tokens: Token[], start: number, end: number): Structured {
  let prefix = tokens[start]!.raw
  let properties = ''
  let j = start + 1
  while (j < end && tokens[j]!.kind === 'text' && tokens[j]!.raw.trim() === '') j++
  if (j < end && tokens[j]!.kind === 'start' && tokens[j]!.name === 'w:pPr') {
    const last = matchingEnd(tokens, j)
    if (last > 0) { properties = rawOf(tokens, j, last); prefix += properties; j = last + 1 }
  }
  const builder = new ParagraphBuilder()
  let rewritable = true
  let field: string | null = null
  let depth = 0
  while (j < end) {
    const { kind, name = '' } = tokens[j]!
    const found = matchingEnd(tokens, j)
    const last = found < 0 ? j : found
    if (kind === 'text' || (kind === 'empty' && dropped.has(name))) { j++; continue }
    if (kind === 'start' && name === 'w:r') {
      const run = rawOf(tokens, j, last)
      // Complex fields (begin … end) span several runs: one atom.
      const begins = run.includes('w:fldCharType="begin"')
      const ends = run.includes('w:fldCharType="end"')
      if (field !== null || begins) {
        field = (field ?? '') + run
        depth += (begins ? 1 : 0) - (ends ? 1 : 0)
        if (depth <= 0) { builder.addAtom(field, null); field = null; depth = 0 }
      } else if (!parseRun(tokens, j, last, builder)) builder.addAtom(run, null)
    } else if (kind === 'start' || kind === 'empty') {
      if (tracked.has(name)) rewritable = false
      const raw = rawOf(tokens, j, last)
      if (field !== null) field += raw
      else builder.addAtom(raw, null)
    }
    j = last + 1
  }
  if (field !== null) builder.addAtom(field, null)
  if (builder.atoms.length > TOKEN_LIMIT || countWords(stripTokens(builder.text)) === 0) rewritable = false
  return { start, end, prefix, suffix: tokens[end]!.raw, atoms: builder.atoms, formats: builder.formats, text: builder.text, rewritable, ...roleOf(properties) }
}

/** Adds the text and inline atoms of a run; false when the run must be kept whole. */
function parseRun(tokens: Token[], start: number, end: number, builder: ParagraphBuilder): boolean {
  let k = start + 1
  let format = ''
  while (k < end && tokens[k]!.kind === 'text') k++
  if (k < end && tokens[k]!.name === 'w:rPr' && tokens[k]!.kind !== 'end') {
    const last = matchingEnd(tokens, k)
    if (last < 0) return false
    format = rawOf(tokens, k, last)
    k = last + 1
  }
  const pieces: { text?: string; atom?: string }[] = []
  while (k < end) {
    const { kind, name = '' } = tokens[k]!
    const found = matchingEnd(tokens, k)
    const last = found < 0 ? k : found
    if (kind === 'start' && name === 'w:t') {
      let content = ''
      for (let i = k + 1; i < last; i++) {
        const decoded = tokens[i]!.kind === 'text' ? decodeEntities(tokens[i]!.raw) : null
        if (decoded === null) return false
        content += decoded
      }
      pieces.push({ text: content })
    } else if (kind === 'start' || kind === 'empty') {
      if (!(kind === 'empty' && (name === 'w:t' || dropped.has(name)))) pieces.push({ atom: rawOf(tokens, k, last) })
    } else if (kind !== 'text') return false
    k = last + 1
  }
  for (const { text, atom } of pieces) {
    if (text !== undefined) builder.addText(text, format)
    else if (atom !== undefined) builder.addAtom(atom, format)
  }
  return true
}

function roleOf(properties: string): { role: Role; level?: number } {
  const tag = /<w:pStyle\b[^>]*>/.exec(properties)?.[0]
  const style = (tag && attribute('w:val', tag)?.toLowerCase()) ?? ''
  if (style === 'title') return { role: 'heading', level: 1 }
  const heading = /^heading(\d+)$/.exec(style)
  if (heading) return { role: 'heading', level: Number(heading[1]) }
  if (style.includes('quote')) return { role: 'quote' }
  return { role: properties.includes('<w:numPr') ? 'listItem' : 'paragraph' }
}

/** Text of a link, a field, a tab…; pictures, text boxes, deleted text and field codes give nothing. */
const silent = new Set(['w:drawing', 'w:pict', 'w:object', 'mc:AlternateContent', 'w:del', 'w:moveFrom', 'w:instrText', 'w:delText', 'w:rPr', 'w:pPr'])
function atomText(xml: string): string {
  let out = ''
  let skipped = 0
  let isText = false
  for (const { kind, name = '', raw } of tokenize(xml)) {
    if (silent.has(name)) { if (kind === 'start') skipped++; else if (kind === 'end') skipped--; continue }
    if (skipped > 0) continue
    if (name === 'w:t' || name === 'm:t') isText = kind === 'start'
    else if (kind === 'text') { if (isText) out += decodeEntities(raw) ?? '' } else if (kind === 'end') continue
    else if (name === 'w:tab' || name === 'w:ptab') out += '\t'
    // Page and column breaks are layout, not text.
    else if (name === 'w:br' || name === 'w:cr') out += /w:type="(?:page|column)"/.test(raw) ? '' : '\n'
    else if (name === 'w:noBreakHyphen') out += '-'
  }
  return out
}
const isTracked = (paragraph: Structured) => paragraph.atoms.some((atom) => atom.kind === 'raw' && tracked.has(/^<([\w:]+)/.exec(atom.xml)?.[1] ?? ''))

export function loadDocx(parts: Part[], name: string): TextDocument {
  const path = mainPart(parts)
  const main = parts.find((part) => part.path === path)
  if (!main) throw new ImportError(msg('text.error.import'), `no ${path}`)
  const blocks: Block[] = []
  let ordinal = 0
  let hasTracked = false
  for (const element of elements(tokenize(decodeText(main.data)))) {
    if (element.kind === 'table') {
      if (element.text) blocks.push({ id: blocks.length, role: 'verbatim', text: element.text, rewritable: false, prefix: '' })
      continue
    }
    const { text, role, level, rewritable } = element.paragraph
    const block: Block = { id: blocks.length, role, ...(level ? { level } : {}), text, rewritable, prefix: '', part: path, ordinal, ...shownAtoms(element.paragraph, atomText) }
    if (plainText(block).trim()) { blocks.push(block); hasTracked ||= isTracked(element.paragraph) }
    ordinal++
  }
  return { source: 'docx', sourceName: name, blocks, warnings: hasTracked ? [msg('text.warning.docx.tracked')] : [] }
}

/** New text of the rewritten paragraphs of one part, by paragraph number. */
export const rewrittenOf = (document: TextDocument, part: string) =>
  new Map(document.blocks.flatMap((block) => (block.part === part && block.ordinal !== undefined && block.rewritten !== undefined ? [[block.ordinal, block.rewritten] as const] : [])))

export function exportDocx(parts: Part[], document: TextDocument): Part[] {
  const path = mainPart(parts)
  const main = parts.find((part) => part.path === path)
  if (!main) throw new ImportError(msg('text.error.export'), `no ${path}`)
  const tokens = tokenize(decodeText(main.data))
  const texts = rewrittenOf(document, path)
  const replacements: { start: number; end: number; xml: string }[] = []
  let ordinal = 0
  for (const element of elements(tokens)) {
    if (element.kind !== 'paragraph') continue
    const text = texts.get(ordinal++)
    const xml = text === undefined ? null : rebuild(element.paragraph, text, (piece, format) => `<w:r>${format}<w:t xml:space="preserve">${escapeText(piece)}</w:t></w:r>`)
    if (xml !== null) replacements.push({ start: element.paragraph.start, end: element.paragraph.end, xml })
  }
  const xml = applyReplacements(tokens, replacements)
  if (!isWellFormed(xml)) throw new ImportError(msg('text.error.export'), 'rebuilt document.xml is not well-formed')
  return parts.map((part) => part.path === path ? { path, data: encodeText(xml) }
    : part.path === 'docProps/core.xml' ? { path: part.path, data: encodeText(emptyCore) }
      : part.path === 'docProps/app.xml' ? { path: part.path, data: encodeText(emptyApp) } : part)
}
