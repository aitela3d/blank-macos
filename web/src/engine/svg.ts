import { decodeStrict, encodeText } from './bytes'
import { CleanError, msg } from './types'
import { matchingEnd, tokenize, type Token } from './xml'

/** Port of SVGCleaner.swift: removes what editors leave behind; everything that draws stays byte-identical. */
const editorPrefixes = ['inkscape:', 'sodipodi:']

export function cleanSVG(data: Uint8Array): Uint8Array {
  const xml = decodeStrict(data)
  if (xml === null) throw new CleanError(msg('clean.error.svg.read'), 'not UTF-8')
  let tokens: Token[]
  try { tokens = tokenize(xml) } catch (error) { throw new CleanError(msg('clean.error.svg.read'), String(error)) }
  let out = ''
  let depth = 0
  for (let i = 0; i < tokens.length; i++) {
    const token = tokens[i]!
    switch (token.kind) {
      case 'other':
        if (!token.raw.startsWith('<!--')) out += token.raw
        break
      case 'start':
        if (removesElement(token.name!, depth)) {
          i = matchingEnd(tokens, i)
          if (i < 0) throw new CleanError(msg('clean.error.svg.read'), `unclosed <${token.name}>`)
        } else {
          out += stripAttributes(token.raw, depth === 0)
          depth++
        }
        break
      case 'empty':
        if (!removesElement(token.name!, depth)) out += stripAttributes(token.raw, depth === 0)
        break
      case 'end':
        depth--
        out += token.raw
        break
      default:
        out += token.raw
    }
  }
  return encodeText(out)
}

function removesElement(name: string, depth: number): boolean {
  const local = name.split(':').at(-1)!
  const isSVG = !name.includes(':') || name.startsWith('svg:')
  if (isSVG && local === 'metadata') return true
  if (name === 'sodipodi:namedview' || name === 'i:pgf') return true
  return depth === 1 && isSVG && (local === 'title' || local === 'desc')
}

const stripAttributes = (raw: string, root: boolean) => filterAttributes(raw, (name) =>
  editorPrefixes.some((prefix) => name.startsWith(prefix)) || (root && (name === 'aria-label' || name === 'aria-description')))

/** Removes attributes for which `drop` is true, keeping every other character. A tag it cannot parse stays unchanged. */
export function filterAttributes(raw: string, drop: (name: string) => boolean): string {
  const head = /^<[^\s/>]*/.exec(raw)
  if (!head) return raw
  let out = head[0]
  let changed = false
  const attributePattern = /(\s+)([^\s=/>]+)\s*=\s*(?:"[^"]*"|'[^']*')/y
  attributePattern.lastIndex = out.length
  let position = out.length
  for (let match = attributePattern.exec(raw); match; match = attributePattern.exec(raw)) {
    if (drop(match[2]!)) changed = true
    else out += match[0]
    position = attributePattern.lastIndex
  }
  const rest = raw.slice(position)
  if (!/^\s*\/?>$/.test(rest)) return raw
  return changed ? out + rest : raw
}
