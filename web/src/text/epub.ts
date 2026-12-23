import { decodeText, encodeText } from '../engine/bytes'
import { msg, type Message } from '../engine/types'
import { attribute, decodeEntities, escapeText, isWellFormed, matchingEnd, tokenize, type Token } from '../engine/xml'
import type { Part } from '../engine/zip'
import { rewrittenOf } from './docx-text'
import { countWords, ImportError, plainText, stripTokens, TOKEN_LIMIT, type Block, type TextDocument } from './document'
import { applyReplacements, ParagraphBuilder, rebuild, shownAtoms, type Structured } from './structured'

/**
 * Port of EpubText.swift. Paragraph-like elements are rewritten in place; inline markup is kept as structure tokens;
 * tables, code, navigation and everything else stay byte-identical.
 */
const blockNames = new Set(['p', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'li', 'dt', 'dd', 'figcaption', 'blockquote'])
const blockLevel = new Set(['p', 'div', 'ul', 'ol', 'table', 'li', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'blockquote', 'section', 'figure',
  'pre', 'dl', 'article', 'aside', 'header', 'footer'])
const excluded = new Set(['table', 'pre', 'code', 'script', 'style', 'nav', 'svg', 'math', 'head'])
const local = (name = '') => (name.split(':').at(-1) ?? name).toLowerCase()

/** "a/b/../c" → "a/c" */
const normalize = (path: string) => path.split('/').reduce<string[]>((out, step) => {
  if (step === '..') out.pop()
  else if (step && step !== '.') out.push(step)
  return out
}, []).join('/')
const decodeURL = (text: string) => { try { return decodeURIComponent(text) } catch { return text } }

/** Content documents in reading order. */
export function spine(parts: Part[]): string[] {
  const text = (path: string) => { const part = parts.find((p) => p.path === path); return part ? decodeText(part.data) : null }
  const container = text('META-INF/container.xml')
  const opfPath = container && /full-path="([^"]+)"/.exec(container)?.[1]
  const opf = opfPath ? text(opfPath) : null
  if (!opfPath || opf === null) throw new ImportError(msg('text.error.import'), 'OPF package not found')
  const base = opfPath.includes('/') ? opfPath.slice(0, opfPath.lastIndexOf('/') + 1) : ''
  const manifest = new Map<string, string>()
  for (const [tag] of opf.matchAll(/<(?:\w+:)?item\b[^>]*>/g)) {
    const [id, href] = [attribute('id', tag), attribute('href', tag)]
    if (id && href) manifest.set(id, normalize(base + decodeURL(decodeEntities(href) ?? href)))
  }
  return [...opf.matchAll(/<(?:\w+:)?itemref\b[^>]*>/g)].flatMap(([tag]) => manifest.get(attribute('idref', tag) ?? '') ?? [])
}

export function epubParagraphs(tokens: Token[]): Structured[] {
  const out: Structured[] = []
  const stack: string[] = []
  for (let i = 0; i < tokens.length; i++) {
    const { kind } = tokens[i]!
    const name = local(tokens[i]!.name)
    if (kind === 'start') {
      if (blockNames.has(name) && !stack.some((parent) => excluded.has(parent))) {
        const end = matchingEnd(tokens, i)
        if (end > 0 && !tokens.slice(i + 1, end).some((token) => token.kind === 'start' && blockLevel.has(local(token.name)))) {
          out.push(parse(tokens, i, end, name))
          i = end
          continue
        }
      }
      stack.push(name)
    } else if (kind === 'end') {
      const last = stack.lastIndexOf(name)
      if (last >= 0) stack.length = last
    }
  }
  return out
}

function parse(tokens: Token[], start: number, end: number, name: string): Structured {
  const builder = new ParagraphBuilder()
  for (const token of tokens.slice(start + 1, end)) {
    const text = token.kind === 'text' ? decodeEntities(token.raw) : null
    if (text === null) builder.addAtom(token.raw, null)
    else builder.addText(text, '')
  }
  const heading = /^h([1-6])$/.exec(name)
  return { start, end, prefix: tokens[start]!.raw, suffix: tokens[end]!.raw, atoms: builder.atoms, formats: builder.formats, text: builder.text,
    rewritable: builder.atoms.length <= TOKEN_LIMIT && countWords(stripTokens(builder.text)) > 0,
    role: heading ? 'heading' : name === 'li' ? 'listItem' : name === 'blockquote' ? 'quote' : 'paragraph', ...(heading ? { level: Number(heading[1]) } : {}) }
}

const lineBreak = (xml: string) => (/^<(?:\w+:)?br\b/i.test(xml) ? '\n' : xml.startsWith('<') ? '' : xml)

export function loadEpub(parts: Part[], sourceName: string): TextDocument {
  const blocks: Block[] = []
  const warnings: Message[] = []
  for (const path of spine(parts)) {
    const part = parts.find((p) => p.path === path)
    if (!part) continue
    let tokens: Token[]
    try { tokens = tokenize(decodeText(part.data)) } catch { warnings.push(msg('text.warning.epub.chapter', path.split('/').at(-1)!)); continue }
    epubParagraphs(tokens).forEach((paragraph, ordinal) => {
      const { text, role, level, rewritable } = paragraph
      const block: Block = { id: blocks.length, role, ...(level ? { level } : {}), text: text.trim(), rewritable, prefix: '', part: path, ordinal, ...shownAtoms(paragraph, lineBreak) }
      if (plainText(block).trim()) blocks.push(block)
    })
  }
  return { source: 'epub', sourceName, blocks, warnings }
}

export function exportEpub(parts: Part[], document: TextDocument): Part[] {
  return parts.map((part) => {
    const texts = rewrittenOf(document, part.path)
    if (texts.size === 0) return part
    const tokens = tokenize(decodeText(part.data))
    const replacements = epubParagraphs(tokens).flatMap((paragraph, ordinal) => {
      const text = texts.get(ordinal)
      if (text === undefined) return []
      // Spaces around the content of the element stay outside the rewritten text.
      const [leading, trailing] = [/^\s*/.exec(paragraph.text)![0], /\s*$/.exec(paragraph.text)![0]]
      const xml = rebuild(paragraph, leading + text + trailing, (piece) => escapeText(piece))
      return xml === null ? [] : [{ start: paragraph.start, end: paragraph.end, xml }]
    })
    const xml = applyReplacements(tokens, replacements)
    if (!isWellFormed(xml)) throw new ImportError(msg('text.error.export'), `rebuilt ${part.path} is not well-formed`)
    return { path: part.path, data: encodeText(xml) }
  })
}
