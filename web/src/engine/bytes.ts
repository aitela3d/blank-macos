/** Small helpers for binary data. */
export const encodeText = (text: string) => new TextEncoder().encode(text)
/** Decodes UTF-8 and keeps a byte order mark; null when the bytes are not valid UTF-8. */
export function decodeStrict(data: Uint8Array): string | null {
  try { return new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(data) } catch { return null }
}
export const decodeText = (data: Uint8Array) => new TextDecoder('utf-8', { ignoreBOM: true }).decode(data)

/** One character per byte: lets regular expressions work on binary files; offsets are byte offsets. */
export function latin1(data: Uint8Array): string {
  let out = ''
  for (let i = 0; i < data.length; i += 0x8000) out += String.fromCharCode(...data.subarray(i, i + 0x8000))
  return out
}

export function indexOf(data: Uint8Array, needle: Uint8Array | string, from = 0, end = data.length): number {
  const bytes = typeof needle === 'string' ? Uint8Array.from(needle, (c) => c.charCodeAt(0)) : needle
  const first = bytes[0]
  if (first === undefined) return -1
  const last = end - bytes.length
  for (let i = data.indexOf(first, from); i >= 0 && i <= last; i = data.indexOf(first, i + 1)) {
    let j = 1
    while (j < bytes.length && data[i + j] === bytes[j]) j++
    if (j === bytes.length) return i
  }
  return -1
}

export const startsWith = (data: Uint8Array, prefix: string, at = 0) => {
  if (at + prefix.length > data.length) return false
  for (let i = 0; i < prefix.length; i++) if (data[at + i] !== prefix.charCodeAt(i)) return false
  return true
}

export function concat(parts: Uint8Array[]): Uint8Array<ArrayBuffer> {
  const out = new Uint8Array(parts.reduce((sum, part) => sum + part.length, 0))
  let at = 0
  for (const part of parts) { out.set(part, at); at += part.length }
  return out
}

export function equalBytes(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false
  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false
  return true
}

export async function sha256(data: Uint8Array | string): Promise<string> {
  const bytes = typeof data === 'string' ? encodeText(data) : data
  const digest = await crypto.subtle.digest('SHA-256', bytes as BufferSource)
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, '0')).join('')
}

export function toBase64(data: Uint8Array): string {
  let binary = ''
  for (let i = 0; i < data.length; i += 0x8000) binary += String.fromCharCode(...data.subarray(i, i + 0x8000))
  return btoa(binary)
}

export function fromBase64(text: string): Uint8Array<ArrayBuffer> | null {
  try { return Uint8Array.from(atob(text), (c) => c.charCodeAt(0)) } catch { return null }
}
