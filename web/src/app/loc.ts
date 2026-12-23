import table from '../generated/strings.json'
import type { Message } from '../engine/types'
import { settings } from '../settings/settings'

const strings = table as unknown as Record<string, [string, string]>

/** Text of the interface in the chosen language; %@ and %ld are replaced in order (%1$@ by number). */
export function L(key: string, ...args: (string | number)[]): string {
  const text = strings[key]?.[settings.values.language === 'ru' ? 1 : 0] ?? key
  let next = 0
  return text.replaceAll('\\n', '\n').replace(/%(?:(\d+)\$)?(@|ld|d|%)/g, (whole, position: string | undefined, kind: string) => {
    if (kind === '%') return '%'
    const value = args[position ? Number(position) - 1 : next++]
    return value === undefined ? whole : typeof value === 'number' ? value.toLocaleString(locale()) : value
  })
}
export const LM = (message: Message) => (message.key ? L(message.key, ...(message.args ?? [])) : String(message.args?.[0] ?? ''))
/** Name of a text; a pasted one has no file name (earlier versions saved these words in the language of that moment). */
export const sourceTitle = (name: string) => (!name || strings['text.pasted.name']!.includes(name) ? L('text.pasted.name') : name)
/** "0,75" in Russian, "0.75" in English. */
export const decimal = (value: number, digits = 2) => value.toLocaleString(locale(), { minimumFractionDigits: digits, maximumFractionDigits: digits, useGrouping: false })
export const locale = () => (settings.values.language === 'ru' ? 'ru-RU' : 'en-US')

export function fileSize(bytes: number): string {
  const units = settings.values.language === 'ru' ? ['байт', 'КБ', 'МБ', 'ГБ'] : ['bytes', 'KB', 'MB', 'GB']
  let value = bytes
  let unit = 0
  while (value >= 1000 && unit < 3) { value /= 1000; unit++ }
  return `${value.toLocaleString(locale(), { maximumFractionDigits: unit > 1 && value < 100 ? 1 : 0 })} ${units[unit]}`
}
