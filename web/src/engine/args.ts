import { isLocation } from './classifier'
import { isQuickTime, kindOf, type Format } from './formats'
import type { BatchValues, Field, Metadata, Preset } from './types'

/** exiftool arguments of the Mac app (ExifToolArgs in MediaCleaner.swift, BatchEdit.swift). */
export interface KeepFlags { orientation: boolean; icc: boolean }

/** Orientation is kept unless it is normal; the colour profile unless it is standard sRGB. */
export function keepFlags(metadata: Metadata): KeepFlags {
  const orientation = metadata.fields.find((f) => f.name === 'Orientation' && f.source === 'exiftool')?.value
  const icc = metadata.fields.filter((f) => f.group.startsWith('ICC'))
  const description = icc.find((f) => f.name === 'ProfileDescription')?.value.toLowerCase() ?? ''
  return {
    orientation: orientation !== undefined && !orientation.toLowerCase().startsWith('horizontal (normal)') && orientation !== '1',
    icc: icc.length > 0 && !description.includes('srgb'),
  }
}

const essentials = ['-DateTimeOriginal', '-CreateDate', '-OffsetTimeOriginal', '-Make', '-Model', '-LensMake', '-LensModel']

export function imageArguments(preset: Preset, keep: KeepFlags): string[] {
  const copy = preset === 'keepEssentials' ? [...essentials] : []
  if (keep.orientation) copy.push('-Orientation')
  if (keep.icc) copy.push('-ICC_Profile')
  return ['-all=', '--Adobe:all', ...(copy.length ? ['-tagsfromfile', '@', ...copy] : [])]
}

/** Deletes every location field found in the file, plus the usual GPS groups. */
export function gpsArguments(metadata: Metadata): string[] {
  const found = metadata.fields.filter((f) => f.source === 'exiftool' && isLocation(f)).map((f) => `-${f.group}:${f.name}=`)
  return [...new Set(['-GPS:all=', '-XMP:GPS*=', ...found])]
}

/**
 * RAW: only identifying data goes, everything needed to develop the file stays. The GPS directory is emptied but
 * kept with its version tag: a Canon CR3 stops opening in macOS when its GPS box disappears.
 */
export function rawArguments(preset: Preset, metadata: Metadata): string[] {
  const gps = metadata.fields.some((f) => f.group === 'GPS')
    ? ['-GPS:all=', '-GPS:GPSVersionID=2.3.0.0', '-XMP:GPS*=']
    : ['-XMP:GPS*=']
  if (preset === 'gpsOnly') return [...gps, ...gpsArguments(metadata).filter((arg) => !arg.startsWith('-GPS:'))]
  return [...gps, '-XMP:all=', '-IPTC:all=', '-Photoshop:all=', '-*Serial*=', '-*Owner*=', '-Artist=', '-Copyright=', '-ImageUniqueID=',
    '-UserComment=', '-ImageDescription=', '-DocumentName=', '-Software=', '-HostComputer=', '-ProcessingSoftware=',
    '-OriginalRawFileName=', '-RawDataUniqueID=', '-*Location*=', '-XPComment=', '-XPAuthor=',
    ...(preset === 'boom' ? ['-*Date*=', '-*OffsetTime*=', '-SubSecTime*=', '-*TimeStamp*='] : [])]
}

const keptByEssentials = new Set(['datetimeoriginal', 'createdate', 'offsettimeoriginal', 'make', 'model', 'lensmake', 'lensmodel'])

/** Informative fields that survived the group-level deletion. */
export function leftovers(metadata: Metadata, preset: Preset): Field[] {
  return metadata.fields.filter((f) => f.source === 'exiftool' && f.category !== 2
    && (preset !== 'gpsOnly' || isLocation(f)) && !(preset === 'keepEssentials' && keptByEssentials.has(f.name.toLowerCase())))
}

/** Deletes leftovers one by one; maker notes have fixed structures, so they get neutral values instead. */
export function sweepArguments(fields: Field[]): string[] {
  return [...new Set(fields.map((f) => {
    const name = f.name.toLowerCase()
    const value = name.includes('serial') ? '0' : name === 'imageuniqueid' ? '0'.repeat(32) : name === 'timezone' ? '+00:00' : name === 'timezonecity' ? 'n/a' : ''
    return `-${f.group}:${f.name}=${value}`
  }))]
}

