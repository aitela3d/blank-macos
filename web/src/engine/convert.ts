import { latin1 } from './bytes'
import type { ConvertValues, PhotoTarget, Quality, VideoTarget } from './convert-options'
import { createDiskFile, writeAll } from './disk'
import type { FFmpeg } from './ffmpeg'
import { extensionOf, type Format } from './formats'
import { toPlanes } from './yuv'
import { CleanError, msg, type Message } from './types'

/**
 * Converting on the phone: only what is fast and does not heat it up. Pictures are packed by Safari itself, video is
 * moved into another container without recompression, sound is encoded only when it has to be.
 */
const targetExtension = (target: Format) => (target === 'jpeg' ? 'jpg' : target)
export const convertedName = (name: string, target: Format) => {
  const extension = extensionOf(name)
  return `${extension ? name.slice(0, -extension.length - 1) : name}.${targetExtension(target)}`
}

// MARK: Pictures

const pick = <T>(quality: Quality, high: T, medium: T, compact: T): T => (quality === 'high' ? high : quality === 'medium' ? medium : compact)
const SIDE = 48
/** Lossless WebP of a drawing or a screenshot takes a second, of a large photo five: those get quality 92 instead. */
const LOSSLESS_LIMIT = 4_000_000

/** 48×48 on white: enough to notice a wrong, empty or cut-off picture. */
function thumbnail(source: ImageBitmap | OffscreenCanvas): Uint8ClampedArray {
  const canvas = new OffscreenCanvas(SIDE, SIDE)
  const context = canvas.getContext('2d', { willReadFrequently: true })!
  context.fillStyle = '#fff'
  context.fillRect(0, 0, SIDE, SIDE)
  context.imageSmoothingQuality = 'high'
  const scale = SIDE / Math.max(source.width, source.height)
  const [width, height] = [source.width * scale, source.height * scale]
  context.drawImage(source, (SIDE - width) / 2, (SIDE - height) / 2, width, height)
  return context.getImageData(0, 0, SIDE, SIDE).data
}
function requireSame(before: Uint8ClampedArray, after: Uint8ClampedArray, failure: Message) {
  let sum = 0
  for (let i = 0; i < before.length; i++) sum += Math.abs(before[i]! - after[i]!)
  const difference = sum / (SIDE * SIDE * 3)
  if (difference > 14) throw new CleanError(failure, `the picture looks different (${Math.round(difference)})`)
}

const signatures: Partial<Record<Format, RegExp>> = { jpeg: /^\xff\xd8\xff/, png: /^\x89PNG/, gif: /^GIF8/, webp: /^RIFF[\s\S]{4}WEBP/, pdf: /^%PDF/ }

/** Safari silently writes PNG when it does not know a format, sometimes even under the name of that format. */
async function requireFormat(content: Blob, target: Format) {
  const head = latin1(new Uint8Array(await content.slice(0, 16).arrayBuffer()))
  if (!signatures[target]?.test(head)) throw new CleanError(msg('convert.error.write'), `not ${target}: ${content.type}`)
}

