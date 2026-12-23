import { bare, FieldDictionary, type Packed } from '../engine/field-names'
import type { Field } from '../engine/types'
import { settings } from '../settings/settings'
import { L } from './loc'
import { Observable } from './observable'

/** Names, values and remarks of the metadata in the language of the interface. */
class Names extends Observable {
  private words = new FieldDictionary({ names: {}, common: {}, single: {}, patterns: [], remarks: [], free: [] })

  constructor() {
    super()
    // A separate file: the first screen does not wait for it. Without it the names are shown in English.
    void import('../generated/fields.json').then((data) => { this.words = new FieldDictionary(data.default as unknown as Packed); this.changed() }).catch(() => {})
  }

  name = (field: Pick<Field, 'group' | 'name'>) => this.words.name(field, settings.values.language)
  value = (field: Field) => this.words.value(field, settings.values.language)
  remark = (message: string) => this.words.remark(message, settings.values.language) ?? L('media.tool.remark', bare(message))
}
export const dictionary = new Names()

/** Groups that the app makes itself have words; the groups of exiftool are names of standards ("IFD0", "XMP-dc"). */
export function groupName(group: string): string {
  if (group === 'Container') return L('group.container')
  const numbered = /^(Stream|Track|Chapter|MPImage)(\d+)$/.exec(group)
  if (numbered) return L(`group.${{ Stream: 'stream', Track: 'track', Chapter: 'chapter', MPImage: 'picture' }[numbered[1]!]}`, numbered[2]!)
  const inside = /^(DOCX|XLSX|PPTX|PDF|SVG)-(Core|App|Custom|Images|Media)$/.exec(group)
  if (inside) return `${inside[1]} · ${L(`group.${{ Core: 'properties', App: 'properties', Custom: 'custom', Images: 'images', Media: 'media' }[inside[2]!]}`)}`
  return group
}
