import { countWords, plainText, tokenSequence, type TextDocument } from './document'

/**
 * Port of Placeholders.swift. Before sending, each paragraph gets an anchor ⟦Pn⟧, and inline structure, numbers and
 * quotations are replaced by ⟦Pn⟧. After the answer all of them must be there exactly once, anchors and structure in
 * the original order; then the originals are put back.
 */
export interface Protected {
  text: string
  /** Placeholder → what it stands for; anchors have no value. */
  literals: Map<number, string>
  /** Placeholder → block it belongs to (anchors included). */
  owner: Map<number, number>
  anchors: number[]
  originals: Map<number, string>
}

export const placeholder = (n: number) => `⟦P${n}⟧`
const pattern = /⟦\s*P\s*(\d+)\s*⟧/g

/** What must stay word for word: quotes, Markdown images, links and code, brackets, numbers with units. */
const protectedPattern = new RegExp([
  '«[^«»\\n]{1,600}»', '„[^“”„\\n]{1,600}[“”]', '“[^“”\\n]{1,600}”', '"[^"\\n]{1,600}"',
  '!\\[[^\\]\\n]*\\]\\([^)\\n]*\\)', '\\[[^\\]\\n]*\\]\\([^)\\n]*\\)', '`[^`\\n]+`', '⟦[^⟧\\n]*⟧',
  '(?:[$€₽£¥]\\s?)?\\d+(?:[\\u00a0\\u202f ]\\d{3})*(?:[.,:/]\\d+)*(?:\\s?[-–—]\\s?\\d+(?:[.,:/]\\d+)*)?(?:\\s?(?:%|‰|₽|\\$|€|£|руб\\.?|коп\\.?|тыс\\.?|млн|млрд|USD|EUR|RUB))?',
].join('|'), 'g')

export function protect(blocks: { id: number; text: string }[]): Protected {
  const result: Protected = { text: '', literals: new Map(), owner: new Map(), anchors: [], originals: new Map() }
  let counter = 0
  const paragraphs = blocks.map(({ id, text }) => {
    result.originals.set(id, text)
    const next = (literal?: string) => {
      counter++
      result.owner.set(counter, id)
      if (literal === undefined) result.anchors.push(counter)
      else result.literals.set(counter, literal)
      return placeholder(counter)
    }
    const plain = (piece: string) => piece.replace(/[\uE000-\uF8FF]/g, (character) => next(character))
    let out = `${next()} `
    let position = 0
    for (const match of text.matchAll(protectedPattern)) {
      out += plain(text.slice(position, match.index)) + next(match[0])
      position = match.index + match[0].length
    }
    return out + plain(text.slice(position))
  })
  result.text = paragraphs.join('\n\n')
  return result
}

interface Occurrence { number: number; start: number; end: number }
export const occurrences = (text: string): Occurrence[] =>
  Array.from(text.matchAll(pattern), (match) => ({ number: Number(match[1]), start: match.index, end: match.index + match[0].length }))

export type Checked = { ok: true; paragraphs: { block: number; text: string }[] } | { ok: false; error: string }

