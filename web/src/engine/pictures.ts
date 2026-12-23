import { concat, latin1, sha256 } from './bytes'
import type { ExifTool } from './exiftool'
import type { Format } from './formats'

/** Checks that the picture itself did not change. */
export interface PictureHash { hash: string | null; width: number; height: number }

/** Hash of the picture data (without metadata). */
export async function pictureHash(exiftool: ExifTool, content: Uint8Array, extension: string, format: Format): Promise<string | null> {
  if (format === 'gif') return gifHash(content)
  const path = exiftool.put(content, extension)
  try {
    const { out } = await exiftool.run(['-s3', '-api', 'ImageHashType=SHA256', '-ImageDataHash', path])
    const hash = out.trim()
    return hash ? hash : await stripHash(exiftool, path, content)
  } finally {
    exiftool.remove(path)
  }
}

/** Formats without a hash in exiftool (ORF): the raw picture strips listed in the file's directory. */
async function stripHash(exiftool: ExifTool, path: string, content: Uint8Array): Promise<string | null> {
  const list = async (tag: string) => (await exiftool.run(['-b', '-n', `-IFD0:${tag}`, path])).out.trim().split(/\s+/).map(Number)
  const offsets = await list('StripOffsets')
  const sizes = await list('StripByteCounts')
  if (offsets.length !== sizes.length || !offsets.every((n) => n > 0) || !sizes.every((n) => n > 0)) return null
  const parts = offsets.map((offset, i) => content.subarray(offset, offset + sizes[i]!))
  if (parts.some((part, i) => part.length !== sizes[i])) return null
  return sha256(concat(parts))
}

/** Everything of a GIF that is shown: sizes, colours, frames, timing and looping. */
export async function gifHash(data: Uint8Array): Promise<string | null> {
  if (!latin1(data.subarray(0, 6)).startsWith('GIF8') || data.length < 13) return null
  const parts: Uint8Array[] = []
  const table = (flags: number) => (flags & 0x80 ? 3 * 2 ** ((flags & 7) + 1) : 0)
  let at = 13 + table(data[10]!)
  parts.push(data.subarray(6, at))
  const skipBlocks = (from: number) => { let i = from; while (i < data.length && data[i] !== 0) i += data[i]! + 1; return i + 1 }
  while (at < data.length) {
    const kind = data[at]
    if (kind === 0x3b) return sha256(concat(parts))
    if (kind === 0x2c) {
      const end = skipBlocks(at + 10 + table(data[at + 9]!) + 1)
      parts.push(data.subarray(at, end))
      at = end
    } else if (kind === 0x21) {
      const end = skipBlocks(at + 2)
      const isLoop = data[at + 1] === 0xff && ['NETSCAPE2.0', 'ANIMEXTS1.0'].includes(latin1(data.subarray(at + 3, at + 14)))
      if (data[at + 1] === 0xf9 || data[at + 1] === 0x01 || isLoop) parts.push(data.subarray(at, end))
      at = end
    } else return null
  }
  return null
}

/** Size of the picture as the browser decodes it; null when this browser cannot open the format. */
export async function decodedSize(content: Uint8Array | Blob, type: string): Promise<{ width: number; height: number } | null> {
  try {
    const bitmap = await createImageBitmap(content instanceof Blob ? content : new Blob([content as BlobPart], { type }))
    const size = { width: bitmap.width, height: bitmap.height }
    bitmap.close()
    return size
  } catch { return null }
}

/** The EXIF or XMP of a JPEG contains coordinates. */
export function hasLocation(jpeg: Uint8Array): boolean {
  const head = jpeg.subarray(0, 400_000)
  const text = latin1(head)
  if (/GPSLatitude/.test(text)) return true
  const at = text.indexOf('Exif\0\0')
  if (at < 0) return false
  const tiff = at + 6
  const view = new DataView(head.buffer, head.byteOffset, head.byteLength)
  try {
    const little = text.startsWith('II', tiff)
    const ifd = tiff + view.getUint32(tiff + 4, little)
    for (let i = 0, count = view.getUint16(ifd, little); i < count; i++) {
      const entry = ifd + 2 + i * 12
      if (view.getUint16(entry, little) !== 0x8825) continue
      const gps = tiff + view.getUint32(entry + 8, little)
      for (let j = 0, tags = view.getUint16(gps, little); j < tags; j++) if (view.getUint16(gps + 2 + j * 12, little) === 2) return true
    }
  } catch { /* damaged EXIF: no usable location */ }
  return false
}
