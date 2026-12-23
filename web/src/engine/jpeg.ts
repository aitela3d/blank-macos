import { indexOf, startsWith } from './bytes'

/** Port of JPEGMetadata.swift: metadata segments inside JPEG data, blanked with the same byte length. */
const u16 = (data: Uint8Array, at: number) => (data[at]! << 8) | data[at + 1]!

export const isJPEG = (data: Uint8Array, at = 0) => data[at] === 0xff && data[at + 1] === 0xd8 && data[at + 2] === 0xff

const describesGainMap = (payload: Uint8Array) => indexOf(payload, 'hdrgm:') >= 0 || indexOf(payload, 'HDRGainMap') >= 0

/** EXIF, XMP, IPTC, comments, C2PA and unknown application data. Kept: JFIF, colour profile, Adobe, gain map description. */
function isMetadata(marker: number, payload: Uint8Array): boolean {
  if (marker === 0xfe) return true
  if (marker === 0xe0 || marker === 0xee) return false
  if (marker === 0xe1) return !describesGainMap(payload)
  if (marker === 0xe2) return !startsWith(payload, 'ICC_PROFILE\0') && !startsWith(payload, 'MPF\0') && !startsWith(payload, 'urn:iso:std:iso:ts:21496')
  return marker >= 0xe3 && marker <= 0xef
}

interface Segment { marker: number; start: number; end: number }

/** Segments before the picture data of the JPEG that starts at `start` (payload ranges). */
export function segments(data: Uint8Array, start: number): Segment[] {
  const out: Segment[] = []
  if (start + 4 > data.length || data[start] !== 0xff || data[start + 1] !== 0xd8) return out
  let i = start + 2
  while (i + 4 <= data.length && data[i] === 0xff) {
    const marker = data[i + 1]!
    if (marker === 0xff) { i++; continue }
    if (marker === 0xda || marker === 0xd9 || marker === 0x01 || (marker >= 0xd0 && marker <= 0xd8)) break
    const length = u16(data, i + 2)
    const end = i + 2 + length
    if (length < 2 || end > data.length) break
    out.push({ marker, start: i + 4, end })
    i = end
  }
  return out
}

/** Width and height from the header of a JPEG, without opening the picture. */
export function jpegSize(data: Uint8Array): { width: number; height: number } | null {
  const frame = segments(data, 0).find(({ marker, start, end }) => marker >= 0xc0 && marker <= 0xcf && ![0xc4, 0xc8, 0xcc].includes(marker) && end - start >= 5)
  return frame ? { width: u16(data, frame.start + 3), height: u16(data, frame.start + 1) } : null
}

/** Blanks metadata of the JPEG at `start`; returns the number of blanked segments. */
export function blankJPEG(data: Uint8Array, start = 0): number {
  let count = 0
  for (const { marker, start: from, end } of segments(data, start)) {
    const payload = data.subarray(from, end)
    if (isMetadata(marker, payload) && payload.some((byte) => byte !== 0)) { payload.fill(0); count++ }
  }
  return count
}

/** Index just after the end marker of the JPEG that starts at `start`; -1 when it is cut off. */
export function endOfJPEG(data: Uint8Array, start = 0): number {
  if (start + 4 > data.length || data[start] !== 0xff || data[start + 1] !== 0xd8) return -1
  let i = start + 2
  while (i + 1 < data.length) {
    if (data[i] !== 0xff) return -1
    const marker = data[i + 1]!
    if (marker === 0xff) { i++; continue }
    if (marker === 0xd9) return i + 2
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) { i += 2; continue }
    if (i + 4 > data.length) return -1
    i += 2 + Math.max(2, u16(data, i + 2))
    if (marker !== 0xda) continue
    // Picture data: runs until a marker that is not a restart marker or a stuffed zero.
    for (i = data.indexOf(0xff, i); i >= 0 && i + 1 < data.length; i = data.indexOf(0xff, i + 1)) {
      const next = data[i + 1]!
      if (next !== 0 && next !== 0xff && !(next >= 0xd0 && next <= 0xd7)) break
    }
    if (i < 0) return -1
  }
  return -1
}

