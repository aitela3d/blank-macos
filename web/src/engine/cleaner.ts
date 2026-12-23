import { batchArguments, gpsArguments, imageArguments, keepFlags, leftovers, rawArguments, sweepArguments } from './args'
import { decodeText, equalBytes, latin1 } from './bytes'
import { isDate, isLocation } from './classifier'
import { findDataURIs, replaceDataURIs } from './datauri'
import { convertedName, convertPicture, planMedia, verifyMedia } from './convert'
import { isSame, targetFor, type ConvertValues, type PhotoTarget, type VideoTarget } from './convert-options'
import { discardResult, storeResult } from './disk'
import { cleanOffice, damage, editOffice, embeddedPackagePaths, inspectOffice, isReadable, picturePaths, recordingPaths } from './office'
import { brokenLinks } from './office-links'
import { officeFields } from './office-rules'
import { capability, ffmpegKey } from './editor'
import type { ExifTool } from './exiftool'
import type { FFmpeg } from './ffmpeg'
import { extensionOf, formatOf, isOffice, isQuickTime, kindOf, labelOf, mimeOf, usesFFprobe, type Format } from './formats'
import { appleNoteDonor, cleanTrailer, hasGainMap, jpegSize } from './jpeg'
import { muxerOf, removeTagsArguments, streamHashes, stripArguments, tagArguments } from './media'
import type { PDFOutcome } from './pdf'
import { pdfFields } from './pdf-fields'
import { decodedSize, pictureHash } from './pictures'
import { filterPNG } from './png'
import { parseJSON, Reader } from './reader'
import { cleanSVG } from './svg'
import { CleanError, informativeFields, msg, type Field, type FieldAction, type JobResult, type Message, type Metadata, type Preset, type RawField, type Stage, type Task, type ChangeTask, type ConvertTask } from './types'
import { isWellFormed } from './xml'
import { readZip, writeZip, type Part } from './zip'

export interface Tools { exiftool(): Promise<ExifTool>; ffmpeg(): Promise<FFmpeg> }

/** Bigger QuickTime files are changed only by ffmpeg, which writes straight to the disk. */
const MEMORY_LIMIT = 150 << 20
/** Photos and documents are processed in memory; a bigger one would make the phone close the app. */
const SIZE_LIMIT = 400 << 20
/** Word, Excel and PowerPoint files are unpacked, packed and unpacked once more for the check. */
const OFFICE_LIMIT = 120 << 20

type Bytes = Uint8Array
/** Result of one step: new content, where it is on the disk already, or a reason to leave the file alone. */
type Outcome = { content: Bytes | StoredFile; notes?: Message[]; remaining?: Metadata } | { unchanged: Message } | { skip: Message }
interface Examined { content: Bytes; metadata: Metadata; hash: string | null }
interface StoredFile { file: File; diskId: string | null }

/**
 * The per-file pipeline of the Mac app: change a copy → check that the content is the same → read the result back.
 * The original is never written to: a web page cannot do that, and does not try.
 */
const keepsCamera = (task: ChangeTask, format: Format) => task.kind === 'batch' && kindOf(format) === 'raw' && (task.values.make !== undefined || task.values.model !== undefined)

export class Cleaner {
  readonly reader: Reader

  constructor(private readonly tools: Tools) {
    this.reader = new Reader(tools, (format, content) => this.inspect(format, content))
  }

  async process(file: File, task: Task, before: Metadata | null, stage: (stage: Stage) => void): Promise<JobResult> {
    try {
      const format = formatOf(file.name)
      if (!format) throw new CleanError(msg('clean.error.unsupported'))
      stage('preparing')
      const metadata = before ?? (await this.reader.read(file.name, file)).metadata
      if (task.kind === 'convert') return await this.convert(file, format, task, metadata, stage)
      const kind = kindOf(format)
      const outcome = kind === 'video' || kind === 'audio'
        ? await this.media(file, format, task, metadata, stage)
        : await this.inMemory(file, format, task, metadata, stage)
      if ('skip' in outcome) return { status: 'skipped', reason: outcome.skip }
      if ('unchanged' in outcome) return { status: 'done', file: null, diskId: null, notes: [outcome.unchanged], remaining: metadata }
      stage('saving')
      const size = outcome.content instanceof Uint8Array ? outcome.content.length : outcome.content.file.size
      if (size === 0) throw new CleanError(msg('clean.error.verify'), 'empty result')
      const stored = outcome.content instanceof Uint8Array ? await storeResult(outcome.content, file.name, mimeOf(format)) : outcome.content
      const remaining = outcome.remaining ?? await this.reader.read(stored.file.name, stored.file).then((r) => r.metadata).catch(() => null)
      return { status: 'done', ...stored, notes: outcome.notes ?? [], remaining }
    } catch (error) {
      const { text, details } = CleanError.from(error)
      // Not a failure: such files are left for the Mac on purpose.
      if (['web.convert.heavy', 'web.convert.raw.small', 'clean.skip.big'].includes(text.key)) return { status: 'skipped', reason: text }
      return { status: 'failed', reason: text, details }
    }
  }

