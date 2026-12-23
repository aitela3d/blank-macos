import table from '../generated/office.json'
import { concat, decodeStrict, decodeText, encodeText, indexOf } from './bytes'
import { escapeRegExp } from './xml'
import type { Part } from './zip'

/**
 * Port of OfficeRules.swift: where Excel, PowerPoint and SharePoint keep personal data. The table itself comes from
 * that file (scripts/prepare.mjs); the group "v" of `find` is the value for the person, `put` is what stays instead.
 */
interface Rule { field: string; part: RegExp; find: RegExp; put: string; hidden: boolean }
const compile = (rows: typeof table.rows): Rule[] => rows.map(({ field, part, find, put, hidden }) =>
  ({ field, part: new RegExp(part, 'i'), find: new RegExp(find, 'gi'), put, hidden }))
const rules = compile(table.rows)
const removedParts = compile(table.removedParts)

export const ruleFields = new Set([...rules, ...removedParts].map((rule) => rule.field))
const rulesFor = (path: string, field?: string) => rules.filter((rule) => (field === undefined || rule.field === field) && rule.part.test(path))
export const isTouched = (path: string) => rules.some((rule) => rule.part.test(path))
/** Parts that are personal as a whole: printer, history of changes, company label. */
export const isRemoved = (path: string, field?: string) =>
  removedParts.some((rule) => (field === undefined || rule.field === field) && rule.part.test(path))

/**
 * A sheet in three pieces. The cells are never changed and not even decoded: there can be hundreds of megabytes
 * of them. Every other part is all "head".
 */
export function splitSheet({ path, data }: Part): { head: Uint8Array; cells: Uint8Array; tail: Uint8Array } {
  const nothing = data.subarray(0, 0)
  const whole = { head: data, cells: nothing, tail: nothing }
  if (!/^xl\/worksheets\/.*\.xml$/.test(path)) return whole
  const first = indexOf(data, 'sheetData')
  if (first < 0) return whole
  // The closing tag is near the end: look there first, then everywhere.
  let last = -1
  for (let from = Math.max(first, data.length - 200_000); last < 0; from = first) {
    for (let at = indexOf(data, 'sheetData', from); at >= 0; at = indexOf(data, 'sheetData', at + 1)) last = at
    if (from === first) break
  }
  const start = data.lastIndexOf(0x3c, first)
  const end = data.indexOf(0x3e, last)
  if (last < 0 || start < 0 || end < 0) return whole
  return { head: data.subarray(0, start), cells: data.subarray(start, end + 1), tail: data.subarray(end + 1) }
}

/** The text before and after the cells without personal data; null when there is nothing to change. */
export function cleanedText(part: Part, field?: string): { head: string; tail: string } | null {
  const list = rulesFor(part.path, field)
  if (list.length === 0) return null
  const { head, tail } = splitSheet(part)
  const [before, after] = [decodeStrict(head), decodeStrict(tail)]
  if (before === null || after === null) return null
  const apply = (xml: string) => {
    const named = list.some((rule) => rule.field === 'CommentAuthors') ? withoutNamesInNotes(xml) : xml
    return list.reduce((text, rule) => text.replace(rule.find, rule.put), named)
  }
  const out = { head: apply(before), tail: apply(after) }
  return out.head === before && out.tail === after ? null : out
}

/** The part without personal data. When there is nothing to change, the same part comes back. */
export function cleanPart(part: Part, field?: string): Part {
  const text = cleanedText(part, field)
  return text ? { path: part.path, data: concat([encodeText(text.head), splitSheet(part).cells, encodeText(text.tail)]) } : part
}

/** Excel starts the text of a note with the name of its author: "Ivan Petrov:". */
function withoutNamesInNotes(xml: string): string {
  const rule = rules.find((r) => r.field === 'CommentAuthors')
  if (!rule || !xml.includes('commentList')) return xml
  return [...new Set(valuesOf(rule, xml))].reduce((text, name) => text.replace(
    new RegExp(`(<(?:\\w+:)?text>(?:\\s|<(?!(?:\\w+:)?t[\\s>/])[^>]*>)*<(?:\\w+:)?t(?:\\s[^>]*)?>)${escapeRegExp(name)}(?=:)`, 'g'), '$1Author'), xml)
}

// MARK: Reading

/** What Office writes instead of removed data: not information. */
const isNeutral = (value: string) => value === '' || ['Author', 'A', 'None'].includes(value) || value.startsWith('2000-01-01T00:00:00') || /^View [0-9A-F]{8}$/i.test(value)
const valuesOf = (rule: Rule, xml: string) => [...xml.matchAll(rule.find)].map((match) => match.groups?.v ?? '').filter((value) => !isNeutral(value))

const unescape = (text: string) => text.replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&quot;', '"').replaceAll('&apos;', "'").replaceAll('&amp;', '&')

/** Fields of the whole package, one line per name. */
export function officeFields(parts: Part[]): { name: string; value: string }[] {
  const found = new Map<string, string[]>()
  const add = (field: string, values: string[]) => {
    for (const value of values) {
      const text = unescape(value.replace(/(?:\s|<[^>]*>)+/g, ' ')).trim()
      const list = found.get(field) ?? []
      if (text && !list.includes(text)) found.set(field, [...list, text])
    }
  }
  for (const part of parts) {
    for (const rule of removedParts) {
      if (!rule.part.test(part.path)) continue
      const names = part.path.endsWith('.bin') ? [printerName(part.data)].filter((name) => name !== null) : valuesOf(rule, decodeText(part.data))
      add(rule.field, names.length ? names : [part.path.split('/').at(-1)!])
    }
    const shown = rulesFor(part.path).filter((rule) => !rule.hidden)
    if (shown.length === 0) continue
    const { head, tail } = splitSheet(part)
    const xml = decodeText(head) + decodeText(tail)
    for (const rule of shown) add(rule.field, valuesOf(rule, xml))
  }
  return [...ruleFields].flatMap((name) => {
    const list = found.get(name)
    return list ? [{ name, value: list.slice(0, 10).join('; ') + (list.length > 10 ? `; +${list.length - 10}` : '') }] : []
  })
}

/** Windows printer settings start with the name of the printer (32 UTF-16 characters); macOS stores a property list. */
function printerName(data: Uint8Array): string | null {
  if (decodeText(data.subarray(0, 5)) === '<?xml') return 'macOS'
  const name = new TextDecoder('utf-16le').decode(data.subarray(0, 64)).split('\0')[0]!
  return name === '' || /[\u0000-\u001f\ufffd]/.test(name) ? null : name
}