/** `source` is anything that Safari can show: HEIC, JPEG, PNG, WebP, AVIF, TIFF, GIF, BMP or a preview taken from a RAW file. */
export async function convertPicture(source: Blob, target: PhotoTarget, quality: Quality, wideColor: boolean, sourceIsLossless: boolean,
  ffmpeg: () => Promise<FFmpeg>): Promise<Blob> {
  let bitmap: ImageBitmap
  try { bitmap = await createImageBitmap(source) } catch (error) { throw new CleanError(msg('web.convert.decode'), String(error)) }
  const { width, height } = bitmap
  const before = thumbnail(bitmap)
  const canvas = new OffscreenCanvas(width, height)
  const opaque = target === 'jpeg' || target === 'pdf'
  // Safari describes the wider colours of iPhone photos only in JPEG and PNG.
  const context = canvas.getContext('2d', { alpha: !opaque, colorSpace: wideColor && (target === 'jpeg' || target === 'png') ? 'display-p3' : 'srgb' })
  if (!context) throw new CleanError(msg('web.convert.big'), `${width}×${height}`)
  if (opaque) {
    context.fillStyle = '#fff'
    context.fillRect(0, 0, width, height)
  }
  context.drawImage(bitmap, 0, 0)
  bitmap.close()
  // A canvas that is too large for the phone stays empty without any error.
  requireSame(before, thumbnail(canvas), msg('web.convert.big'))

  const jpeg = () => canvas.convertToBlob({ type: 'image/jpeg', quality: pick(quality, 0.93, 0.8, 0.6) })
  let result: Blob
  switch (target) {
    case 'jpeg': result = await jpeg(); break
    case 'pdf': result = await wrapInPDF(new Uint8Array(await (await jpeg()).arrayBuffer()), width, height); break
    case 'webp': result = await webp(context, width, height, sourceIsLossless && quality === 'high' && width * height <= LOSSLESS_LIMIT ? null : pick(quality, 92, 80, 60), await ffmpeg()); break
    default: result = await canvas.convertToBlob({ type: `image/${target}` })
  }
  canvas.width = canvas.height = 1
  await requireFormat(result, target)
  if (target !== 'pdf') {
    const after = await createImageBitmap(result).catch((error: unknown) => { throw new CleanError(msg('clean.error.verify'), String(error)) })
    const size = [after.width, after.height]
    const seen = thumbnail(after)
    after.close()
    if (size[0] !== width || size[1] !== height) throw new CleanError(msg('clean.error.verify'), `size ${width}×${height} → ${size.join('×')}`)
    requireSame(before, seen, msg('clean.error.verify'))
  }
  return result
}

/** One page, A4 at most on the long side; the photo keeps all its pixels. */
async function wrapInPDF(jpeg: Uint8Array, width: number, height: number): Promise<Blob> {
  const { PDFDocument } = await import('@cantoo/pdf-lib')
  const document = await PDFDocument.create({ updateMetadata: false })
  const picture = await document.embedJpg(jpeg)
  const scale = Math.min(1, 842 / Math.max(width, height))
  const page = document.addPage([width * scale, height * scale])
  page.drawImage(picture, { x: 0, y: 0, width: width * scale, height: height * scale })
  const data = await document.save({ updateFieldAppearances: false })
  const check = await PDFDocument.load(data, { updateMetadata: false })
  if (check.getPageCount() !== 1) throw new CleanError(msg('clean.error.verify'), 'PDF does not open')
  return new Blob([data as BlobPart], { type: 'application/pdf' })
}

/** Safari cannot write WebP, so ffmpeg does. `quality` null: without loss. */
async function webp(context: OffscreenCanvasRenderingContext2D, width: number, height: number, quality: number | null, ffmpeg: FFmpeg): Promise<Blob> {
  if (Math.max(width, height) > 16_383) throw new CleanError(msg('convert.error.webp.size'))
  // The pixels go to the disk strip by strip: a large photo would take several times its size in memory otherwise.
  const pixels = await createDiskFile()
  let input: ReturnType<FFmpeg['mount']> | null = null
  let transparent = false
  const output = '/picture.webp'
  try {
    const rows = 256
    for (let y = 0; y < height; y += rows) {
      const strip = Math.min(rows, height - y)
      const { data } = context.getImageData(0, y, width, strip)
      if (quality === null) { writeAll(pixels.handle, new Uint8Array(data.buffer), y * width * 4); continue }
      const planes = toPlanes(data, width, strip)
      const [all, half, small] = [width * height, (width + 1) >> 1, ((width + 1) >> 1) * ((height + 1) >> 1)]
      writeAll(pixels.handle, planes.y, y * width)
      writeAll(pixels.handle, planes.u, all + (y / 2) * half)
      writeAll(pixels.handle, planes.v, all + small + (y / 2) * half)
      writeAll(pixels.handle, planes.alpha, all + small * 2 + y * width)
      transparent ||= !planes.opaque
    }
    context.canvas.width = context.canvas.height = 1
    const stored = await pixels.finish('pixels', '')
    input = ffmpeg.mount(stored.file, 'rgba')
    const { code, log } = ffmpeg.run(['-v', 'error', '-f', 'rawvideo', '-pix_fmt', quality === null ? 'rgba' : transparent ? 'yuva420p' : 'yuv420p', '-s', `${width}x${height}`, '-i', input.path, '-frames:v', '1',
      '-c:v', 'libwebp', ...(quality === null ? ['-lossless', '1', '-compression_level', '1', '-quality', '20'] : ['-lossless', '0', '-quality', String(quality), '-compression_level', '2']),
      '-fflags', '+bitexact', '-f', 'webp', '-y', output])
    const data = ffmpeg.readData(output)
    if (code !== 0 || !data?.length) throw new CleanError(msg('convert.error.write'), log)
    return new Blob([data as BlobPart], { type: 'image/webp' })
  } finally {
    input?.unmount()
    await pixels.discard()
  }
}