  // MARK: Converting

  private async convert(file: File, format: Format, { values, drawing }: ConvertTask, metadata: Metadata, stage: (stage: Stage) => void): Promise<JobResult> {
    const target = targetFor(format, values)
    if (!target) return { status: 'skipped', reason: msg('convert.skip.document') }
    if (isSame(format, target, values.quality)) return { status: 'skipped', reason: msg('convert.skip.same') }
    stage('processing')
    const name = convertedName(file.name, target)
    const kind = kindOf(format)
    const { stored, notes } = kind === 'photo' || kind === 'raw'
      ? await this.convertPhoto(file, format, target as PhotoTarget, values, drawing ?? file, metadata, name)
      : await this.convertMedia(file, target as VideoTarget, values, name, stage)
    // Recompressing an already small file would only make it larger and worse.
    if (format === target && stored.file.size >= file.size) {
      await discardResult(stored.diskId)
      return { status: 'skipped', reason: msg('convert.skip.small') }
    }
    const remaining = await this.reader.read(name, stored.file).then((r) => r.metadata).catch(() => null)
    return { status: 'done', ...stored, notes, remaining }
  }

  private async convertPhoto(file: File, format: Format, target: PhotoTarget, values: ConvertValues, picture: Blob, metadata: Metadata, name: string): Promise<{ stored: StoredFile; notes: Message[] }> {
    if (file.size > SIZE_LIMIT) throw new CleanError(msg('clean.skip.big'))
    const notes: Message[] = []
    const value = (tag: string) => metadata.fields.find((f) => f.name === tag)?.value
    let source = picture
    if (kindOf(format) === 'raw') {
      const camera = await this.cameraPicture(file, value('Orientation') ?? '')
      source = camera.content
      notes.push(msg('web.convert.raw', camera.width, camera.height))
    } else {
      if (Number(value('FrameCount') ?? 1) > 1) notes.push(msg('convert.note.first.frame', Number(value('FrameCount'))))
      if (/hdrgainmap|hdrgm|tmap/i.test(latin1(new Uint8Array(await file.slice(0, 400_000).arrayBuffer())))) notes.push(msg('clean.note.hdr.lost'))
    }
    const wide = /P3/.test(value('ProfileDescription') ?? '')
    let content = await convertPicture(source, target, values.quality, wide, ['png', 'gif', 'bmp', 'tiff', 'svg'].includes(format), () => this.tools.ffmpeg())
    if (!values.removeMetadata) {
      const kept = target === 'gif' || target === 'pdf' ? null : await this.withMetadata(content, file, target).catch(() => null)
      if (kept) content = kept
      else notes.push(msg('convert.note.metadata'))
    }
    return { stored: await storeResult(content, name, mimeOf(target)), notes }
  }

  /** Copies EXIF, XMP and IPTC. The picture is already upright, so the old rotation mark must not come along. */
  private async withMetadata(content: Blob, original: File, target: PhotoTarget): Promise<Blob> {
    const exiftool = await this.tools.exiftool()
    const donor = exiftool.put(original, extensionOf(original.name))
    try {
      const data = await this.exiftool(content, target, ['-tagsfromfile', donor, '-EXIF:all', '-GPS:all', '-XMP:all', '-IPTC:all', '--Orientation', '--ThumbnailImage',
        '--PreviewImage', '--IFD1:all', '--ColorSpace', '--ExifImageWidth', '--ExifImageHeight', '--XMP-hdrgm:all', '--XMP-GContainer:all'])
      const [before, after] = [await decodedSize(content, mimeOf(target)), await decodedSize(data, mimeOf(target))]
      if (before?.width !== after?.width || before?.height !== after?.height) throw new CleanError(msg('clean.error.verify'))
      return new Blob([data as BlobPart], { type: mimeOf(target) })
    } finally { exiftool.remove(donor) }
  }

