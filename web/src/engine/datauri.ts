import { concat, encodeText, fromBase64, indexOf, latin1, toBase64 } from './bytes'

/** Pictures embedded in an SVG as base64 `data:` URIs (port of DataURIImages.swift). */
export interface EmbeddedPicture { start: number; end: number; extension: string; data: Uint8Array }

const extensions: Record<string, string> = {
  jpeg: 'jpg', jpg: 'jpg', png: 'png', webp: 'webp', gif: 'gif', tiff: 'tif', heic: 'heic', avif: 'avif',
}
const isBase64 = (c: number) => (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a) || c === 0x2b || c === 0x2f || c === 0x3d

export function findDataURIs(document: Uint8Array): EmbeddedPicture[] {
  const out: EmbeddedPicture[] = []
  const prefix = 'data:image/'
  for (let hit = indexOf(document, prefix); hit >= 0;) {
    const typeStart = hit + prefix.length
    const marker = indexOf(document, ';base64,', typeStart, Math.min(document.length, typeStart + 80))
    const type = marker < 0 ? '' : latin1(document.subarray(typeStart, marker)).split(';')[0]!.toLowerCase()
    const extension = extensions[type]
    if (!extension) { hit = indexOf(document, prefix, typeStart); continue }
    const start = marker + 8
    let end = start
    const chunks: string[] = []
    let runStart = start
    const flush = () => { if (end > runStart) chunks.push(latin1(document.subarray(runStart, end))) }
    while (end < document.length) {
      const c = document[end]!
      if (isBase64(c)) { end++; continue }
      if (c === 0x20 || c === 0x09 || c === 0x0a || c === 0x0d) { flush(); end++; runStart = end; continue }
      // Line breaks may be written as "&#10;".
      const semicolon = c === 0x26 && document[end + 1] === 0x23 ? document.subarray(end, end + 8).indexOf(0x3b) : -1
      if (semicolon < 0) break
      flush()
      end += semicolon + 1
      runStart = end
    }
    flush()
    const data = fromBase64(chunks.join(''))
    if (data && data.length > 0) out.push({ start, end, extension, data })
    hit = indexOf(document, prefix, Math.max(end, typeStart))
  }
  return out
}

export function replaceDataURIs(document: Uint8Array, pictures: EmbeddedPicture[], replacements: Map<number, Uint8Array>): Uint8Array {
  const parts: Uint8Array[] = []
  let position = 0
  pictures.forEach((picture, index) => {
    const data = replacements.get(index)
    if (!data) return
    parts.push(document.subarray(position, picture.start), encodeText(toBase64(data)))
    position = picture.end
  })
  parts.push(document.subarray(position))
  return concat(parts)
}