// MARK: Video and sound

interface Probe {
  video: { codec: string; packets: number } | null
  audio: { codec: string; channels: number; bits: number; rate: number; language: string | null }[]
  subtitles: { codec: string; language: string | null }[]
  duration: number
}
function probeMedia(ffmpeg: FFmpeg, path: string, countPackets: boolean): Probe {
  const result = ffmpeg.probe(['-v', 'error', '-print_format', 'json', '-show_streams', '-show_format', ...(countPackets ? ['-count_packets', '-select_streams', 'V:0'] : []), path])
  type Stream = { codec_type?: string; codec_name?: string; channels?: number; bits_per_raw_sample?: string; bits_per_sample?: number; sample_rate?: string
    nb_read_packets?: string; disposition?: { attached_pic?: number }; tags?: { language?: string } }
  let json: { streams?: Stream[]; format?: { duration?: string } }
  try { json = JSON.parse(result.out.slice(result.out.indexOf('{'))) as typeof json } catch { throw new CleanError(msg('clean.error.media.open'), result.log || result.out) }
  const streams = json.streams ?? []
  const language = (stream: Stream) => (stream.tags?.language && stream.tags.language !== 'und' ? stream.tags.language : null)
  const video = streams.find((s) => s.codec_type === 'video' && s.disposition?.attached_pic !== 1)
  return {
    video: video ? { codec: video.codec_name ?? '', packets: Number(video.nb_read_packets ?? 0) } : null,
    audio: streams.filter((s) => s.codec_type === 'audio').map((s) => ({
      codec: s.codec_name ?? '', channels: s.channels ?? 2, bits: Math.max(Number(s.bits_per_raw_sample ?? 0), s.bits_per_sample ?? 0), rate: Number(s.sample_rate ?? 0), language: language(s),
    })),
    subtitles: streams.filter((s) => s.codec_type === 'subtitle').map((s) => ({ codec: s.codec_name ?? '', language: language(s) })),
    duration: Number(json.format?.duration ?? 0) || 0,
  }
}

const textSubtitles = ['subrip', 'ass', 'ssa', 'mov_text', 'webvtt', 'text']

export interface MediaPlan { args: string[]; notes: Message[]; duration: number; wantsVideo: boolean; copies: boolean }

