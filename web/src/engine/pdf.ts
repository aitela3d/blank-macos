import { PDFArray, PDFContext, PDFDict, PDFHexString, PDFName, PDFObject, PDFParser, PDFRawStream, PDFRef, PDFStream, PDFStreamWriter, PDFString } from '@cantoo/pdf-lib'
import { equalBytes, indexOf, latin1, sha256, startsWith } from './bytes'
import { blankJPEG, endOfJPEG, isJPEG } from './jpeg'
import { hasLocation } from './pictures'
import { openPDF } from './pdfjs'
import { CleanError, msg, type Message } from './types'

/**
 * PDF cleaning. The document is written anew from the objects that are really used, so old versions and deleted
 * metadata do not stay in the file. Page contents, fonts and pictures are copied byte for byte.
 */
const name = (text: string) => PDFName.of(text)
const key = { metadata: name('Metadata'), pieceInfo: name('PieceInfo'), lastModified: name('LastModified'), type: name('Type'),
  subtype: name('Subtype'), filter: name('Filter'), title: name('T'), modified: name('M'), created: name('CreationDate'),
  modDate: name('ModDate'), params: name('Params'), thumb: name('Thumb') }

export const isSigned = (data: Uint8Array) => indexOf(data, '/ByteRange') >= 0 && indexOf(data, '/Sig') >= 0
export const isEncrypted = (data: Uint8Array) => /\/Encrypt\s*(\d+\s+\d+\s+R|<<)/.test(latin1(data))

const parse = (data: Uint8Array): Promise<PDFContext> => PDFParser.forBytesWithOptions(data, 200).parseDocument()
const dictOf = (object: PDFObject | undefined): PDFDict | null => object instanceof PDFDict ? object : object instanceof PDFStream ? object.dict : null
const typeName = (dict: PDFDict, k: PDFName) => { const value = dict.context.lookup(dict.get(k)); return value instanceof PDFName ? value.asString() : '' }
const isJPEGStream = (stream: PDFRawStream) => typeName(stream.dict, key.filter) === '/DCTDecode' && isJPEG(stream.contents)

const markup = new Set(['/Text', '/FreeText', '/Line', '/Square', '/Circle', '/Polygon', '/PolyLine', '/Highlight', '/Underline', '/Squiggly',
  '/StrikeOut', '/Caret', '/Stamp', '/Ink', '/Popup', '/FileAttachment', '/Sound', '/Redact'])

/** Keys of a dictionary that are removed because they only describe who, when and with what. */
function personalKeys(dict: PDFDict): PDFName[] {
  const out: PDFName[] = []
  const metadata = dictOf(dict.context.lookup(dict.get(key.metadata)))
  if (metadata && (typeName(metadata, key.type) === '/Metadata' || typeName(metadata, key.subtype) === '/XML')) out.push(key.metadata)
  if (dict.has(key.pieceInfo)) out.push(key.pieceInfo, key.lastModified)
  if (typeName(dict, key.type) === '/Page') out.push(key.thumb)
  const subtype = typeName(dict, key.subtype)
  if (markup.has(subtype)) out.push(key.title, key.modified, key.created)
  else if (subtype === '/Widget' || subtype === '/Link') out.push(key.modified)
  if (typeName(dict, key.type) === '/EmbeddedFile') {
    const params = dictOf(dict.context.lookup(dict.get(key.params)))
    params?.delete(key.created)
    params?.delete(key.modDate)
  }
  return out.filter((k) => dict.has(k))
}

function children(object: PDFObject): PDFObject[] {
  if (object instanceof PDFArray) return object.asArray()
  const dict = dictOf(object)
  return dict ? dict.entries().map(([, value]) => value) : []
}

/** Visits every object that is used, starting with `roots`. */
function walk(context: PDFContext, roots: PDFObject[], visit: (object: PDFObject) => void): Set<PDFRef> {
  const seen = new Set<PDFRef>()
  const stack = [...roots]
  for (let object = stack.pop(); object; object = stack.pop()) {
    if (object instanceof PDFRef) {
      if (seen.has(object)) continue
      seen.add(object)
      const target = context.lookup(object)
      if (target) stack.push(target)
      continue
    }
    visit(object)
    stack.push(...children(object))
  }
  return seen
}

