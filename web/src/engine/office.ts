import { concat, decodeText, encodeText, equalBytes } from './bytes'
import { extensionOf, formatOf, kindOf, type Format } from './formats'
import { brokenLinks, linksOf, removeParts, resolve } from './office-links'
import { cleanedText, cleanPart, isRemoved, isTouched, officeFields, ruleFields, splitSheet } from './office-rules'
import type { RawField } from './types'
import { escapeRegExp, escapeText, isWellFormed } from './xml'
import type { Part } from './zip'

/** Port of OfficeCleaner.swift, OfficeInspector.swift and the Office part of ContentVerifier.swift. */
export const emptyCore = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:dcmitype="http://purl.org/dc/dcmitype/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"></cp:coreProperties>`
export const emptyApp = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties" xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes"></Properties>`

const imageExtensions = new Set(['jpg', 'jpeg', 'png', 'tif', 'tiff', 'gif', 'webp', 'heic'])
const officeExtensions = new Set(['docx', 'docm', 'xlsx', 'xlsm', 'pptx', 'pptm'])

/** Pictures of a Word, Excel or PowerPoint package. */
export const picturePaths = (parts: Part[]) =>
  parts.filter((part) => part.path.includes('/media/') && imageExtensions.has(extensionOf(part.path))).map((part) => part.path)

/** Office files inserted into the document as objects; they carry their own author and company. */
export const embeddedPackagePaths = (parts: Part[]) =>
  parts.filter((part) => part.path.includes('/embeddings/') && officeExtensions.has(extensionOf(part.path))).map((part) => part.path)

/** Videos and sounds inserted into the document (usual in presentations). */
export const recordingPaths = (parts: Part[]) => parts.filter(({ path }) => {
  const format = path.includes('/media/') ? formatOf(path) : null
  return format && format !== 'mpeg' && ['video', 'audio'].includes(kindOf(format))
}).map((part) => part.path)