/** ffmpeg arguments (without input and output), or an error when the phone would have to recompress the video. */
export function planMedia(ffmpeg: FFmpeg, input: string, target: VideoTarget, values: ConvertValues): MediaPlan {
  const probe = probeMedia(ffmpeg, input, false)
  const { quality, removeMetadata } = values
  const notes: Message[] = []
  const metadata = removeMetadata ? ['-map_metadata', '-1', '-map_chapters', '-1', '-fflags', '+bitexact', '-flags:v', '+bitexact', '-flags:a', '+bitexact'] : ['-map_metadata', '0']
  const quickTime = ['-movflags', removeMetadata ? '+faststart' : '+faststart+use_metadata_tags', '-strict', 'unofficial']
  if (target === 'mp4' || target === 'mov') {
    if (!probe.video) throw new CleanError(msg('convert.error.novideo'))
    if (!['h264', 'hevc'].includes(probe.video.codec)) throw new CleanError(msg('web.convert.heavy'), probe.video.codec)
    const args = ['-map', '0:V:0', '-c:v', 'copy']
    if (probe.video.codec === 'hevc') args.push('-tag:v', 'hvc1')
    const fits = ['aac', 'ac3', 'eac3', 'alac', 'mp3', ...(target === 'mov' ? ['pcm_s16le', 'pcm_s16be', 'pcm_s24le', 'pcm_s24be'] : [])]
    probe.audio.forEach((track, i) => {
      args.push('-map', `0:a:${i}`, `-c:a:${i}`, fits.includes(track.codec) ? 'copy' : 'aac')
      if (!fits.includes(track.codec)) args.push(`-b:a:${i}`, `${96 * Math.min(track.channels, 6)}k`)
      if (track.language) args.push(`-metadata:s:a:${i}`, `language=${track.language}`)
    })
    let subtitles = 0
    probe.subtitles.forEach((track, i) => {
      if (!textSubtitles.includes(track.codec)) return
      args.push('-map', `0:s:${i}`, `-c:s:${subtitles}`, 'mov_text')
      if (track.language) args.push(`-metadata:s:s:${subtitles}`, `language=${track.language}`)
      subtitles++
    })
    if (subtitles < probe.subtitles.length) notes.push(msg('convert.note.subtitles'))
    notes.push(msg('convert.note.copied'))
    return { args: [...args, ...metadata, ...quickTime, '-max_muxing_queue_size', '4096', '-f', target], notes, duration: probe.duration, wantsVideo: true, copies: true }
  }
  const track = probe.audio[0]
  if (!track) throw new CleanError(msg('convert.error.noaudio'))
  if (probe.audio.length > 1) notes.push(msg('convert.note.first.track', probe.audio.length))
  const copies = quality === 'high' && ((target === 'm4a' && track.codec === 'aac') || (target === 'mp3' && track.codec === 'mp3'))
  if (copies) notes.push(msg('convert.note.copied'))
  const args = ['-map', '0:a:0']
  if (copies) args.push('-c:a', 'copy')
  else if (target === 'mp3') args.push('-c:a', 'libmp3lame', '-q:a', pick(quality, '0', '2', '5'), '-compression_level', '7', ...(track.channels > 2 ? ['-ac', '2'] : []),
    // Otherwise the name of the encoder is written into the header of the file.
    '-metadata:s:a:0', 'encoder=Lavf')
  else if (target === 'm4a') args.push('-c:a', 'aac', '-b:a', `${pick(quality, 112, 80, 56) * Math.min(track.channels, 6)}k`, ...(track.rate > 48_000 ? ['-ar', '48000'] : []))
  else args.push('-c:a', track.bits > 16 ? 'pcm_s24le' : 'pcm_s16le')
  const muxer = target === 'm4a' ? ['-f', 'ipod', ...quickTime] : target === 'mp3' ? ['-id3v2_version', removeMetadata ? '0' : '3', '-write_id3v1', '0', '-f', 'mp3'] : ['-f', 'wav']
  return { args: [...args, ...metadata, ...muxer], notes, duration: probe.duration, wantsVideo: false, copies }
}

/** Same length, all tracks there and, for video, every packet. */
export function verifyMedia(ffmpeg: FFmpeg, before: string, after: string, plan: MediaPlan) {
  const probe = probeMedia(ffmpeg, after, false)
  if (plan.wantsVideo ? !probe.video : probe.audio.length !== 1) throw new CleanError(msg('clean.error.verify'), 'tracks are missing')
  if (plan.duration > 0.5 && probe.duration > 0 && Math.abs(probe.duration - plan.duration) > Math.max(1.5, plan.duration * 0.02)) {
    throw new CleanError(msg('clean.error.verify'), `length ${plan.duration} s → ${probe.duration} s`)
  }
  if (plan.wantsVideo) {
    const [a, b] = [before, after].map((path) => probeMedia(ffmpeg, path, true).video?.packets ?? 0)
    if (!a || a !== b) throw new CleanError(msg('clean.error.verify'), `video packets ${a} → ${b}`)
  } else {
    // The sound must play at the start.
    const { code, log } = ffmpeg.run(['-v', 'error', '-i', after, '-t', '2', '-f', 'null', '-'])
    if (code !== 0) throw new CleanError(msg('clean.error.verify'), log)
  }
}