  /** The largest picture that the camera itself put into a RAW file. */
  private async cameraPicture(file: File, orientation: string): Promise<{ content: Blob; width: number; height: number }> {
    const exiftool = await this.tools.exiftool()
    const input = exiftool.put(file, extensionOf(file.name))
    const tags = ['JpgFromRaw', 'PreviewImage', 'OtherImage', 'JpgFromRaw2']
    const prefix = exiftool.newPath('x')
    let best: { data: Bytes; width: number; height: number } | null = null
    try {
      const { err } = await exiftool.run(['-m', '-b', ...tags.map((tag) => `-${tag}`), '-W!', `${prefix}-%t.jpg`, input])
      for (const tag of tags) {
        const data = exiftool.take(`${prefix}-${tag}.jpg`)
        const size = data && jpegSize(data)
        if (size && size.width * size.height > (best ? best.width * best.height : 0)) best = { data, ...size }
      }
      if (!best || best.width * best.height < 1_000_000) throw new CleanError(msg('web.convert.raw.small'), err)
      // The camera picture lies as the sensor saw it: the rotation is written only in the RAW file.
      const turned = /rotate|mirror/i.test(orientation) && !(/90|270/.test(orientation) && best.height > best.width)
      if (turned) {
        const data = await this.exiftool(best.data, 'jpg', ['-tagsfromfile', input, '-IFD0:Orientation<Orientation'])
        best = { ...best, data, ...(/90|270/.test(orientation) ? { width: best.height, height: best.width } : {}) }
      }
      return { content: new Blob([best.data as BlobPart], { type: 'image/jpeg' }), width: best.width, height: best.height }
    } finally { exiftool.remove(input) }
  }

  private async convertMedia(file: File, target: VideoTarget, values: ConvertValues, name: string, stage: (stage: Stage) => void): Promise<{ stored: StoredFile; notes: Message[] }> {
    const ffmpeg = await this.tools.ffmpeg()
    const input = ffmpeg.mount(file, extensionOf(file.name))
    let output: Awaited<ReturnType<FFmpeg['createOutput']>> | null = null
    try {
      const plan = planMedia(ffmpeg, input.path, target, values)
      output = await ffmpeg.createOutput(target)
      const { code, log } = ffmpeg.run(['-v', 'error', '-i', input.path, ...plan.args, '-y', output.path])
      const written = output.size()
      output.remove()
      if (code !== 0 || written === 0) throw new CleanError(msg('convert.error.write'), log)
      const stored = await output.disk.finish(name, mimeOf(target))
      stage('verifying')
      const result = ffmpeg.mount(stored.file, target)
      try { verifyMedia(ffmpeg, input.path, result.path, plan) } finally { result.unmount() }
      return { stored, notes: plan.notes }
    } catch (error) {
      await output?.disk.discard()
      throw error
    } finally {
      input.unmount()
    }
  }

  // MARK: Photos and documents

  private async inMemory(file: File, format: Format, task: ChangeTask, metadata: Metadata, stage: (stage: Stage) => void): Promise<Outcome> {
    if (file.size > (isOffice(format) ? OFFICE_LIMIT : SIZE_LIMIT)) return { skip: msg('clean.skip.big') }
    const original = new Uint8Array(await file.arrayBuffer())
    stage('processing')
    if (format === 'pdf') return this.pdf(original, task)
    if (isOffice(format)) return this.office(original, format, task, file.name)
    if (format === 'svg') return this.svg(original, task, metadata)
    if (format === 'bmp') {
      if (task.kind !== 'clean') throw new CleanError(msg('edit.error.format'))
      return { unchanged: msg('clean.note.bmp.web') }
    }
    const extension = extensionOf(file.name)
    const notes: Message[] = []
    const hash = await this.pictureHash(original, extension, format)
    if (hash === null) throw new CleanError(msg('clean.error.decode.original'))
    const result = task.kind === 'clean'
      ? await this.photo(original, hash, extension, format, task.preset, metadata)
      : await this.examine(await this.exiftoolEdit(original, extension, format, task), extension, format)
    stage('verifying')
    if (result.hash !== hash) throw new CleanError(msg('clean.error.verify'), 'picture data differs')
    await this.verifyDecodes(original, result.content, format)
    if (keepsCamera(task, format)) notes.push(msg('batch.note.raw.camera'))
    if (format === 'jpeg' && hasGainMap(original) && !hasGainMap(result.content)) notes.push(msg('clean.note.hdr.lost'))
    return { content: result.content, notes, remaining: result.metadata }
  }

  private async pictureHash(content: Bytes, extension: string, format: Format) { return pictureHash(await this.tools.exiftool(), content, extension, format) }

  /** Metadata and picture hash of a result in one exiftool run. */
  private async examine(content: Bytes, extension: string, format: Format): Promise<Examined> {
    const { metadata, imageHash } = await this.reader.read(`x.${extension}`, content, true)
    return { content, metadata, hash: imageHash ?? await this.pictureHash(content, extension, format) }
  }