/** Turns the parsed document into one without personal data. `info` becomes the only document properties. */
async function rebuild(context: PDFContext, info: PDFDict | null): Promise<Uint8Array> {
  const root = context.trailerInfo.Root
  if (!root) throw new Error('no catalog')
  walk(context, [root], (object) => {
    const dict = dictOf(object)
    if (dict) for (const k of personalKeys(dict)) dict.delete(k)
  })
  context.trailerInfo.Info = info ? context.register(info) : undefined
  context.trailerInfo.ID = undefined
  const used = walk(context, [root, ...(context.trailerInfo.Info ? [context.trailerInfo.Info] : [])], () => {})
  for (const [ref, object] of context.enumerateIndirectObjects()) {
    if (!used.has(ref)) { context.delete(ref); continue }
    if (object instanceof PDFRawStream && isJPEGStream(object)) {
      const copy = object.contents.slice()
      if (blankJPEG(copy) > 0) context.assign(ref, PDFRawStream.of(object.dict, copy))
    }
  }
  return PDFStreamWriter.forContext(context, 200).serializeToBuffer()
}

/** Both documents have the same structure and the same bytes in every stream, apart from the removed personal data. */
async function sameStructure(before: Uint8Array, after: Uint8Array): Promise<string | null> {
  const [a, b] = [await parse(before), await parse(after)]
  const pairs = new Map<PDFRef, PDFRef>()
  const stack: [PDFObject | undefined, PDFObject | undefined, string][] = [[a.trailerInfo.Root, b.trailerInfo.Root, 'Root']]
  for (let next = stack.pop(); next; next = stack.pop()) {
    let [x, y] = next
    const path = next[2]
    if (x instanceof PDFRef && y instanceof PDFRef) {
      const known = pairs.get(x)
      if (known) { if (known !== y) return `${path}: different object`; continue }
      pairs.set(x, y)
    }
    x = x && a.lookup(x)
    y = y && b.lookup(y)
    if (!x && !y) continue
    if (!x || !y || x.constructor !== y.constructor) return `${path}: ${x?.constructor.name} → ${y?.constructor.name}`
    if (x instanceof PDFArray && y instanceof PDFArray) {
      if (x.size() !== y.size()) return `${path}: array size`
      for (let i = 0; i < x.size(); i++) stack.push([x.get(i), y.get(i), `${path}[${i}]`])
      continue
    }
    const [dictX, dictY] = [dictOf(x), dictOf(y)]
    if (!dictX || !dictY) { if (x.toString() !== y.toString()) return `${path}: value`; continue }
    const removed = new Set(personalKeys(dictX))
    const skip = (k: PDFName) => removed.has(k) || (x instanceof PDFStream && k.asString() === '/Length')
    for (const [k, value] of dictX.entries()) if (!skip(k)) stack.push([value, dictY.get(k), `${path}${k.asString()}`])
    if (dictY.keys().some((k) => !dictX.has(k) && !skip(k))) return `${path}: new key`
    if (x instanceof PDFRawStream && y instanceof PDFRawStream && !equalBytes(x.contents, y.contents)) {
      const copy = x.contents.slice()
      if (!isJPEGStream(x) || blankJPEG(copy) === 0 || !equalBytes(copy, y.contents)) return `${path}: stream`
    }
  }
  return null
}

// MARK: Checks with an independent reader (pdf.js)

export interface PDFPrint { pages: number; text: string }

/** Number of pages and a hash of the text of every page. */
export async function pdfPrint(data: Uint8Array): Promise<PDFPrint> {
  const { document, close } = await openPDF(data)
  try {
    const texts: string[] = []
    for (let i = 1; i <= document.numPages; i++) {
      const page = await document.getPage(i)
      const content = await page.getTextContent()
      texts.push(content.items.map((item) => ('str' in item ? item.str : '')).join(' ').replace(/\s+/g, ' ').trim())
      page.cleanup()
    }
    return { pages: document.numPages, text: await sha256(texts.join('\0')) }
  } finally { await close() }
}

const samePrint = (a: PDFPrint, b: PDFPrint) => a.pages === b.pages && a.text === b.text

/** Something personal can still be read: document properties (except the allowed ones), XMP or authors of notes. */
async function hasPersonalData(data: Uint8Array, allowed: Set<string>): Promise<boolean> {
  const { document, close } = await openPDF(data)
  try {
    const { info, metadata } = await document.getMetadata()
    if (metadata) return true
    const technical = new Set(['PDFFormatVersion', 'Language', 'EncryptFilterName', 'Trapped', ...allowed])
    for (const [k, value] of Object.entries(info as Record<string, unknown>)) {
      if (typeof value === 'string' && value.trim() !== '' && !technical.has(k)) return true
      if (k === 'Custom' && value && Object.values(value).some((item) => String(item).trim() !== '')) return true
    }
    for (let i = 1; i <= document.numPages; i++) {
      const page = await document.getPage(i)
      const notes = await page.getAnnotations() as { subtype?: string; titleObj?: { str?: string } }[]
      if (notes.some((note) => note.subtype !== 'Widget' && note.titleObj?.str?.trim())) return true
      page.cleanup()
    }
    return false
  } finally { await close() }
}

