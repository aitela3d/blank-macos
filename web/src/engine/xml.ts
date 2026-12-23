/** Port of XMLTokenizer.swift: joining the raw tokens gives back exactly the input. */
export type TokenKind = 'start' | 'end' | 'empty' | 'text' | 'other'
export interface Token { kind: TokenKind; raw: string; name?: string }

export class XMLError extends Error {}

export function tokenize(xml: string): Token[] {
  const tokens: Token[] = []
  let i = 0
  const close = (needle: string, from: number, at: number) => {
    const found = xml.indexOf(needle, from)
    if (found < 0) throw new XMLError(`malformed at ${at}`)
    return found + needle.length
  }
  while (i < xml.length) {
    const open = xml.indexOf('<', i)
    if (open !== i) {
      const end = open < 0 ? xml.length : open
      tokens.push({ kind: 'text', raw: xml.slice(i, end) })
      i = end
      continue
    }
    let end: number
    if (xml.startsWith('<!--', i)) end = close('-->', i + 4, i)
    else if (xml.startsWith('<![CDATA[', i)) end = close(']]>', i + 9, i)
    else if (xml.startsWith('<?', i)) end = close('?>', i + 2, i)
    else if (xml.startsWith('<!', i)) {
      let j = i + 2
      let depth = 0
      for (; j < xml.length; j++) {
        const c = xml[j]
        if (c === '[') depth++
        else if (c === ']') depth--
        else if (c === '>' && depth <= 0) break
      }
      if (j >= xml.length) throw new XMLError(`malformed at ${i}`)
      end = j + 1
    } else {
      let j = i + 1
      let quote = ''
      for (; j < xml.length; j++) {
        const c = xml[j]!
        if (quote) { if (c === quote) quote = '' } else if (c === '"' || c === "'") quote = c
        else if (c === '>') break
      }
      if (j >= xml.length) throw new XMLError(`malformed at ${i}`)
      end = j + 1
      const raw = xml.slice(i, end)
      const isEnd = raw[1] === '/'
      const name = /^<\/?([^\s/>]*)/.exec(raw)?.[1] ?? ''
      if (!name) throw new XMLError(`malformed at ${i}`)
      tokens.push({ kind: isEnd ? 'end' : raw[raw.length - 2] === '/' ? 'empty' : 'start', raw, name })
      i = end
      continue
    }
    tokens.push({ kind: 'other', raw: xml.slice(i, end) })
    i = end
  }
  return tokens
}

/** Index of the token that closes the element opened at `start` (`start` itself for empty tags); -1 when unclosed. */
export function matchingEnd(tokens: Token[], start: number): number {
  const opening = tokens[start]!
  if (opening.kind !== 'start') return start
  let depth = 0
  for (let i = start; i < tokens.length; i++) {
    const token = tokens[i]!
    if (token.name !== opening.name) continue
    if (token.kind === 'start') depth++
    else if (token.kind === 'end' && --depth === 0) return i
  }
  return -1
}

/** Every element is closed in the right order and there is exactly one root. */
export function isWellFormed(xml: string): boolean {
  let tokens: Token[]
  try { tokens = tokenize(xml) } catch { return false }
  const stack: string[] = []
  let roots = 0
  for (const token of tokens) {
    if (token.kind === 'start') { if (stack.length === 0) roots++; stack.push(token.name!) }
    else if (token.kind === 'empty') { if (stack.length === 0) roots++ }
    else if (token.kind === 'end') { if (stack.pop() !== token.name) return false }
    else if (token.kind === 'text' && stack.length === 0 && token.raw.replace(/^\uFEFF/, '').trim() !== '') return false
    if (token.kind === 'text' && /&(?!#\d+;|#x[0-9a-fA-F]+;|[A-Za-z_][\w.-]*;)/.test(token.raw)) return false
  }
  return stack.length === 0 && roots === 1
}

const named: Record<string, string> = {
  amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: '\u00a0', mdash: '—', ndash: '–', hellip: '…', laquo: '«', raquo: '»',
  ldquo: '“', rdquo: '”', lsquo: '‘', rsquo: '’', bdquo: '„', copy: '©', reg: '®', trade: '™', shy: '\u00ad', thinsp: '\u2009',
  ensp: '\u2002', emsp: '\u2003', middot: '·', deg: '°', times: '×', minus: '−', euro: '€', sect: '§',
}

/** Decodes character references; null when an unknown named entity is present. */
export function decodeEntities(text: string): string | null {
  if (!text.includes('&')) return text
  let unknown = false
  const out = text.replace(/&([^;&]{1,9});/g, (whole, entity: string) => {
    const code = /^#x([0-9a-f]+)$/i.exec(entity) ? parseInt(entity.slice(2), 16) : /^#\d+$/.test(entity) ? Number(entity.slice(1)) : NaN
    if (code > 0 && code <= 0x10ffff && !(code >= 0xd800 && code <= 0xdfff)) return String.fromCodePoint(code)
    const value = named[entity]
    if (value === undefined) unknown = true
    return value ?? whole
  })
  return unknown ? null : out
}

export const escapeText = (text: string) => text.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;')
export const escapeAttribute = (text: string) => escapeText(text).replaceAll('"', '&quot;')
export const escapeRegExp = (text: string) => text.replace(/[.*+?^${}()|[\]\\/-]/g, '\\$&')

export function attribute(name: string, rawTag: string): string | null {
  const match = new RegExp(`\\s${escapeRegExp(name)}\\s*=\\s*(?:"([^"]*)"|'([^']*)')`).exec(rawTag)
  return match ? match[1] ?? match[2] ?? '' : null
}