  private async photo(original: Bytes, hash: string, extension: string, format: Format, preset: Preset, metadata: Metadata): Promise<Examined> {
    const finish = (content: Bytes) => this.sweep(content, hash, extension, format, preset)
    if (kindOf(format) === 'raw') return finish(await this.exiftool(original, extension, rawArguments(preset, metadata)))
    if (preset === 'gpsOnly') return finish(await this.exiftool(original, extension, gpsArguments(metadata)))
    const keep = keepFlags(metadata)
    const args = imageArguments(preset, keep)
    const donors: string[] = []
    const exiftool = await this.tools.exiftool()
    const isHDR = format === 'jpeg' && (hasGainMap(original) || metadata.fields.some((f) => f.group === 'XMP-hdrgm'))
    if (isHDR) {
      // The gain map is a second JPEG after the photo; its own metadata is removed afterwards.
      args.splice(1, 0, '--MPF:all', '--Trailer:all')
      args.push('-tagsfromfile', '@', '-XMP-hdrgm:all', '-XMP-GContainer:all')
    }
    if (isHDR || format === 'heic') {
      const number = (name: string) => Number(metadata.fields.find((f) => f.group === 'Apple' && f.name === name)?.value ?? NaN)
      const donor = appleNoteDonor(number('HDRHeadroom'), number('HDRGain'))
      if (donor) {
        donors.push(exiftool.put(donor, 'jpg'))
        args.push('-tagsfromfile', donors[0]!, '-MakerNotes')
      }
    }
    let result: Bytes
    try { result = await this.exiftool(original, extension, args) } finally { exiftool.remove(...donors) }
    if (isHDR) result = cleanTrailer(result)
    if (format === 'png') result = filterPNG(result, { icc: keep.icc, exifAndXMP: preset === 'keepEssentials' })
    return finish(result)
  }

  /** Runs exiftool on a copy in memory and returns the new file. */
  private async exiftool(content: Bytes | Blob, extension: string, args: string[], failure = 'clean.error.exiftool'): Promise<Bytes> {
    const exiftool = await this.tools.exiftool()
    const input = exiftool.put(content, extension)
    const output = exiftool.newPath(extension)
    try {
      const result = await exiftool.run(['-m', '-o', output, ...args, input])
      const written = exiftool.take(output)
      if (result.code !== 0 || result.err.includes('Error:')) throw new CleanError(msg(failure), result.err || result.out)
      return written && written.length > 0 ? written : content instanceof Uint8Array ? content : new Uint8Array(await content.arrayBuffer())
    } finally {
      exiftool.remove(input, output)
    }
  }

  /**
   * Second pass: deletes, field by field, whatever informative data survived. Its result is used only when the picture
   * stays the same; fields that cannot be removed are shown to the person.
   */
  private async sweep(content: Bytes, hash: string, extension: string, format: Format, preset: Preset): Promise<Examined> {
    let current = await this.examine(content, extension, format)
    const attempt = async (args: string[]) => {
      const changed = await this.exiftool(current.content, extension, args).catch(() => null)
      const next = changed && await this.examine(changed, extension, format).catch(() => null)
      if (next?.hash === hash) current = next
    }
    const targets = leftovers(current.metadata, preset)
    if (targets.length === 0) return current
    await attempt(sweepArguments(targets))
    // Dates in maker notes have fixed places and cannot be deleted: a zero date in raw form instead.
    const dates = preset === 'gpsOnly' ? [] : leftovers(current.metadata, preset).filter((f) => isDate(f.name.toLowerCase()))
    if (dates.length) await attempt([...new Set(dates.map((f) => `-${f.group}:${f.name}#=0000:00:00 00:00:00`))])
    return current
  }

  /** The browser opens the result with the same size (formats it does not know are covered by the data comparison). */
  private async verifyDecodes(before: Bytes, after: Bytes, format: Format) {
    const original = await decodedSize(before, mimeOf(format))
    if (!original) return
    const result = await decodedSize(after, mimeOf(format))
    if (original.width !== result?.width || original.height !== result.height) {
      throw new CleanError(msg('clean.error.verify'), `decoded size: ${original.width}x${original.height} → ${result?.width}x${result?.height}`)
    }
  }

  private async exiftoolEdit(original: Bytes | Blob, extension: string, format: Format, task: Exclude<ChangeTask, { kind: 'clean' }>): Promise<Bytes> {
    if (task.kind === 'batch') {
      const args = batchArguments(task.values, format)
      if (!args) throw new CleanError(msg(keepsCamera(task, format) ? 'batch.note.raw.camera' : 'edit.error.format'))
      return this.exiftool(original, extension, args, 'edit.error.failed')
    }
    const { field, action } = task
    this.requireCapability(field, action, format)
    const result = await this.exiftool(original, extension, [`-${field.group}:${field.name}=${action.kind === 'set' ? action.value : ''}`], 'edit.error.failed')
    await this.verifyEdit(`x.${extension}`, result, field, action)
    return result
  }

