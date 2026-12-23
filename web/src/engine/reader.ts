import { classify, ignoredGroups } from './classifier'
import type { ExifTool } from './exiftool'
import type { FFmpeg } from './ffmpeg'
import type { Category, Field, GPS, Metadata, RawField, ReadResult } from './types'
import { extensionOf, formatOf, kindOf, usesFFprobe, type Format } from './formats'

/** Port of MetadataReader.swift. */
export const readArguments = ['-j', '-a', '-G1', '-s', '-c', '%+.6f', '-api', 'LargeFileSupport=1']

export interface Source { name: string; content: Blob | Uint8Array }
/** Extra fields that exiftool does not report (DOCX authors, photos inside documents). */
export type Inspector = (format: Format, content: Blob | Uint8Array) => Promise<RawField[]>

export class Reader {
  constructor(private readonly tools: { exiftool(): Promise<ExifTool>; ffmpeg(): Promise<FFmpeg> }, private readonly inspect: Inspector) {}

  /** Reads many files; still pictures go to exiftool together, one bad file does not spoil the others. */
  async readAll(sources: Source[], withImageHash = false): Promise<(ReadResult & { imageHash?: string | null })[]> {
    const exiftool = await this.tools.exiftool()
    const paths = sources.map((source) => exiftool.put(source.content, extensionOf(source.name)))
    try {
      const args = [...readArguments]
      if (sources.some((source) => { const format = formatOf(source.name); return format && kindOf(format) === 'video' })) args.push('-ee')
      if (withImageHash) args.push('-api', 'ImageHashType=SHA256', '-all', '-ImageDataHash')
      const result = await exiftool.run([...args, ...paths])
      const parsed = parseJSON(result.out)
      if (parsed.size === 0 && sources.length > 1) {
        const out: ReadResult[] = []
        for (const source of sources) out.push(...await this.readAll([source], withImageHash))
        return out
      }
      const out: (ReadResult & { imageHash?: string | null })[] = []
      for (const [index, source] of sources.entries()) {
        const raw = parsed.get(paths[index]!)
        if (!raw) { out.push({ ok: false, error: result.err.trim() || 'exiftool returned no data' }); continue }
        const imageHash = raw.fields.find((field) => field.name === 'ImageDataHash')?.value ?? null
        if (withImageHash) raw.fields = raw.fields.filter((field) => field.name !== 'ImageDataHash')
        out.push({ ok: true, metadata: await this.complete(source, raw), imageHash })
      }
      return out
    } finally {
      exiftool.remove(...paths)
    }
  }

  async read(name: string, content: Blob | Uint8Array, withImageHash = false): Promise<{ metadata: Metadata; imageHash: string | null }> {
    const [result] = await this.readAll([{ name, content }], withImageHash)
    if (!result?.ok) throw new Error(result?.error ?? 'nothing read')
    return { metadata: result.metadata, imageHash: result.imageHash ?? null }
  }

  private async complete(source: Source, raw: { fields: RawField[]; warnings: string[] }): Promise<Metadata> {
    const format = formatOf(source.name)
    const fields = [...raw.fields]
    if (format) {
      if (usesFFprobe(format)) fields.push(...await this.probe(source, format))
      fields.push(...await this.inspect(format, source.content))
    }
    // Office files are read by our own code, so the advice of exiftool to install a Perl module is of no use.
    return assemble(fields, raw.warnings.filter((warning) => !warning.includes('Archive::Zip')), format !== null && kindOf(format) === 'raw')
  }

  private async probe(source: Source, format: Format): Promise<RawField[]> {
    const ffmpeg = await this.tools.ffmpeg()
    const input = ffmpeg.mount(source.content instanceof Blob ? source.content : new Blob([source.content as BlobPart]), extensionOf(source.name) || format)
    try {
      const { out } = ffmpeg.probe(['-v', 'error', '-print_format', 'json', '-show_format', '-show_streams', '-show_chapters', input.path])
      return parseProbe(out)
    } finally {
      input.unmount()
    }
  }
}

// MARK: exiftool output

const stringify = (value: unknown): string => {
  if (typeof value === 'string') return value
  if (Array.isArray(value)) return value.map(stringify).join(', ')
  if (value && typeof value === 'object') return Object.entries(value).sort(([a], [b]) => (a < b ? -1 : 1)).map(([k, v]) => `${k}: ${stringify(v)}`).join('; ')
  if (typeof value === 'boolean') return value ? 'True' : 'False'
  return String(value)
}

/**
 * Numbers are kept as exiftool wrote them: JSON.parse would turn "1e999" into Infinity and long serial numbers
 * into rounded ones, so bare numbers become strings before parsing.
 */