export type BatchProblem = 'exposure' | 'fNumber' | 'iso' | 'focalLength' | 'shift'

const isPositive = (text: string) => { const n = Number(text.trim().replace(',', '.')); return text.trim() !== '' && Number.isFinite(n) && n > 0 }
const isExposure = (text: string) => {
  const parts = text.trim().split('/')
  return parts.length === 2 ? parts.every((part) => /^\d+$/.test(part) && Number(part) > 0) : isPositive(text)
}

export function validateBatch(v: BatchValues): BatchProblem | null {
  if (v.exposureTime !== undefined && !isExposure(v.exposureTime)) return 'exposure'
  if (v.fNumber !== undefined && !isPositive(v.fNumber)) return 'fNumber'
  if (v.iso !== undefined && !(/^\d+$/.test(v.iso.trim()) && Number(v.iso) > 0 && Number(v.iso) <= 1_000_000)) return 'iso'
  if (v.focalLength !== undefined && !isPositive(v.focalLength)) return 'focalLength'
  if (v.dateMode === 'shift' && (!Number.isInteger(v.shiftHours) || v.shiftHours === 0 || Math.abs(v.shiftHours) > 24 * 365)) return 'shift'
  return null
}

/** exiftool arguments of a batch edit; null when the format cannot take these fields. */
export function batchArguments(v: BatchValues, format: Format): string[] | null {
  const video = isQuickTime(format)
  const kind = kindOf(format)
  if (!(kind === 'photo' || kind === 'raw' || video) || format === 'bmp' || format === 'svg') return null
  const args: string[] = []
  const number = (text: string) => text.trim().replace(',', '.')
  const shift = `${v.shiftHours >= 0 ? '+=' : '-='}0:0:0 ${Math.abs(v.shiftHours)}:0:0`
  if (video) {
    args.push('-api', 'QuickTimeUTC=1')
    for (const tag of ['QuickTime:CreateDate', 'QuickTime:ModifyDate', 'QuickTime:TrackCreateDate', 'QuickTime:TrackModifyDate',
      'QuickTime:MediaCreateDate', 'QuickTime:MediaModifyDate', 'Keys:CreationDate']) {
      if (v.dateMode === 'set') args.push(`-${tag}=${v.date}`)
      if (v.dateMode === 'shift') args.push(`-${tag}${shift}`)
    }
    if (v.make !== undefined) args.push(`-Keys:Make=${v.make.trim()}`)
    if (v.model !== undefined) args.push(`-Keys:Model=${v.model.trim()}`)
    if (v.author !== undefined) args.push(`-Keys:Author=${v.author.trim()}`, `-ItemList:Artist=${v.author.trim()}`)
    if (v.lens !== undefined) args.push(`-XMP-exifEX:LensModel=${v.lens.trim()}`)
    return args.length > 2 ? args : null
  }
  if (v.dateMode === 'set') args.push(`-AllDates=${v.date}`)
  if (v.dateMode === 'shift') args.push(`-AllDates${shift}`)
  // A RAW file is decoded by its camera model: with another one it no longer opens.
  if (v.make !== undefined && kind !== 'raw') args.push(`-Make=${v.make.trim()}`)
  if (v.model !== undefined && kind !== 'raw') args.push(`-Model=${v.model.trim()}`)
  if (v.lens !== undefined) args.push(`-LensModel=${v.lens.trim()}`)
  if (v.exposureTime !== undefined) args.push(`-ExposureTime=${v.exposureTime.trim()}`)
  if (v.fNumber !== undefined) args.push(`-FNumber=${number(v.fNumber)}`)
  if (v.iso !== undefined) args.push(`-ISO=${v.iso.trim()}`)
  if (v.focalLength !== undefined) args.push(`-FocalLength=${number(v.focalLength)}`)
  if (v.author !== undefined) args.push(`-Artist=${v.author.trim()}`, `-XMP-dc:Creator=${v.author.trim()}`)
  return args.length ? args : null
}