  private requireCapability(field: Field, action: FieldAction, format: Format) {
    const can = capability(field, format)
    if (!(action.kind === 'set' ? can.canEdit : can.canDelete)) throw new CleanError(msg('edit.error.unsupported'))
  }

  /** The edited field must be gone or carry the new value. */
  private async verifyEdit(name: string, content: Bytes | Blob, field: Field, action: FieldAction) {
    const after = (await this.reader.read(name, content)).metadata.fields.filter((f) => f.name.toLowerCase() === field.name.toLowerCase())
    if (action.kind === 'delete') {
      if (after.some((f) => f.group === field.group && f.value === field.value)) throw new CleanError(msg('edit.error.unchanged'), `${field.group}:${field.name} is still present`)
    } else if (!after.some((f) => f.value.includes(action.value.trim()))) {
      throw new CleanError(msg('edit.error.unchanged'), `${field.group}:${field.name} does not read back as "${action.value.trim()}"`)
    }
  }

  // MARK: PDF, DOCX, SVG

  private async pdf(original: Bytes, task: ChangeTask): Promise<Outcome> {
    const pdf = await import('./pdf')
    if (task.kind === 'batch') throw new CleanError(msg('edit.error.format'))
    let outcome: PDFOutcome
    if (task.kind === 'edit') {
      const { field, action } = task
      this.requireCapability(field, action, 'pdf')
      outcome = await pdf.editPDF(original, field.group === 'PDF' ? pdfFields[field.name] ?? null : null, action.kind === 'set' ? action.value : undefined)
      if ('data' in outcome) await this.verifyEdit('x.pdf', outcome.data, field, action)
    } else if (task.preset === 'gpsOnly') {
      const data = await pdf.removePhotoLocations(original)
      if (!data) return { unchanged: msg('clean.note.nogps') }
      outcome = { data, notes: [msg('clean.note.pdf.photos')] }
    } else {
      outcome = await pdf.cleanPDF(original, task.preset === 'keepEssentials')
    }
    return 'skip' in outcome ? outcome : { content: outcome.data, notes: outcome.notes }
  }

  private async office(original: Bytes, format: Format, task: ChangeTask, name: string): Promise<Outcome> {
    let parts: Part[]
    try { parts = readZip(original) } catch (error) {
      throw error instanceof CleanError ? error : new CleanError(msg('clean.error.docx.open'), String(error))
    }
    if (!isReadable(parts, format)) throw new CleanError(msg('clean.error.docx.open'))
    if (task.kind === 'batch') throw new CleanError(msg('edit.error.format'))
    const notes: Message[] = []
    let result: Part[]
    if (task.kind === 'edit') {
      this.requireCapability(task.field, task.action, format)
      const edited = editOffice(parts, task.field, task.action.kind === 'set' ? task.action.value : undefined)
      if (!edited) throw new CleanError(msg('edit.error.unsupported'))
      result = edited
    } else {
      if (task.preset !== 'gpsOnly' && officeFields(parts).some((field) => field.name === 'LinkedFiles')) notes.push(msg('clean.note.links'))
      result = await this.officePackage(parts, task.preset, 0)
    }
    const data = writeZip(result)
    const problem = damage(parts, readZip(data), format)
    if (problem) throw new CleanError(msg('clean.error.verify'), problem)
    if (task.kind === 'edit') await this.verifyEdit(name, data, task.field, task.action)
    return { content: data, notes }
  }

  /** Cleans the parts of an Office package: document properties, pictures, videos and inserted Office files. */
  private async officePackage(parts: Part[], preset: Preset, depth: number): Promise<Part[]> {
    const output = (preset === 'gpsOnly' ? parts : cleanOffice(parts, preset === 'keepEssentials')).map((part) => ({ ...part }))
    const pictures = new Set(picturePaths(output))
    const recordings = new Set(recordingPaths(output))
    const packages = new Set(depth < 2 ? embeddedPackagePaths(output) : [])
    for (const part of output) {
      if (pictures.has(part.path)) part.data = await this.innerPicture(part.data, extensionOf(part.path), preset)
      if (recordings.has(part.path)) part.data = await this.innerRecording(part.data, part.path.split('/').at(-1)!, preset)
      if (packages.has(part.path)) {
        // Best effort: an object that is not a readable package stays as it is.
        try {
          const inner = readZip(part.data)
          const cleaned = await this.officePackage(inner, preset, depth + 1)
          const known = brokenLinks(inner)
          if ([...brokenLinks(cleaned)].every((link) => known.has(link))) part.data = writeZip(cleaned)
        } catch { /* kept */ }
      }
    }
    return output
  }

