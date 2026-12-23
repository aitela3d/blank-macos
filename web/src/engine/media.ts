import type { FFmpeg, FFResult } from './ffmpeg'
import { isQuickTime, kindOf, type Format } from './formats'
import { CleanError, msg } from './types'

/** Port of FFmpegCleaner.swift: containers are rewritten with stream copy, never re-encoded. */
const muxers: Partial<Record<Format, string>> = {
  mp4: 'mp4', m4v: 'mp4', m4a: 'ipod', mov: 'mov', mkv: 'matroska', webm: 'webm', avi: 'avi', mpeg: 'vob', '3gp': '3gp',
  mp3: 'mp3', wav: 'wav', flac: 'flac', ogg: 'ogg', opus: 'opus', aiff: 'aiff',
}
export const muxerOf = (format: Format): string => {
  const muxer = muxers[format]
  if (!muxer) throw new CleanError(msg('clean.error.unsupported'))
  return muxer
}

/** Real video (no cover pictures), audio, subtitles; data streams, attachments and covers are dropped. */
const streamMaps = (format: Format): string[] => kindOf(format) === 'audio' ? ['-map', '0:a']
  : format === 'avi' || format === 'mpeg' ? ['-map', '0:V?', '-map', '0:a?'] : ['-map', '0:V?', '-map', '0:a?', '-map', '0:s?']

interface StreamInfo { type: string; isPicture: boolean; language: string | null }

function keptStreams(ffmpeg: FFmpeg, input: string, format: Format): StreamInfo[] {
  const result = ffmpeg.probe(['-v', 'error', '-print_format', 'json', '-show_streams', input])
  let streams: { codec_type?: string; disposition?: { attached_pic?: number }; tags?: { language?: string } }[]
  try { streams = (JSON.parse(result.out.slice(result.out.indexOf('{'))) as { streams: typeof streams }).streams ?? [] } catch {
    throw new CleanError(msg('clean.error.media.open'), result.log || result.out)
  }
  const all = streams.map((s): StreamInfo => ({
    type: s.codec_type ?? '', isPicture: s.disposition?.attached_pic === 1,
    language: s.tags?.language && s.tags.language !== 'und' ? s.tags.language : null,
  }))
  const video = all.filter((s) => s.type === 'video' && !s.isPicture)
  const audio = all.filter((s) => s.type === 'audio')
  if (kindOf(format) === 'audio') return audio
  if (format === 'avi' || format === 'mpeg') return [...video, ...audio]
  return [...video, ...audio, ...all.filter((s) => s.type === 'subtitle')]
}

/** Arguments of a remux without any metadata; `keep` puts single tags back (the "keep essentials" preset). */
export function stripArguments(ffmpeg: FFmpeg, input: string, output: string, format: Format, keep: Record<string, string>): string[] {
  const kept = keptStreams(ffmpeg, input, format)
  if (kept.length === 0) throw new CleanError(msg('clean.error.media.nostreams'))
  const args = ['-v', 'error', '-i', input, ...streamMaps(format), '-c', 'copy', '-map_metadata', '-1', '-map_chapters', '-1',
    '-fflags', '+bitexact', '-flags:v', '+bitexact', '-flags:a', '+bitexact']
  kept.forEach((stream, i) => {
    args.push(`-map_metadata:s:${i}`, '-1')
    if (stream.language) args.push(`-metadata:s:${i}`, `language=${stream.language}`)
  })
  const tags = Object.entries(keep)
  for (const [key, value] of tags) args.push('-metadata', `${key}=${value}`)
  if (format === 'mp3') args.push('-id3v2_version', tags.length ? '4' : '0', '-write_id3v1', '0')
  if (isQuickTime(format)) {
    args.push('-strict', 'unofficial')
    if (tags.length) args.push('-movflags', '+use_metadata_tags')
  }
  if (format === 'aiff') args.push('-write_id3v2', '0')
  return [...args, '-f', muxerOf(format), '-y', output]
}

/**
 * Arguments that set (or, with an empty value, delete) one tag. OGG and Opus have no tags of their own: what looks
 * like file tags belongs to the first audio stream.
 */
export function tagArguments(key: string, value: string, stream: number | null, format: Format): string[] {
  const target = stream ?? (format === 'ogg' || format === 'opus' ? 0 : null)
  return [target === null ? '-metadata' : `-metadata:s:${target}`, `${key}=${value}`]
}

/** Remux that keeps metadata but deletes the given tags. */
export function removeTagsArguments(input: string, output: string, format: Format,
  keys: { stream: number | null; key: string }[], dropData: boolean): string[] {
  const args = ['-v', 'error', '-i', input, ...(dropData ? streamMaps(format) : ['-map', '0']), '-c', 'copy', '-map_metadata', '0', '-map_chapters', '0']
  if (isQuickTime(format)) args.push('-movflags', '+use_metadata_tags', '-strict', 'unofficial')
  for (const { stream, key } of keys) args.push(...tagArguments(key, '', stream, format))
  return [...args, '-f', muxerOf(format), '-y', output]
}

/** SHA-256 of the packets of every stream: equal hashes mean that nothing was re-encoded or lost. */
export function streamHashes(ffmpeg: FFmpeg, input: string, format: Format): string[] {
  const list = '/hashes.txt'
  const result: FFResult = ffmpeg.run(['-v', 'error', '-i', input, ...streamMaps(format), '-c', 'copy', '-f', 'streamhash', '-hash', 'sha256', '-y', list])
  const hashes = ffmpeg.readText(list).split('\n').map((line) => line.split(',').slice(1).join(',')).filter(Boolean)
  if (result.code !== 0 || hashes.length === 0) throw new CleanError(msg('clean.error.media.verify'), result.log)
  return hashes
}