/** Further JPEG pictures stored after the photo. */
function picturesAfter(data: Uint8Array, from: number): { start: number; end: number }[] {
  const out: { start: number; end: number }[] = []
  for (let i = data.indexOf(0xff, from); i >= 0 && i + 2 < data.length;) {
    const end = isJPEG(data, i) ? endOfJPEG(data, i) : -1
    if (end > 0) out.push({ start: i, end })
    i = data.indexOf(0xff, end > 0 ? end : i + 1)
  }
  return out
}

/** The photo carries a second picture with the brightness of its highlights (HDR). */
export function hasGainMap(data: Uint8Array): boolean {
  const end = endOfJPEG(data)
  if (end < 0 || end >= data.length) return false
  return picturesAfter(data, end).some((picture) => segments(data, picture.start).some(({ marker, start, end: stop }) => {
    const payload = data.subarray(start, stop)
    return (marker === 0xe1 && describesGainMap(payload)) || (marker === 0xe2 && startsWith(payload, 'urn:iso:std:iso:ts:21496'))
  }))
}

/** After the photo keeps only further pictures (the gain map), without their metadata. Pictures do not move. */
export function cleanTrailer(data: Uint8Array): Uint8Array {
  const photoEnd = endOfJPEG(data)
  if (photoEnd < 0 || photoEnd >= data.length) return data
  let end = photoEnd
  for (const picture of picturesAfter(data, photoEnd)) {
    data.fill(0, end, picture.start)
    blankJPEG(data, picture.start)
    end = picture.end
  }
  return data.subarray(0, end)
}

/**
 * Older iPhone photos keep the brightness of the gain map in two numbers of Apple's maker note. exiftool can only
 * copy a maker note, so this makes a tiny JPEG that holds just these two numbers (port of GainMap.swift).
 */
export function appleNoteDonor(headroom: number, gain: number): Uint8Array | null {
  if (![headroom, gain].every((n) => Number.isFinite(n) && Math.abs(n) < 2000)) return null
  const be16 = (v: number) => [(v >> 8) & 255, v & 255]
  const be32 = (v: number) => [(v >>> 24) & 255, (v >>> 16) & 255, (v >>> 8) & 255, v & 255]
  const text = (s: string) => Array.from(s, (c) => c.charCodeAt(0))
  const rational = (v: number) => [...be32(Math.round(v * 1_000_000) | 0), ...be32(1_000_000)]
  const header = [...text('Apple iOS\0'), 0, 1, ...text('MM')]
  const dataStart = header.length + 2 + 24 + 4
  const note = [...header, ...be16(2), ...be16(33), ...be16(10), ...be32(1), ...be32(dataStart),
    ...be16(48), ...be16(10), ...be32(1), ...be32(dataStart + 8), ...be32(0), ...rational(headroom), ...rational(gain)]
  const tiff = [...text('MM'), 0, 0x2a, ...be32(8), ...be16(1), ...be16(0x8769), ...be16(4), ...be32(1), ...be32(26), ...be32(0),
    ...be16(1), ...be16(0x927c), ...be16(7), ...be32(note.length), ...be32(44), ...be32(0), ...note]
  const exif = [...text('Exif\0\0'), ...tiff]
  const zeros = (n: number) => new Array<number>(n).fill(0)
  return Uint8Array.from([0xff, 0xd8, 0xff, 0xe1, ...be16(exif.length + 2), ...exif,
    0xff, 0xdb, 0, 0x43, 0, ...new Array<number>(64).fill(1),
    0xff, 0xc0, 0, 0x0b, 8, 0, 1, 0, 1, 1, 1, 0x11, 0,
    0xff, 0xc4, 0, 0x14, 0, 1, ...zeros(15), 0, 0xff, 0xc4, 0, 0x14, 0x10, 1, ...zeros(15), 0,
    0xff, 0xda, 0, 8, 1, 1, 0, 0, 0x3f, 0, 0x7f, 0xff, 0xd9])
}