// MARK: Cleaning

export type PDFOutcome = { data: Uint8Array; notes: Message[] } | { skip: Message }

async function openOriginal(data: Uint8Array): Promise<PDFPrint | { skip: Message }> {
  if (isEncrypted(data)) return { skip: msg('clean.skip.pdf.encrypted') }
  if (isSigned(data)) return { skip: msg('clean.skip.pdf.signed') }
  try { return await pdfPrint(data) } catch (error) { throw new CleanError(msg('clean.error.pdf.open'), String(error)) }
}

/** Rebuilds and checks; null when this document does not survive it intact. */
async function rebuiltChecked(data: Uint8Array, print: PDFPrint, makeInfo: (context: PDFContext) => PDFDict | null): Promise<{ data: Uint8Array } | { problem: string }> {
  try {
    const context = await parse(data)
    const result = await rebuild(context, makeInfo(context))
    const problem = await sameStructure(data, result)
    if (problem) return { problem }
    return samePrint(print, await pdfPrint(result)) ? { data: result } : { problem: 'text differs' }
  } catch (error) { return { problem: String(error) } }
}

const oldInfo = (context: PDFContext) => dictOf(context.lookup(context.trailerInfo.Info as PDFObject))

export async function cleanPDF(data: Uint8Array, keepCreationDate: boolean): Promise<PDFOutcome> {
  const print = await openOriginal(data)
  if ('skip' in print) return print
  const rebuilt = await rebuiltChecked(data, print, (context) => {
    const date = keepCreationDate ? context.lookup(oldInfo(context)?.get(key.created)) : undefined
    return date instanceof PDFString || date instanceof PDFHexString
      ? context.obj({ CreationDate: PDFString.of(utcDate(date.decodeText())) }) : null
  })
  if ('data' in rebuilt) return { data: rebuilt.data, notes: [msg('clean.note.pdf.rebuilt.web')] }
  // Unusual file: the same bytes with blanked metadata, accepted only if nothing personal can be read any more.
  const patched = patchInPlace(data, keepCreationDate ? ['CreationDate'] : [])
  try {
    if (!hasCompressedXMP(patched) && samePrint(print, await pdfPrint(patched))
      && !(await hasPersonalData(patched, new Set(keepCreationDate ? ['CreationDate'] : [])))) return { data: patched, notes: [msg('clean.note.pdf.inplace')] }
  } catch { /* reported below */ }
  console.info('PDF rebuild:', rebuilt.problem)
  return { skip: msg('clean.skip.pdf.rebuild') }
}

/** Dates are written in UTC: a time zone would itself be information. */
export function utcDate(text: string): string {
  const match = /^D:(\d{4})(\d\d)(\d\d)(\d\d)(\d\d)(\d\d)([+-])(\d\d)'?(\d\d)?'?$/.exec(text)
  if (!match) return text
  const [year, month, day, hour, minute, second] = match.slice(1, 7).map(Number) as [number, number, number, number, number, number]
  const offset = (Number(match[8]) * 60 + Number(match[9] ?? 0)) * (match[7] === '-' ? -1 : 1)
  const date = new Date(Date.UTC(year, month - 1, day, hour, minute - offset, second))
  return `D:${date.toISOString().replace(/\D/g, '').slice(0, 14)}Z`
}

// MARK: Editing document properties

/** Changes one document property (or deletes it); XMP goes away because it would repeat the old values. */
export async function editPDF(data: Uint8Array, field: string | null, value?: string): Promise<PDFOutcome> {
  const print = await openOriginal(data)
  if ('skip' in print) return print
  const rebuilt = await rebuiltChecked(data, print, (context) => {
    const info = oldInfo(context) ?? context.obj({})
    if (field) {
      if (value === undefined) info.delete(name(field))
      else info.set(name(field), PDFHexString.fromText(value))
    }
    return info
  })
  if ('data' in rebuilt) return { data: rebuilt.data, notes: [] }
  throw new CleanError(msg('edit.error.pdf.rebuild'), rebuilt.problem)
}

// MARK: Same-length patching (port of PDFCleaner.swift)

const dictionaryBody = '(?:[^<>]|<[^<]|>[^>])*?'