export function parseJSON(text: string): Map<string, { fields: RawField[]; warnings: string[] }> {
  const out = new Map<string, { fields: RawField[]; warnings: string[] }>()
  if (!text.trim()) return out
  const quoted = text.replace(/^(\s*"(?:[^"\\]|\\.)*": )(-?\d[\d.]*(?:[eE][-+]?\d+)?)(,?)$/gm, '$1"$2"$3')
  let list: Record<string, unknown>[]
  try { list = JSON.parse(quoted) as Record<string, unknown>[] } catch { return out }
  for (const object of list) {
    const fields: RawField[] = []
    const warnings: string[] = []
    for (const [key, value] of Object.entries(object)) {
      if (key === 'SourceFile') continue
      const colon = key.indexOf(':')
      const group = colon < 0 ? '' : key.slice(0, colon)
      const name = colon < 0 ? key : key.slice(colon + 1)
      if (group === 'ExifTool' && (name === 'Warning' || name === 'Error')) { warnings.push(stringify(value)); continue }
      fields.push({ source: 'exiftool', group, name, value: stringify(value) })
    }
    out.set(String(object.SourceFile), { fields, warnings })
  }
  return out
}

export function parseProbe(text: string): RawField[] {
  type Tags = Record<string, unknown>
  interface Stream { index?: number; codec_type?: string; codec_name?: string; tags?: Tags; disposition?: { attached_pic?: number } }
  let root: { format?: { tags?: Tags }; streams?: Stream[]; chapters?: { tags?: Tags }[] }
  try { root = JSON.parse(text.slice(text.indexOf('{'))) as typeof root } catch { return [] }
  const out: RawField[] = []
  const add = (group: string, name: string, value: unknown) => out.push({ source: 'ffprobe', group, name, value: stringify(value) })
  const sorted = (tags: Tags | undefined) => Object.entries(tags ?? {}).sort(([a], [b]) => (a < b ? -1 : 1))
  for (const [key, value] of sorted(root.format?.tags)) add('Container', key, value)
  for (const stream of root.streams ?? []) {
    const group = `Stream${stream.index ?? 0}`
    if (stream.codec_type === 'attachment') { add(group, 'Attachment', stream.tags?.filename ?? 'attachment'); continue }
    if (stream.disposition?.attached_pic === 1) add(group, 'CoverArt', stream.codec_name ?? 'image')
    for (const [key, value] of sorted(stream.tags)) add(group, key, value)
  }
  root.chapters?.forEach((chapter, i) => { if (chapter.tags?.title !== undefined) add(`Chapter${i + 1}`, 'ChapterTitle', chapter.tags.title) })
  return out
}

// MARK: Assembly

/** Classifies, removes repeats of the same name and value from other sources, sorts and finds the location. */
export function assemble(raw: RawField[], warnings: string[], isRaw: boolean): Metadata {
  const all: Field[] = []
  const seen = new Map<string, number>()
  const seenValues = new Set<string>()
  for (const field of raw) {
    if (ignoredGroups.has(field.group)) continue
    const value = field.value.trim()
    if (!value) continue
    const nameValue = `${field.name.toLowerCase().replaceAll('_', '')}=${value}`
    if (field.source !== 'exiftool' && seenValues.has(nameValue)) continue
    seenValues.add(nameValue)
    const key = `${field.source}:${field.group}:${field.name}`
    const index = seen.get(key) ?? 0
    seen.set(key, index + 1)
    all.push({ ...field, value, ...classify({ ...field, value }, isRaw), index })
  }
  // Composite tags are computed by exiftool, not stored in the file.
  const fields = all.filter((field) => field.group !== 'Composite').sort((a, b) => a.category - b.category || a.priority - b.priority)
  return { fields, gps: findGPS(all), warnings }
}

export function findGPS(fields: Pick<Field, 'group' | 'name' | 'value'>[]): GPS | null {
  const number = (text: string) => { const n = parseFloat(text.trim().replace(/^\+/, '')); return Number.isFinite(n) ? n : null }
  const make = (latitude: number | null, longitude: number | null): GPS | null =>
    latitude !== null && longitude !== null && Math.abs(latitude) <= 90 && Math.abs(longitude) <= 180 ? { latitude, longitude } : null
  const composite = (name: string) => { const field = fields.find((f) => f.group === 'Composite' && f.name === name); return field ? number(field.value) : null }
  const direct = make(composite('GPSLatitude'), composite('GPSLongitude'))
  if (direct) return direct
  for (const field of fields) {
    if (field.name !== 'GPSPosition' && field.name !== 'GPSCoordinates') continue
    const parts = field.value.split(',').map(number)
    const gps = parts.length >= 2 ? make(parts[0]!, parts[1]!) : null
    if (gps) return gps
  }
  for (const field of fields) {
    const name = field.name.toLowerCase()
    if (!name.includes('location') && !name.includes('iso6709')) continue
    const match = /^([+-]\d{1,2}(?:\.\d+)?)([+-]\d{1,3}(?:\.\d+)?)/.exec(field.value)
    const gps = match ? make(number(match[1]!), number(match[2]!)) : null
    if (gps) return gps
  }
  return null
}

export const categoryCount = (metadata: Metadata, category: Category) => metadata.fields.filter((field) => field.category === category).length