  /** A video or sound inserted into a document. When it cannot be cleaned without changing its streams, it stays as it is. */
  private async innerRecording(original: Bytes, name: string, preset: Preset): Promise<Bytes> {
    const format = formatOf(name)
    if (!format) return original
    try {
      const file = new File([original as BlobPart], name)
      const { metadata } = await this.reader.read(name, file)
      if (informativeFields(metadata).length === 0) return original
      const outcome = await this.media(file, format, { kind: 'clean', preset }, metadata, () => {})
      if (!('content' in outcome)) return original
      if (outcome.content instanceof Uint8Array) return outcome.content
      const data = new Uint8Array(await outcome.content.file.arrayBuffer())
      await discardResult(outcome.content.diskId)
      return data
    } catch { return original }
  }

  /** A picture inside a document. When it cannot be cleaned without changing its pixels, it stays as it is. */
  private async innerPicture(original: Bytes, extension: string, preset: Preset): Promise<Bytes> {
    const format = formatOf(`x.${extension}`)
    if (!format) return original
    try {
      const args = preset === 'gpsOnly' ? ['-GPS:all=', '-XMP:GPS*='] : imageArguments('boom', { orientation: true, icc: true })
      let result = await this.exiftool(original, extension, args)
      if (format === 'png' && preset !== 'gpsOnly') result = filterPNG(result, { icc: true })
      const hash = await this.pictureHash(original, extension, format)
      if (hash === null) return original
      if (format === 'tiff' && preset !== 'gpsOnly') result = (await this.sweep(result, hash, extension, format, preset)).content
      return !equalBytes(original, result) && await this.pictureHash(result, extension, format) === hash ? result : original
    } catch { return original }
  }

  private async svg(original: Bytes, task: ChangeTask, metadata: Metadata): Promise<Outcome> {
    if (task.kind !== 'clean') throw new CleanError(msg('edit.error.format'))
    if (task.preset === 'gpsOnly' && !metadata.fields.some(isLocation)) return { unchanged: msg('clean.note.nogps') }
    let result = task.preset === 'gpsOnly' ? original : cleanSVG(original)
    const pictures = findDataURIs(result)
    const replacements = new Map<number, Bytes>()
    for (const [index, picture] of pictures.entries()) {
      const cleaned = await this.innerPicture(picture.data, picture.extension, task.preset)
      if (cleaned !== picture.data) replacements.set(index, cleaned)
    }
    if (replacements.size) result = replaceDataURIs(result, pictures, replacements)
    if (!isWellFormed(decodeText(result))) throw new CleanError(msg('clean.error.verify'), 'cleaned SVG is not well-formed XML')
    return { content: result }
  }

  // MARK: Video and audio

  private async media(file: File, format: Format, task: ChangeTask, metadata: Metadata, stage: (stage: Stage) => void): Promise<Outcome> {
    stage('processing')
    const small = file.size <= MEMORY_LIMIT
    if (task.kind === 'clean') {
      if (format === 'mpeg') return { unchanged: msg('clean.note.mpeg.web') }
      return task.preset === 'gpsOnly' ? this.mediaLocation(file, format, metadata, small, stage) : this.mediaStrip(file, format, task.preset, metadata, small, stage)
    }
    const extension = extensionOf(file.name)
    if (!usesFFprobe(format)) {
      if (!isQuickTime(format)) throw new CleanError(msg('edit.error.format'))
      if (!small) return { skip: msg('edit.skip.big') }
      const result = await this.exiftoolEdit(file, extension, format, task)
      stage('verifying')
      await this.verifyStreams(file, new Blob([result as BlobPart]), extension, format)
      return { content: result }
    }
    if (task.kind === 'batch') throw new CleanError(msg('edit.error.format'))
    const { field, action } = task
    this.requireCapability(field, action, format)
    const target = ffmpegKey(field)
    if (!target) throw new CleanError(msg('edit.error.unsupported'))
    const result = await this.remux(file, format, extension, stage, 'edit.error.failed', (_, input, output) => [
      '-v', 'error', '-i', input, '-map', '0', '-c', 'copy', '-map_metadata', '0', '-map_chapters', '0',
      ...tagArguments(target.key, action.kind === 'set' ? action.value : '', target.stream, format),
      ...(format === 'aiff' ? ['-write_id3v2', '1'] : []), '-f', muxerOf(format), '-y', output])
    await this.verifyEdit(file.name, result.file, field, action)
    return { content: result }
  }

