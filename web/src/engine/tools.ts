import manifest from '../generated/tools.json'
import { concat, sha256 } from './bytes'

/**
 * exiftool and ffmpeg are downloaded once from the app's own address and kept in a cache of their own
 * (not in the service worker's precache, so the app itself opens at once).
 */
export type ToolName = keyof typeof manifest
export const CACHE = 'blank-tools'
export type DownloadProgress = (tool: ToolName, loaded: number, total: number) => void

const base = import.meta.env.BASE_URL
const urlOf = (name: ToolName) => new URL(`${base}tools/${manifest[name].file}`, self.location.origin).href

export async function loadTool(name: ToolName, onProgress?: DownloadProgress): Promise<Uint8Array<ArrayBuffer>> {
  const { packed: total, size, sha256: expected } = manifest[name]
  const url = urlOf(name)
  const cache = await openCache()
  const saved = await cache?.match(url)
  if (saved) {
    const data = await unpack(await saved.arrayBuffer()).catch(() => null)
    if (data?.length === size) return data
    await cache?.delete(url)
  }
  const response = await fetch(url)
  if (!response.ok || !response.body) throw new Error(`download failed: ${response.status}`)
  const chunks: Uint8Array[] = []
  let loaded = 0
  const reader = response.body.getReader()
  for (let part = await reader.read(); !part.done; part = await reader.read()) {
    chunks.push(part.value)
    loaded += part.value.length
    onProgress?.(name, loaded, total)
  }
  const packed = concat(chunks)
  const data = await unpack(packed.buffer)
  if (data.length !== size || (await sha256(data)) !== expected) throw new Error('downloaded file is damaged')
  // A full disk or private browsing only means that it will be downloaded again next time.
  await cache?.put(url, new Response(packed, { headers: { 'content-type': 'application/octet-stream' } })).catch(() => {})
  await removeOld(cache)
  return data
}

const names = Object.keys(manifest) as ToolName[]
export const toolsSize = names.reduce((sum, name) => sum + manifest[name].packed, 0)

async function missingTools(): Promise<ToolName[]> {
  const cache = await openCache()
  const missing: ToolName[] = []
  for (const name of names) if (!(await cache?.match(urlOf(name)))) missing.push(name)
  return missing
}

/** True when everything needed for work without the internet is on the phone. */
export async function toolsSaved(): Promise<boolean> { return (await missingTools()).length === 0 }

/** Downloads what is not on the phone yet; `onProgress` gets the part that is ready, 0–1. */
export async function saveTools(onProgress: (part: number) => void) {
  const missing = await missingTools()
  const total = missing.reduce((sum, name) => sum + manifest[name].packed, 0)
  let before = 0
  for (const name of missing) {
    await loadTool(name, (_name, loaded) => onProgress(Math.min(1, (before + loaded) / total)))
    before += manifest[name].packed
  }
}

async function openCache(): Promise<Cache | null> {
  try { return await caches.open(CACHE) } catch { return null }
}

async function removeOld(cache: Cache | null) {
  const current = new Set(names.map(urlOf))
  for (const request of (await cache?.keys()) ?? []) if (!current.has(request.url)) await cache?.delete(request)
}

/** Some servers unpack .gz-like files themselves: data that is not gzip any more is returned as is. */
async function unpack(packed: ArrayBuffer): Promise<Uint8Array<ArrayBuffer>> {
  const bytes = new Uint8Array(packed)
  if (bytes[0] !== 0x1f || bytes[1] !== 0x8b) return bytes
  const stream = new Blob([packed]).stream().pipeThrough(new DecompressionStream('gzip'))
  return new Uint8Array(await new Response(stream).arrayBuffer())
}
