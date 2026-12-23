import { prettify } from './classifier'
import type { Field } from './types'

/**
 * Names and values of metadata fields in the language of the interface. exiftool and ffprobe know only English
 * words, so a field keeps what they reported (it is needed to change or delete the field), and the words for the
 * person are looked up here. Port of FieldDictionary.swift; source: Localization/fields.txt and values.txt.
 */
export interface Packed {
  /** key: English, Russian, "*" when the value is one of a fixed set */
  names: Record<string, string[]>
  common: Record<string, string>
  single: Record<string, string>
  patterns: string[][]
  remarks: string[][]
  free: string[]
}
export type Language = 'ru' | 'en'
type Named = Pick<Field, 'group' | 'name'>
interface Rule { expression: RegExp; en: string; ru: string }

const keyOf = (name: string) => name.toLowerCase().replace(/[-_. ]/g, '')
const rulesOf = (rows: string[][]): Rule[] => rows.map(([pattern, en, ru]) => ({ expression: new RegExp(pattern!, 'u'), en: en!, ru: ru! }))
const apply = (rules: Rule[], text: string, language: Language) => {
  const rule = rules.find(({ expression }) => expression.test(text))
  return rule ? text.replace(rule.expression, rule[language]) : null
}
/** Yes and no mean the same in every field. */
const everywhere = new Set(['Yes', 'No', 'True', 'False', '(none)', 'n/a'])
const uncapitalized = (text: string) => (/^\p{Lu}{2}/u.test(text) ? text : text.slice(0, 1).toLowerCase() + text.slice(1))

/** A message of exiftool without its marks. */
export const bare = (message: string) => message.replace(/^\[minor\] /i, '').replace(/ \[x\d+\]$/, '')

export class FieldDictionary {
  private readonly patterns: Rule[]
  private readonly remarks: Rule[]
  private readonly free: Set<string>

  constructor(private readonly data: Packed) {
    this.patterns = rulesOf(data.patterns)
    this.remarks = rulesOf(data.remarks)
    this.free = new Set(data.free)
  }

  // MARK: Names

  private entry(name: string, group: string): string[] | undefined {
    const { names } = this.data
    const find = (key: string) => (Object.hasOwn(names, key) ? names[key] : undefined)
    return (group ? find(`${keyOf(group)}:${keyOf(name)}`) : undefined) ?? find(keyOf(name))
  }

  /** "CuePoint12Name": the number is not in the dictionary, "CuePoint#Name" is. */
  private numbered(name: string) { return /\d/.test(name) ? this.entry(name.replace(/\d+/, '#'), '') : undefined }

  /** null when the dictionary does not know the field. */
  known({ name, group }: Named, language: Language): string | null {
    const textOf = (entry: string[]) => entry[language === 'ru' ? 1 : 0]!
    const entry = this.entry(name, group)
    if (entry) return textOf(entry)
    const numbered = this.numbered(name)
    if (numbered) return textOf(numbered).replaceAll('#', /\d+/.exec(name)![0])
    // "Title-rus", "ProfileDescriptionML-de-DE": the same text in another language.
    const translated = /^(.+?)-([a-z]{2,3}(?:-[A-Za-z]{2,4})?)$/.exec(name)
    const base = translated && this.entry(translated[1]!, group)
    return base ? `${textOf(base)} (${translated[2]})` : null
  }

  /** The name for the person; an unknown one is split into words as it is. */
  name(field: Named, language: Language) { return this.known(field, language) ?? prettify(field.name) }

  // MARK: Values

  /** The value for the person. Texts written by people are never touched. */
  value({ name, group, value, source }: Pick<Field, 'group' | 'name' | 'value' | 'source'>, language: Language): string {
    const key = keyOf(name)
    if (value.length > 300 || source === 'ffprobe' || this.free.has(key)) return value
    const measured = source === 'embedded' ? null : this.measured(value, language)
    if (measured !== null) return measured
    if (language !== 'ru') return value
    if ((this.entry(name, group) ?? this.numbered(name))?.length === 3) return this.words(value, key) ?? value
    return everywhere.has(value) ? this.data.common[value] ?? value : value
  }

  /** "35 mm" and lists such as "35 mm, 50 mm". */
  private measured(value: string, language: Language): string | null {
    const whole = apply(this.patterns, value, language)
    if (whole !== null || !value.includes(', ')) return whole
    const translated: string[] = []
    let rest = '' // one item can have a comma of its own: "(Binary data 32 bytes, use -b option to extract)"
    for (const part of value.split(', ')) {
      rest += rest ? `, ${part}` : part
      const text = apply(this.patterns, rest, language)
      if (text !== null) { translated.push(translated.length ? uncapitalized(text) : text); rest = '' }
    }
    return rest ? null : translated.join(', ')
  }

  private words(value: string, key: string): string | null {
    const whole = this.word(value, key)
    if (whole !== null) return whole
    for (const separator of ['; ', ', ']) {
      if (!value.includes(separator)) continue
      const parts = value.split(separator).map((part) => (/\p{L}/u.test(part) ? this.word(part, key) : part))
      if (parts.every((part) => part !== null)) return parts.map((part, i) => (i === 0 || separator === '; ' ? part : uncapitalized(part))).join(separator)
    }
    return null
  }

  private word(value: string, key: string): string | null {
    const { single, common } = this.data
    if (Object.hasOwn(single, `${key}:${value}`)) return single[`${key}:${value}`]!
    if (Object.hasOwn(common, value)) return common[value]!
    const unknown = /^Unknown \((.*)\)$/.exec(value)
    return unknown ? `${common.Unknown}${unknown[1] ? ` (${unknown[1]})` : ''}` : null
  }

  // MARK: Remarks of exiftool

  /** "[minor] Suspicious MakerNotes offset… [x2]" in plain words; null when the message is not known. */
  remark(message: string, language: Language): string | null { return apply(this.remarks, bare(message), language) }
}