  private async mediaStrip(file: File, format: Format, preset: Preset, metadata: Metadata, small: boolean, stage: (stage: Stage) => void): Promise<Outcome> {
    const keep: Record<string, string> = {}
    if (preset === 'keepEssentials') {
      if (isQuickTime(format)) Object.assign(keep, quickTimeEssentials(metadata))
      else {
        for (const field of metadata.fields) {
          const name = field.name.toLowerCase()
          if (field.source === 'ffprobe' && field.group === 'Container' && (name === 'creation_time' || name === 'date')) keep[name] = field.value
        }
      }
    }
    const extension = extensionOf(file.name)
    const result = await this.remux(file, format, extension, stage, 'clean.error.media.remux',
      (ffmpeg, input, output) => stripArguments(ffmpeg, input, output, format, keep))
    if (!isQuickTime(format) || preset !== 'boom' || !small) return { content: result }
    // Rarely something is left that ffmpeg itself writes.
    if (informativeFields((await this.reader.read(file.name, result.file)).metadata).length === 0) return { content: result }
    const again = await this.exiftool(result.file, extension, ['-all=']).catch(() => null)
    if (!again) return { content: result }
    await this.verifyStreams(file, new Blob([again as BlobPart]), extension, format)
    return { content: again }
  }

  private async mediaLocation(file: File, format: Format, metadata: Metadata, small: boolean, stage: (stage: Stage) => void): Promise<Outcome> {
    const location = metadata.fields.filter(isLocation)
    if (location.length === 0) return { unchanged: msg('clean.note.nogps') }
    const extension = extensionOf(file.name)
    if (!isQuickTime(format)) {
      const keys = location.map(ffmpegKey).filter((key) => key !== null)
      return { content: await this.remux(file, format, extension, stage, 'clean.error.media.remux', (_, input, output) =>
        removeTagsArguments(input, output, format, keys, false)) }
    }
    let current: Bytes | null = null
    let left = location
    if (small) {
      current = await this.exiftool(file, extension, gpsArguments(metadata))
      left = (await this.reader.read(file.name, current)).metadata.fields.filter(isLocation)
      if (left.length === 0) {
        stage('verifying')
        await this.verifyStreams(file, new Blob([current as BlobPart]), extension, format)
        return { content: current }
      }
    }
    // Tags that exiftool cannot delete, tracks with coordinates, or a file too big for memory: rewrite the container
    // with the other tags but without location keys and data tracks.
    const keys = [...new Set(['location', 'location-eng', 'com.apple.quicktime.location.ISO6709',
      ...left.map((f) => f.name.toLowerCase()), ...left.map((f) => `com.apple.quicktime.${f.name.toLowerCase()}`)])].map((key) => ({ stream: null, key }))
    const source = current ? new File([current as BlobPart], file.name) : file
    const result = await this.remux(source, format, extension, stage, 'clean.error.media.remux',
      (_, input, output) => removeTagsArguments(input, output, format, keys, true))
    const again = (await this.reader.read(file.name, result.file)).metadata
    if (!small || !again.fields.some(isLocation)) return { content: result }
    const last = await this.exiftool(result.file, extension, gpsArguments(again)).catch(() => null)
    if (!last) return { content: result }
    await this.verifyStreams(file, new Blob([last as BlobPart]), extension, format)
    return { content: last }
  }

  /** Rewrites a container with ffmpeg straight to the disk and checks that no packet changed. */
  private async remux(file: Blob & { name?: string }, format: Format, extension: string, stage: (stage: Stage) => void, failure: string,
    makeArguments: (ffmpeg: FFmpeg, input: string, output: string) => string[]): Promise<StoredFile> {
    const ffmpeg = await this.tools.ffmpeg()
    const input = ffmpeg.mount(file, extension)
    const output = await ffmpeg.createOutput(extension)
    try {
      const { code, log } = ffmpeg.run(makeArguments(ffmpeg, input.path, output.path))
      const written = output.size()
      output.remove()
      if (code !== 0 || written === 0) throw new CleanError(msg(failure), log)
      const stored = await output.disk.finish(file.name ?? `x.${extension}`, mimeOf(format))
      stage('verifying')
      await this.verifyStreams(file, stored.file, extension, format)
      return stored
    } catch (error) {
      await output.disk.discard()
      throw error
    } finally {
      input.unmount()
    }
  }

  private async verifyStreams(before: Blob, after: Blob, extension: string, format: Format) {
    const ffmpeg = await this.tools.ffmpeg()
    const hashes = (content: Blob) => {
      const input = ffmpeg.mount(content, extension)
      try { return streamHashes(ffmpeg, input.path, format) } finally { input.unmount() }
    }
    const [a, b] = [hashes(before), hashes(after)]
    if (a.join('\n') !== b.join('\n')) throw new CleanError(msg('clean.error.verify'), `stream packets differ:\n${a.join('\n')}\n\n${b.join('\n')}`)
  }

  // MARK: Fields that exiftool does not report

