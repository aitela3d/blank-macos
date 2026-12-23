import { concat, latin1 } from './bytes'

/** Port of PNGChunkFilter.swift: keeps only the chunks needed to show the picture; pixel data is copied as is. */
const essential = new Set(['IHDR', 'PLTE', 'IDAT', 'IEND', 'tRNS', 'gAMA', 'cHRM', 'sRGB', 'sBIT', 'pHYs', 'cICP', 'mDCv', 'cLLi',
  'acTL', 'fcTL', 'fdAT'])
const signature = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]

export function filterPNG(data: Uint8Array, keep: { icc: boolean; exifAndXMP?: boolean }): Uint8Array {
  if (!signature.every((byte, i) => data[i] === byte)) throw new Error('not a PNG')
  const view = new DataView(data.buffer, data.byteOffset, data.byteLength)
  const parts = [data.subarray(0, 8)]
  let at = 8
  while (at + 12 <= data.length) {
    const length = view.getUint32(at)
    const total = 12 + length
    if (at + total > data.length) throw new Error('PNG is cut off')
    const type = latin1(data.subarray(at + 4, at + 8))
    let keeps = essential.has(type) || (keep.icc && type === 'iCCP')
    if (keep.exifAndXMP) {
      if (type === 'eXIf') keeps = true
      if (type === 'iTXt') keeps = latin1(data.subarray(at + 8, at + 8 + Math.min(length, 32))).startsWith('XML:com.adobe.xmp\0')
    }
    if (keeps) parts.push(data.subarray(at, at + total))
    at += total
    if (type === 'IEND') return concat(parts)
  }
  throw new Error('PNG has no end')
}