/** File names of pictures that Word stores next to them (they often are full paths). */
const pictureName = /(<(?:pic:cNvPr|wp:docPr)\b[^>]*?\sname=")([^"]*(?:[\\/]|\.(?:jpe?g|png|gif|tiff?|heic|webp|bmp|svg|emf|wmf|pdf))[^"]*)(")/gi
/** Alt text that is just the path of the inserted file. */
const picturePathAlt = /(\sdescr=")((?:[A-Za-z]:\\|\\\\|\/Users\/|\/home\/|file:)[^"]*)(")/g
/** The same in the older VML pictures. */
const vmlPictureTitle = /(<v:imagedata\b[^>]*?\so:title=")([^"]+)(")/g

export function cleanWordXML(xml: string, path: string): string {
  let out = xml
    // Editing-session IDs.
    .replace(/\s+w:rsid[A-Za-z]*="[^"]*"/g, '')
    .replace(/<w:rsids>[\s\S]*?<\/w:rsids>|<w:rsids\/>/g, '')
    // Authors of comments and tracked changes (the attribute is required, so it stays empty).
    .replace(/(\s(?:w:author|w:initials|w15:author)=")[^"]*(")/g, '$1$2')
    .replace(/\s+(?:w:date|w16du:dateUtc)="[^"]*"/g, '')
    .replace(pictureName, '$1Picture$3')
    .replace(picturePathAlt, '$1$3')
    .replace(vmlPictureTitle, '$1$3')
  if (path === 'word/settings.xml') {
    out = out.replace(/<w:attachedTemplate\b[^>]*\/>/g, '').replace(/<w:docVars>[\s\S]*?<\/w:docVars>/g, '').replace(/<w1[45]:docId\b[^>]*\/>/g, '')
  }
  return out
}

/** Removes `<tag …/>` and `<tag …>…</tag>` whose start tag contains `needle`. */
function removeElements(xml: string, tag: string, needle: string): string {
  const inside = `<${tag}\\b[^>]*${escapeRegExp(needle)}[^>]*`
  return xml.replace(new RegExp(`${inside}/>`, 'g'), '').replace(new RegExp(`${inside}>[\\s\\S]*?</${tag}>`, 'g'), '')
}

/** Where a package keeps its properties. Office uses docProps/, other programs choose their own names: "_rels/.rels" tells. */
function propertyParts(parts: Part[]) {
  const out = { core: ['docProps/core.xml'], app: ['docProps/app.xml'], custom: ['docProps/custom.xml'],
    thumbnails: parts.map((part) => part.path).filter((path) => path.startsWith('docProps/thumbnail')) }
  const rels = parts.find((part) => part.path === '_rels/.rels')
  for (const link of rels ? linksOf(decodeText(rels.data)) : []) {
    if (link.isExternal) continue
    const path = resolve(link.target, '_rels/.rels')
    if (link.type.endsWith('/core-properties')) out.core.push(path)
    if (/\/extended-?properties$/i.test(link.type)) out.app.push(path)
    if (/\/custom-?properties$/i.test(link.type)) out.custom.push(path)
    if (link.type.endsWith('/thumbnail')) out.thumbnails.push(path)
  }
  return out
}

export function cleanOffice(input: Part[], keepCreated: boolean): Part[] {
  const properties = propertyParts(input)
  // The thumbnail is a picture of the first page as it looked when the file was last saved.
  const personal = input.map((part) => part.path).filter((path) => isRemoved(path))
  return removeParts([...personal, ...properties.thumbnails, ...properties.custom, 'word/people.xml'], input).map((part) => {
    const { path } = part
    let data = part.data
    if (properties.core.includes(path)) {
      const created = keepCreated ? /<dcterms:created\b[^>]*>[^<]*<\/dcterms:created>/.exec(decodeText(data))?.[0] ?? '' : ''
      data = encodeText(emptyCore.replace('></cp:coreProperties>', () => `>${created}</cp:coreProperties>`))
    } else if (properties.app.includes(path)) data = encodeText(emptyApp)
    else if (path.startsWith('word/') && path.endsWith('.xml')) data = encodeText(cleanWordXML(decodeText(data), path))
    else if (path === 'word/_rels/settings.xml.rels') data = encodeText(removeElements(decodeText(data), 'Relationship', 'attachedTemplate'))
    return cleanPart(data === part.data ? part : { path, data })
  })
}

// MARK: Reading

const unescape = (text: string) => text.replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&quot;', '"').replaceAll('&apos;', "'").replaceAll('&amp;', '&')
const element = (xml: string, tag: string) => unescape(new RegExp(`<${tag}(?:\\s[^>]*)?>([\\s\\S]*?)</${tag}>`).exec(xml)?.[1] ?? '').trim()
const attributes = (xml: string, name: string) =>
  [...xml.matchAll(new RegExp(`\\s${name}="([^"]+)"`, 'g'))].map((match) => unescape(match[1]!))
const sorted = (values: Iterable<string>) => [...new Set(values)].sort()

const coreFields = [['dc:creator', 'Creator'], ['cp:lastModifiedBy', 'LastModifiedBy'], ['dcterms:created', 'CreateDate'],
  ['dcterms:modified', 'ModifyDate'], ['cp:lastPrinted', 'LastPrinted'], ['cp:revision', 'RevisionNumber'], ['dc:title', 'Title'],
  ['dc:subject', 'Subject'], ['dc:description', 'Description'], ['cp:keywords', 'Keywords'], ['cp:category', 'Category'],
  ['cp:contentStatus', 'ContentStatus']] as const
const appFields = [['Application', 'Application'], ['AppVersion', 'AppVersion'], ['Company', 'Company'], ['Manager', 'Manager'],
  ['Template', 'Template'], ['TotalTime', 'TotalEditTime'], ['HyperlinkBase', 'HyperlinkBase']] as const

/** Metadata that exiftool does not report: authors of comments and changes, session IDs, people, template path. */
export function inspectOffice(parts: Part[], label: string): RawField[] {
  const out: RawField[] = []
  const add = (group: string, name: string, value: string) => { if (value) out.push({ source: 'office', group: label + group, name, value }) }
  // Only parts of Word files: the cells of a big sheet must not become one more copy in memory.
  const texts = new Map(parts.filter((part) => /^word\/.*\.(xml|rels)$/.test(part.path)).map((part) => [part.path, decodeText(part.data)]))
  const properties = propertyParts(parts)
  const first = (paths: string[]) => { const part = parts.find(({ path }) => paths.includes(path)); return part ? decodeText(part.data) : '' }
  const core = first(properties.core)
  for (const [tag, name] of coreFields) add('-Core', name, element(core, tag))
  const app = first(properties.app)
  for (const [tag, name] of appFields) add('-App', name, element(app, tag))
  for (const match of first(properties.custom).matchAll(/<property\b[^>]*\bname="([^"]*)"[^>]*>([\s\S]*?)<\/property>/g)) {
    add('-Custom', unescape(match[1]!), unescape(match[2]!.replace(/<[^>]+>/g, '')).trim())
  }
  const commentAuthors: string[] = []
  const revisionAuthors: string[] = []
  const pictureNames: string[] = []
  let revisionDates = 0
  let sessions = 0
  for (const [path, xml] of texts) {
    if (!path.startsWith('word/')) continue
    if (path.startsWith('word/comments')) commentAuthors.push(...attributes(xml, 'w:author'), ...attributes(xml, 'w:initials'))
    else {
      revisionAuthors.push(...attributes(xml, 'w:author'))
      revisionDates += xml.match(/\bw:date="/g)?.length ?? 0
      sessions += xml.match(/\bw:rsid[A-Za-z]*="/g)?.length ?? 0
    }
    if (path === 'word/settings.xml') sessions += xml.match(/<w:rsid /g)?.length ?? 0
    if (path.endsWith('.xml')) {
      for (const pattern of [pictureName, picturePathAlt, vmlPictureTitle]) pictureNames.push(...[...xml.matchAll(pattern)].map((m) => unescape(m[2]!)))
    }
  }
  add('', 'CommentAuthors', sorted(commentAuthors).join(', '))
  add('', 'RevisionAuthors', sorted(revisionAuthors).join(', '))
  if (revisionDates) add('', 'RevisionDates', String(revisionDates))
  if (sessions) add('', 'EditSessionIDs', `${sessions} rsid`)
  const people = texts.get('word/people.xml') ?? ''
  add('', 'People', sorted([...attributes(people, 'w15:author'), ...attributes(people, 'w:author'), ...attributes(people, 'w15:userId')]).join(', '))
  const names = sorted(pictureNames)
  add('', 'PictureFileNames', names.slice(0, 10).join('; ') + (names.length > 10 ? `; +${names.length - 10}` : ''))
  for (const target of sorted(attributes(texts.get('word/_rels/settings.xml.rels') ?? '', 'Target'))) add('', 'TemplatePath', target)
  for (const { name, value } of officeFields(parts)) add('', name, value)
  return out
}

/** Text of the document, headers, footers and notes; null when the package or any of its XML parts is broken. */
function docxText(parts: Part[]): string | null {
  if (!parts.some((part) => part.path === 'word/document.xml')) return null
  let text = ''
  for (const part of parts) {
    if (!/\.(xml|rels)$/.test(part.path)) continue
    const xml = decodeText(part.data)
    if (!isWellFormed(xml)) return null
    if (/^word\/(document\.xml$|header|footer|footnotes|endnotes)/.test(part.path)) {
      for (const match of xml.matchAll(/<w:t(?:\s[^>]*)?>([^<]*)<\/w:t>/g)) text += match[1]
    }
  }
  return text
}

/** Properties, links and inserted files are not the content that a person sees in the cells and on the slides. */
const isContent = ({ path }: Part) => /^(?:xl|ppt)\//.test(path) && !path.endsWith('.rels') && !path.includes('/media/') && !path.includes('/embeddings/')
const isXML = ({ path }: Part) => /\.(?:xml|rels)$/.test(path)
const outside = (part: Part) => { const { head, tail } = splitSheet(part); return tail.length ? concat([head, tail]) : head }

/** Can the document be read at all: the main part is there and every part that may be changed is well-formed. */
export function isReadable(parts: Part[], format: Format): boolean {
  if (format === 'docx') return docxText(parts) !== null
  const main = format === 'xlsx' ? 'xl/workbook' : 'ppt/presentation'
  return parts.some((part) => part.path.startsWith(main))
    && parts.every((part) => !isXML(part) || (isContent(part) && !isTouched(part.path)) || isWellFormed(decodeText(outside(part))))
}

/**
 * What went wrong while cleaning, in words for the technical details; null when all is well. Parts that cleaning never
 * touches, and all cells of the sheets, must be the same bytes; the others keep every element and every word.
 */
export function damage(before: Part[], after: Part[], format: Format): string | null {
  if (!isReadable(after, format)) return 'the result is not a well-formed document'
  const known = brokenLinks(before)
  const broken = [...brokenLinks(after)].filter((link) => !known.has(link))
  if (broken.length) return `links inside the document lead nowhere:\n${broken.join('\n')}`
  if (format === 'docx') return docxText(before) === docxText(after) ? null : 'DOCX text differs'
  const kept = (parts: Part[]) => parts.filter((part) => isContent(part) && !isRemoved(part.path))
  const old = kept(before)
  const now = new Map(kept(after).map((part) => [part.path, part]))
  if (old.length !== now.size) return 'number of parts differs'
  for (const part of old) {
    const other = now.get(part.path)
    if (!other) return `${part.path} is missing`
    if (!isTouched(part.path)) {
      if (!equalBytes(part.data, other.data)) return `${part.path} differs`
      continue
    }
    if (!equalBytes(splitSheet(part).cells, splitSheet(other).cells)) return `${part.path}: cells differ`
    const [a, b] = [decodeText(outside(part)), decodeText(outside(other))]
    const cleaned = (from: Part, text: string) => { const out = cleanedText(from); return out ? out.head + out.tail : text }
    if (cleaned(part, a) !== cleaned(other, b)) return `${part.path} differs`
    if (part.path.startsWith('xl/workbook')) {
      // Whole elements are removed here, so the lists of sheets and names are compared as they are.
      const lists = (xml: string) => ['sheets', 'definedNames'].map((tag) => new RegExp(`<(?:\\w+:)?${tag}\\b[\\s\\S]*?</(?:\\w+:)?${tag}>`).exec(xml)?.[0] ?? '').join()
      if (lists(a) !== lists(b)) return `${part.path}: list of sheets differs`
      continue
    }
    if (a.split('<').length !== b.split('<').length) return `${part.path}: elements differ`
    // The text of a note begins with the name of its author, which is replaced.
    if (!a.includes('commentList') && a.replace(/<[^>]*>/g, '') !== b.replace(/<[^>]*>/g, '')) return `${part.path}: text differs`
  }
  return null
}

// MARK: Editing single fields

const coreElements: Record<string, string> = Object.fromEntries(coreFields.map(([tag, name]) => [name.toLowerCase(), tag]))
const appElements: Record<string, string> = Object.fromEntries(appFields.map(([tag, name]) => [name.toLowerCase(), tag]))
const wordFields = new Set(['CommentAuthors', 'RevisionAuthors', 'RevisionDates', 'EditSessionIDs', 'People', 'TemplatePath',
  'LinkedFiles', 'Printer', 'SensitivityLabel', 'SharePointProperties'])
export const canDeleteOfficeField = (name: string, format: Format) => (format === 'docx' ? wordFields : ruleFields).has(name)

export function officeElement(field: { group: string; name: string }): { part: string; element: string } | null {
  const name = field.name.toLowerCase()
  const app = appElements[name]
  if ((field.group.endsWith('-App') || field.group === 'XML') && app) return { part: 'docProps/app.xml', element: app }
  const core = coreElements[name]
  if ((field.group.endsWith('-Core') || field.group.startsWith('XMP')) && core) return { part: 'docProps/core.xml', element: core }
  return null
}

const escapeValue = (value: string) => escapeText(value).replaceAll('"', '&quot;')

/** Returns null when this field cannot be changed. `value` undefined deletes it. */
export function editOffice(parts: Part[], field: { group: string; name: string }, value?: string): Part[] | null {
  const update = (test: (path: string) => boolean, change: (xml: string) => string) =>
    parts.map((part) => (test(part.path) ? { path: part.path, data: encodeText(change(decodeText(part.data))) } : part))
  const properties = propertyParts(parts)
  if (field.group.endsWith('-Custom')) {
    const name = escapeRegExp(escapeValue(field.name))
    return update((path) => properties.custom.includes(path), (xml) => value === undefined
      ? xml.replace(new RegExp(`<property\\b[^>]*\\bname="${name}"[^>]*>[\\s\\S]*?</property>`, 'g'), '')
      : xml.replace(new RegExp(`(<property\\b[^>]*\\bname="${name}"[^>]*>\\s*<vt:[a-z0-9]+>)[^<]*(</vt:)`, 'g'),
        (_, before: string, after: string) => before + escapeValue(value) + after))
  }
  const target = officeElement(field)
  if (target) {
    const tag = target.element
    return update((path) => (target.part === 'docProps/app.xml' ? properties.app : properties.core).includes(path), (xml) => value === undefined
      ? xml.replace(new RegExp(`<${tag}\\b[^>]*>[\\s\\S]*?</${tag}>|<${tag}\\b[^>]*/>`, 'g'), '')
      : xml.replace(new RegExp(`(<${tag}\\b[^>]*>)[\\s\\S]*?(</${tag}>)`, 'g'), (_, before: string, after: string) => before + escapeValue(value) + after))
  }
  if (value !== undefined || !(wordFields.has(field.name) || ruleFields.has(field.name))) return null
  parts = removeParts(parts.map((part) => part.path).filter((path) => isRemoved(path, field.name)), parts).map((part) => cleanPart(part, field.name))
  const isWord = (path: string) => path.startsWith('word/') && path.endsWith('.xml')
  switch (field.name) {
    case 'CommentAuthors': case 'RevisionAuthors':
      return update(isWord, (xml) => xml.replace(/(\s(?:w:author|w:initials)=")[^"]*(")/g, '$1$2'))
    case 'RevisionDates':
      return update(isWord, (xml) => xml.replace(/\s+(?:w:date|w16du:dateUtc)="[^"]*"/g, ''))
    case 'EditSessionIDs':
      return update(isWord, (xml) => xml.replace(/\s+w:rsid[A-Za-z]*="[^"]*"/g, '').replace(/<w:rsids>[\s\S]*?<\/w:rsids>/g, ''))
    case 'People':
      return update(isWord, (xml) => xml.replace(/(\s(?:w15:author|w15:userId)=")[^"]*(")/g, '$1$2'))
    case 'TemplatePath':
      return update((path) => isWord(path) || path === 'word/_rels/settings.xml.rels', (xml) =>
        xml.replace(/<w:attachedTemplate\b[^>]*\/>/g, '').replace(/<Relationship\b[^>]*attachedTemplate[^>]*\/>/g, ''))
    default:
      return parts
  }
}
