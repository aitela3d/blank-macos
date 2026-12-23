import rules from '../generated/rules.json'
import type { Category, Field, RawField } from './types'

/** Port of FieldClassifier.swift; the word lists come from that file (scripts/prepare.mjs). */
export interface Classification { category: Category; priority: number; isAI: boolean }

export const ignoredGroups = new Set(['ExifTool', 'System'])
export const GPS_PRIORITY = 10

const technicalNames = new Set(rules.technicalNames)
const gpsWords = new Set(rules.gpsWords)
const deviceNames = new Set(rules.deviceNames)
const identifierNames = new Set(rules.identifierNames)
const authorNames = new Set(rules.authorNames)
const softwareNames = new Set(rules.softwareNames)
const aiNames = new Set(rules.aiNames)
const aiValue = new RegExp(rules.aiValue, 'i')

const technical: Classification = { category: 2, priority: 2000, isAI: false }
const secondary: Classification = { category: 1, priority: 1000, isAI: false }
const important = (priority: number, isAI = false): Classification => ({ category: 0, priority, isAI })

export const isLocation = (field: Pick<Field, 'category' | 'priority'>) => field.category === 0 && field.priority === GPS_PRIORITY

const descriptive = new Set(['imagedescription', 'usercomment', 'xpcomment', 'comment', 'title', 'description', 'keywords', 'subject',
  'headline', 'caption-abstract', 'rating', 'label'])

/** RAW files keep everything needed to develop them: camera model, maker notes and settings are technical there. */
export function classify(field: Pick<RawField, 'group' | 'name' | 'value'>, isRaw = false): Classification {
  const base = classifyBase(field.group, field.name.toLowerCase(), field.value)
  if (!isRaw || base.isAI) return base
  const name = field.name.toLowerCase()
  // Nikon encrypts white balance and lens data with the serial number and shutter count.
  if (field.group === 'Nikon' && (name === 'serialnumber' || name === 'shuttercount')) return technical
  // CR3 timed-metadata track: part of the RAW container, not writable.
  if (field.group.startsWith('Track') && name === 'timestamp') return technical
  if (base.category === 0) return base.priority === 200 ? technical : base
  if (base.category === 1) {
    return descriptive.has(name) || field.group.startsWith('XMP') || field.group === 'IPTC' || field.group === 'Photoshop' ? base : technical
  }
  return base
}

function classifyBase(group: string, name: string, value: string): Classification {
  const trimmed = value.trim()
  if (isAI(group, name, value)) return important(0, true)
  if (name === 'comment' || name === 'usercomment' || name === 'xpcomment') return secondary
  if ((name === 'rating' && trimmed === '0') || name === 'worldtimelocation') return technical
  if (group === 'Vorbis' && name === 'vendor') return technical
  if (group === 'SVG' && !['title', 'desc', 'description', 'aria-label', 'aria-description'].includes(name)) return technical
  if (name === 'xmptoolkit' && value.startsWith('XMP Core')) return technical
  if (['encoder', 'writingapp', 'muxingapp', 'encodedby', 'software'].includes(name) && ['lavf', 'lavc'].includes(trimmed.toLowerCase())) return technical
  if (rules.technicalGroupPrefixes.some((prefix) => group.startsWith(prefix))) return technical
  if (technicalNames.has(name)) return technical
  if (group === 'GPS' || name.startsWith('gps') || name.includes('location') || gpsWords.has(name)) return important(GPS_PRIORITY)
  if ((name === 'timezone' && ['+00:00', '00:00', '+0:00'].includes(trimmed)) || (name === 'timezonecity' && value.toLowerCase() === 'n/a')) return technical
  if (isDate(name)) return isZeroDate(value) ? technical : important(100)
  if (name.includes('serial')) return /^0*$/.test(trimmed) ? technical : important(250)
  if (deviceNames.has(name)) return important(200)
  if (identifierNames.has(name)) return important(270)
  if (authorNames.has(name) || name.startsWith('creatorcontact') || name.startsWith('creatoraddress') || name.startsWith('owner')
    || name.includes('copyright')) return important(300)
  if (softwareNames.has(name)) return important(400)
  if (rules.technicalPrefixes.some((prefix) => name.startsWith(prefix))) return technical
  return secondary
}

export function isAI(group: string, name: string, value: string): boolean {
  if (rules.aiGroupPrefixes.some((prefix) => group.toUpperCase().startsWith(prefix))) return true
  if (name === 'digitalsourcetype') return value.toLowerCase().includes('algorithmic')
  if (aiNames.has(name)) return true
  return value !== '' && aiValue.test(value.length > 200_000 ? value.slice(0, 200_000) : value)
}

export function isDate(name: string): boolean {
  return name.includes('date') || name.startsWith('offsettime') || name.startsWith('timezone')
    || ['timecreated', 'timestamp', 'creation_time', 'datetime', '_statistics_writing_date_utc', 'year'].includes(name)
}

/** QuickTime keeps mandatory date fields; after cleaning they are zero. */
export function isZeroDate(value: string): boolean {
  const text = value.trim()
  return ['0000:00:00', '1904:01:01 00:00:00', '1970:01:01 00:00:00', '1904-01-01'].some((prefix) => text.startsWith(prefix))
}

/** "GPSLatitudeRef" → "GPS Latitude Ref". */
export function prettify(name: string): string {
  return name.replace(/([\p{Ll}\d])(\p{Lu})/gu, '$1 $2').replace(/(\p{Lu})(\p{Lu}\p{Ll})/gu, '$1 $2').replaceAll('_', ' ').trim()
}
