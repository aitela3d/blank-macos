import { concat, decodeText, encodeText, indexOf } from './bytes'
import { splitSheet } from './office-rules'
import type { Part } from './zip'

/**
 * Port of OfficeLinks.swift: links between the parts of an Office package (".rels" files and "[Content_Types].xml").
 * Word, Excel and PowerPoint refuse to open a file where a link leads nowhere.
 */
interface Link { id: string; type: string; target: string; isExternal: boolean; xml: string }

const contentTypes = '[Content_Types].xml'
const overrides = /<(?:\w+:)?Override\b[^>]*?(?:\/>|>\s*<\/(?:\w+:)?Override>)/g
const unescape = (text: string) => text.replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&quot;', '"').replaceAll('&apos;', "'").replaceAll('&amp;', '&')
const attribute = (name: string, element: string) => unescape(new RegExp(`\\s${name}="([^"]*)"`).exec(element)?.[1] ?? '')

export const linksOf = (xml: string): Link[] => (xml.match(/<(?:\w+:)?Relationship\b[^>]*?(?:\/>|>\s*<\/(?:\w+:)?Relationship>)/g) ?? []).map((element) => ({
  id: attribute('Id', element), type: attribute('Type', element), target: attribute('Target', element),
  isExternal: attribute('TargetMode', element) === 'External', xml: element,
}))

/** Full path of a link's target: "xl/worksheets/_rels/sheet1.xml.rels" + "../media/a.png" → "xl/media/a.png". */
export function resolve(target: string, relsPath: string): string {
  let path = target.split('#')[0]!
  try { path = decodeURIComponent(path) } catch { /* taken as it is */ }
  const folders = path.startsWith('/') ? [] : relsPath.split('/').slice(0, -2)
  for (const piece of path.split('/')) {
    if (piece === '..') folders.pop()
    else if (piece !== '' && piece !== '.') folders.push(piece)
  }
  return folders.join('/')
}

const relsPathOf = (path: string) => path.replace(/([^/]+)$/, '_rels/$1.rels')

/** Removes parts together with everything that points to them. */
export function removeParts(paths: string[], parts: Part[]): Part[] {
  if (paths.length === 0) return parts
  const gone = new Set(paths.map((path) => path.toLowerCase()))
  const theirLinks = new Set(paths.map((path) => relsPathOf(path).toLowerCase()))
  return parts.filter(({ path }) => !gone.has(path.toLowerCase()) && !theirLinks.has(path.toLowerCase())).map((part) => {
    if (!part.path.endsWith('.rels') && part.path !== contentTypes) return part
    const xml = decodeText(part.data)
    let out = xml
    if (part.path === contentTypes) {
      for (const element of xml.match(overrides) ?? []) if (gone.has(resolve(attribute('PartName', element), '').toLowerCase())) out = out.replace(element, () => '')
    } else {
      for (const link of linksOf(xml)) if (!link.isExternal && gone.has(resolve(link.target, part.path).toLowerCase())) out = out.replace(link.xml, () => '')
    }
    return out === xml ? part : { path: part.path, data: encodeText(out) }
  })
}

/** Everything that points to nothing, in words for the technical details. Empty for a healthy package. */
export function brokenLinks(parts: Part[]): Set<string> {
  const paths = new Set(parts.map((part) => part.path.toLowerCase()))
  const out = new Set<string>()
  const ids = new Map<string, Set<string>>()
  for (const part of parts) {
    if (!part.path.endsWith('.rels')) continue
    const links = linksOf(decodeText(part.data))
    ids.set(part.path.toLowerCase(), new Set(links.map((link) => link.id)))
    for (const link of links) {
      if (!link.isExternal && !link.target.startsWith('#') && !paths.has(resolve(link.target, part.path).toLowerCase())) out.add(`${part.path} → ${link.target}`)
    }
  }
  const types = parts.find((part) => part.path === contentTypes)
  if (types) {
    const xml = decodeText(types.data)
    const named = new Set((xml.match(overrides) ?? []).map((element) => resolve(attribute('PartName', element), '').toLowerCase()))
    for (const path of named) if (!paths.has(path)) out.add(`${contentTypes} → ${path}`)
    const extensions = new Set((xml.match(/<(?:\w+:)?Default\b[^>]*>/g) ?? []).map((element) => attribute('Extension', element).toLowerCase()))
    for (const { path } of parts) {
      if (path !== contentTypes && !named.has(path.toLowerCase()) && !extensions.has(path.split('.').at(-1)!.toLowerCase())) out.add(`${path}: no content type`)
    }
  }
  for (const part of parts) {
    if (!part.path.endsWith('.xml') || part.path === contentTypes) continue
    const { head, tail } = splitSheet(part)
    const data = tail.length ? concat([head, tail]) : head
    if (indexOf(data, '/relationships"') < 0) continue
    const xml = decodeText(data)
    const known = ids.get(relsPathOf(part.path).toLowerCase())
    for (const prefix of new Set([...xml.matchAll(/xmlns:(\w+)="[^"]*officeDocument[^"]*\/relationships"/g)].map((match) => match[1]!))) {
      for (const [, id] of xml.matchAll(new RegExp(`\\s${prefix}:\\w+="([^"]+)"`, 'g'))) if (!known?.has(id!)) out.add(`${part.path}: ${id}`)
    }
  }
  return out
}