  private async inspect(format: Format, content: Blob | Bytes): Promise<RawField[]> {
    if (!isOffice(format) && format !== 'pdf' && format !== 'svg') return []
    if ((content instanceof Blob ? content.size : content.length) > (isOffice(format) ? OFFICE_LIMIT : SIZE_LIMIT)) return []
    const data = content instanceof Blob ? new Uint8Array(await content.arrayBuffer()) : content
    try {
      if (isOffice(format)) {
        const parts = readZip(data)
        const label = labelOf(format)
        const chosen = (paths: string[]) => { const set = new Set(paths); return parts.filter((part) => set.has(part.path)).map((part) => ({ data: part.data, extension: extensionOf(part.path) })) }
        return [...inspectOffice(parts, label), ...await this.innerFields(chosen(picturePaths(parts)), `${label}-Images`),
          ...await this.innerFields(chosen(recordingPaths(parts)).slice(0, 20), `${label}-Media`, [...innerNames, ['CreationDate', 'CreationDate'], ['Title', 'Title']])]
      }
      if (format === 'svg') return await this.innerFields(findDataURIs(data), 'SVG-Images')
      const { pdfPhotos } = await import('./pdf')
      return await this.innerFields(pdfPhotos(data).map((photo) => ({ data: photo, extension: 'jpg' })), 'PDF-Images')
    } catch { return [] }
  }

  /** Personal data of pictures inside a document: one line per name with its distinct values. */
  private async innerFields(pictures: { data: Bytes; extension: string }[], group: string, names: readonly (readonly [string, string])[] = innerNames): Promise<RawField[]> {
    if (pictures.length === 0) return []
    const exiftool = await this.tools.exiftool()
    const paths = pictures.slice(0, 200).map((picture) => exiftool.put(picture.data, picture.extension))
    try {
      const { out } = await exiftool.run(['-j', '-s', '-G1', '-c', '%+.6f', ...names.map(([tag]) => `-${tag}`), ...paths])
      const values = new Map<string, string[]>()
      for (const { fields } of parseJSON(out).values()) {
        for (const [tag, name] of names) {
          for (const field of fields.filter((f) => f.name.toLowerCase() === tag.toLowerCase())) {
            const value = field.value.trim()
            const list = values.get(name) ?? []
            if (value && !list.includes(value)) values.set(name, [...list, value])
          }
        }
      }
      // Every place on its own line, so that the map link works.
      return [...values].flatMap(([name, list]): RawField[] => name === 'GPSPosition'
        ? list.slice(0, 20).map((value) => ({ source: 'embedded', group, name, value }))
        : [{ source: 'embedded', group, name, value: list.slice(0, 5).join('; ') + (list.length > 5 ? `; +${list.length - 5}` : '') }])
    } finally { exiftool.remove(...paths) }
  }
}

const innerNames = [['GPSPosition', 'GPSPosition'], ['DateTimeOriginal', 'DateTimeOriginal'], ['Make', 'Make'], ['Model', 'Model'],
  ['LensModel', 'LensModel'], ['SerialNumber', 'SerialNumber'], ['Artist', 'Artist'], ['Copyright', 'Copyright'], ['Software', 'Software'],
  ['ImageDescription', 'ImageDescription'], ['UserComment', 'UserComment'], ['By-line', 'ByLine'], ['Caption-Abstract', 'Caption'],
  ['Author', 'Author'], ['Comment', 'Comment'], ['Description', 'Description']] as const

/** Capture date and device of a video as ffmpeg tags. */
function quickTimeEssentials(metadata: Metadata): Record<string, string> {
  const find = (...names: string[]) => metadata.fields.find((f) => f.source === 'exiftool' && f.group !== 'Composite' && names.includes(f.name))?.value
  const out: Record<string, string> = {}
  // "2025:06:01 12:00:00" → "2025-06-01T12:00:00Z" (QuickTime keeps this date in UTC).
  const created = /^(\d{4}):(\d\d):(\d\d) (\d\d:\d\d:\d\d)$/.exec(metadata.fields.find((f) => f.group === 'QuickTime' && f.name === 'CreateDate')?.value ?? '')
  if (created && created[1] !== '0000') out.creation_time = `${created[1]}-${created[2]}-${created[3]}T${created[4]}Z`
  const local = /^(\d{4}):(\d\d):(\d\d) (\d\d:\d\d:\d\d)(?:\.\d+)?([+-]\d\d):?(\d\d)$/.exec(find('CreationDate') ?? '')
  if (local) out['com.apple.quicktime.creationdate'] = `${local[1]}-${local[2]}-${local[3]}T${local[4]}${local[5]}${local[6]}`
  const [make, model] = [find('Make', 'AndroidManufacturer'), find('Model', 'AndroidModel')]
  if (make) out['com.apple.quicktime.make'] = make
  if (model) out['com.apple.quicktime.model'] = model
  return out
}