/** Checks the model's answer and splits it into paragraphs (still with placeholders). */
export function validate(response: string, chunk: Protected): Checked {
  const found = occurrences(response)
  const counts = new Map<number, number>()
  for (const { number } of found) counts.set(number, (counts.get(number) ?? 0) + 1)
  const list = (numbers: Iterable<number>) => [...numbers].sort((a, b) => a - b).join(', ')
  const unknown = [...counts.keys()].filter((n) => !chunk.owner.has(n))
  if (unknown.length) return { ok: false, error: `unknown placeholders ${list(unknown)}` }
  const missing = [...chunk.owner.keys()].filter((n) => !counts.has(n))
  if (missing.length) return { ok: false, error: `missing placeholders ${list(missing)}` }
  const duplicated = [...counts].filter(([, count]) => count > 1).map(([n]) => n)
  if (duplicated.length) return { ok: false, error: `duplicated placeholders ${list(duplicated)}` }
  const isAnchor = new Set(chunk.anchors)
  const anchors = found.filter(({ number }) => isAnchor.has(number))
  if (anchors.some(({ number }, i) => number !== chunk.anchors[i])) return { ok: false, error: 'paragraph order changed' }
  const paragraphs: { block: number; text: string }[] = []
  for (const [i, anchor] of anchors.entries()) {
    const block = chunk.owner.get(anchor.number)!
    const text = response.slice(anchor.end, anchors[i + 1]?.start ?? response.length)
    const moved = occurrences(text).find(({ number }) => chunk.owner.get(number) !== block)
    if (moved) return { ok: false, error: `placeholder ${moved.number} moved to another paragraph` }
    paragraphs.push({ block, text: text.trim() })
  }
  return { ok: true, paragraphs }
}

/** Puts the originals back; an error when the order of inline structure changed. */
export function restore(paragraphs: { block: number; text: string }[], chunk: Protected): { ok: true; texts: Map<number, string> } | { ok: false; error: string } {
  const texts = new Map<number, string>()
  for (const { block, text } of paragraphs) {
    const restored = text.replace(pattern, (whole, number: string) => chunk.literals.get(Number(number)) ?? whole)
    if (tokenSequence(restored).join() !== tokenSequence(chunk.originals.get(block) ?? '').join()) return { ok: false, error: `inline structure order changed in block ${block}` }
    texts.set(block, restored)
  }
  return { ok: true, texts }
}

/** Groups rewritable blocks into parts of about 1500–2500 words without splitting paragraphs. */
export function chunks(document: TextDocument, minimum = 1500, maximum = 2500): number[][] {
  const out: number[][] = []
  let current: number[] = []
  let words = 0
  for (const block of document.blocks) {
    if (!block.rewritable) continue
    const count = countWords(plainText(block))
    if (current.length && (words >= minimum || words + count > maximum)) { out.push(current); current = []; words = 0 }
    current.push(block.id)
    words += count
  }
  if (current.length) out.push(current)
  return out
}

/** Long dashes used as punctuation become commas, spaces are normalised. Placeholders are not touched. */
export function postProcess(text: string): string {
  let out = ''
  let position = 0
  // A dash opens a dialogue line only at the start of a paragraph (right after its anchor).
  let startsParagraph = true
  for (const { start, end } of occurrences(text)) {
    const before = text.slice(0, start).trimEnd() === '' || /\n *$/.test(text.slice(0, start))
    out += cleanPlain(text.slice(position, start), startsParagraph) + text.slice(start, end)
    position = end
    startsParagraph = before
  }
  return out + cleanPlain(text.slice(position), startsParagraph)
}

const cleanPlain = (text: string, startsParagraph: boolean) =>
  text.split('\n').map((line, i) => cleanLine(line, i > 0 || startsParagraph)).join('\n')

function cleanLine(line: string, mayBeDialogue: boolean): string {
  const opening = mayBeDialogue ? /^( *)([—–] )?/.exec(line)! : null
  const leading = opening?.[1] ?? ''
  const dialogue = opening?.[2] ? '— ' : ''
  const body = line.slice(leading.length + dialogue.length)
    // "Москва — это столица": a comma would be a mistake here, people type a hyphen.
    .replace(/\s+[—–]\s+(?=(?:это|вот|значит)(?!\p{L}))/gu, ' - ')
    .replace(/\s+[—–]\s+/g, ', ')
    .replace(/(?<=\p{L})[—–](?=\p{L})/gu, '-')
    .replace(/\s*[—–]\s*/g, ', ')
    .replace(/,\s*,/g, ',')
    .replace(/,\s*([.!?;:])/g, '$1')
    .replace(/[ \t]{2,}/g, ' ')
    .replace(/ +([,.;:!?…])/g, '$1')
  return leading + dialogue + body
}