export function patchInPlace(data: Uint8Array, keepKeys: string[]): Uint8Array {
  const out = data.slice()
  const text = latin1(out)
  const blank = (start: number, end: number) => { for (let i = start; i < end; i++) if (out[i] !== 0x0a && out[i] !== 0x0d) out[i] = 0x20 }
  // Document properties named in the trailers.
  const references = new Set([...text.matchAll(/\/Info\s+(\d+)\s+(\d+)\s+R/g)].map((m) => `${m[1]} ${m[2]}`))
  for (const reference of references) {
    const [number, generation] = reference.split(' ')
    for (const match of text.matchAll(new RegExp(`(?<![0-9])${number}\\s+${generation}\\s+obj\\s*<<(${dictionaryBody})>>\\s*endobj`, 'g'))) {
      const start = match.index + match[0].indexOf('<<') + 2
      const body = match[1]!
      const kept = keepKeys.map((k) => {
        const entry = new RegExp(`/${k}(?![A-Za-z0-9])\\s*\\(((?:[^()\\\\]|\\\\.)*)\\)`).exec(body)
        return entry ? `/${k} (${utcDate(entry[1]!)})` : ''
      }).join(' ')
      if (kept.length > body.length) continue
      for (let i = 0; i < body.length; i++) out[start + i] = i < kept.length ? kept.charCodeAt(i) : 0x20
    }
  }
  // XMP packets and the links to them.
  for (let start = indexOf(out, '<?xpacket begin'); start >= 0;) {
    const last = indexOf(out, '<?xpacket end', start)
    const end = last < 0 ? -1 : indexOf(out, '?>', last)
    if (end < 0) break
    blank(start, end + 2)
    start = indexOf(out, '<?xpacket begin', end)
  }
  for (const match of text.matchAll(/\/Metadata\s+\d+\s+\d+\s+R/g)) blank(match.index, match.index + match[0].length)
  for (const start of photoStarts(out)) blankJPEG(out, start)
  return out
}

const hasCompressedXMP = (data: Uint8Array) =>
  [...latin1(data).matchAll(new RegExp(`<<${dictionaryBody}/Subtype\\s*/XML${dictionaryBody}>>`, 'g'))].some((match) => match[0].includes('/Filter'))

/** Where JPEG pictures stored as plain JPEG begin (this is how scanners and "photo to PDF" apps write them). */
function photoStarts(data: Uint8Array): number[] {
  const out: number[] = []
  for (let at = indexOf(data, 'stream'); at >= 0; at = indexOf(data, 'stream', at + 6)) {
    let start = at + 6
    if (data[start] === 0x0d) start++
    if (data[start] === 0x0a) start++
    if (isJPEG(data, start) && !startsWith(data, 'end', at - 3)) out.push(start)
  }
  return out
}

const photoAt = (data: Uint8Array, start: number) => { const end = endOfJPEG(data, start); return data.subarray(start, end < 0 ? data.length : end) }
export const pdfPhotos = (data: Uint8Array) => photoStarts(data).map((start) => photoAt(data, start))

/** "GPS only": blanks the shooting data of the photos with coordinates; null when there are none. */
export async function removePhotoLocations(data: Uint8Array): Promise<Uint8Array | null> {
  const starts = photoStarts(data).filter((start) => hasLocation(photoAt(data, start)))
  if (starts.length === 0) return null
  if (isSigned(data)) throw new CleanError(msg('clean.skip.pdf.signed'))
  const out = data.slice()
  for (const start of starts) blankJPEG(out, start)
  if (!samePrint(await pdfPrint(data), await pdfPrint(out))) throw new CleanError(msg('clean.error.verify'), 'PDF text differs')
  return out
}

/** JPEG pictures (at least 64×64) of every page, as stored. */
export async function pagePhotos(data: Uint8Array): Promise<Uint8Array[][]> {
  const context = await parse(data)
  const child = (dict: PDFDict | null, k: string) => dictOf(dict ? context.lookup(dict.get(name(k))) : undefined)
  const pages: Uint8Array[][] = []
  const visit = (node: PDFDict | null, inherited: PDFDict | null, depth: number) => {
    if (!node || depth > 40) return
    const resources = child(node, 'Resources') ?? inherited
    const kids = context.lookup(node.get(name('Kids')))
    if (kids instanceof PDFArray) { for (const kid of kids.asArray()) visit(dictOf(context.lookup(kid)), resources, depth + 1); return }
    const photos: Uint8Array[] = []
    for (const [, value] of child(resources, 'XObject')?.entries() ?? []) {
      const object = context.lookup(value)
      if (!(object instanceof PDFRawStream) || typeName(object.dict, key.subtype) !== '/Image' || !isJPEGStream(object)) continue
      const size = (k: string) => Number(context.lookup(object.dict.get(name(k)))?.toString() ?? 0)
      if (size('Width') >= 64 && size('Height') >= 64) photos.push(object.contents)
    }
    pages.push(photos)
  }
  visit(child(dictOf(context.lookup(context.trailerInfo.Root as PDFObject)), 'Pages'), null, 0)
  return pages
}
