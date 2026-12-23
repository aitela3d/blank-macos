import { canDeleteOfficeField, officeElement } from './office'
import { usesFFprobe, type Format } from './formats'
import { pdfFields } from './pdf-fields'
import type { Field } from './types'

/** What can be done with a single field (port of FieldEditor.capability). */
export interface Capability { canDelete: boolean; canEdit: boolean }
const none: Capability = { canDelete: false, canEdit: false }
const readOnlyGroups = ['File', 'ZIP', 'Composite', 'ExifTool', 'System', 'ICC', 'Adobe', 'JFIF']
const editablePDFFields = new Set(['Title', 'Author', 'Subject', 'Keywords', 'Creator'])

export function capability(field: Field, format: Format): Capability {
  if (field.category === 2 || field.source === 'embedded' || readOnlyGroups.some((group) => field.group.startsWith(group))) return none
  const short = field.value.length <= 2000 && !field.value.startsWith('(Binary data')
  if (usesFFprobe(format)) return ffmpegKey(field) ? { canDelete: true, canEdit: short } : none
  switch (format) {
    case 'bmp': case 'svg': case 'mpeg':
      return none
    case 'docx': case 'xlsx': case 'pptx':
      if (field.source === 'office') {
        if (/-(?:Core|App|Custom)$/.test(field.group)) return { canDelete: true, canEdit: short }
        return { canDelete: canDeleteOfficeField(field.name, format), canEdit: false }
      }
      return officeElement(field) ? { canDelete: true, canEdit: short } : none
    case 'pdf':
      if (field.group === 'PDF' && pdfFields[field.name]) return { canDelete: true, canEdit: short && editablePDFFields.has(field.name) }
      return field.group.startsWith('XMP') ? { canDelete: true, canEdit: false } : none
    default:
      return field.source === 'exiftool' ? { canDelete: true, canEdit: short } : none
  }
}

const renamed: Record<string, string> = { year: 'date', datecreated: 'date', recordingtime: 'date', software: 'encoder',
  encodedby: 'encoded_by', albumartist: 'album_artist', contentcreatedate: 'date' }
const aiffNames: Record<string, string> = { name: 'title', annotation: 'comment', author: 'author', copyright: 'copyright' }

/** Container or stream tag of ffmpeg for a field of MKV, WebM, AVI and audio files. */
export function ffmpegKey(field: Pick<Field, 'group' | 'name'>): { stream: number | null; key: string } | null {
  const { group } = field
  const name = field.name.toLowerCase()
  if (group === 'AIFF') { const key = aiffNames[name]; return key ? { stream: null, key } : null }
  const track = /^Track(\d+)$/.exec(group)
  const numbered = /^Stream(\d+)$/.exec(group)
  const isGlobal = ['Matroska', 'Info', 'RIFF', 'Container', 'Vorbis'].includes(group) || group.startsWith('ID3')
  if (!track && !numbered && !isGlobal) return null
  return { stream: track ? Number(track[1]) - 1 : numbered ? Number(numbered[1]) : null, key: renamed[name] ?? name }
}
