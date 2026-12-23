import { Observable } from '../app/observable'
import { convertValues, type ConvertValues } from '../engine/convert-options'

/** Settings live in localStorage. The address is shared with other apps of the same author, so names start with "blank.". */
export interface Values {
  language: 'ru' | 'en'
  randomNames: boolean
  heicHintSeen: boolean
  convert: ConvertValues
  // Text
  favorites: string[]
  model: string
  secondModel: string
  doublePass: boolean
  selfCheck: boolean
  level: 'light' | 'medium' | 'strong'
  style: 'neutral' | 'conversational' | 'business' | 'scientific' | 'literary'
  temperature: number
  monthlyLimit: number
  rememberKey: boolean
  /** null = the standard one */
  prompt: string | null
  stoplistRU: string[] | null
  stoplistEN: string[] | null
}

const KEY = 'blank.settings'
const defaults = (): Values => ({
  language: navigator.language.toLowerCase().startsWith('ru') ? 'ru' : 'en', randomNames: true, heicHintSeen: false, convert: convertValues(null),
  favorites: [], model: '', secondModel: '', doublePass: false, selfCheck: true, level: 'medium', style: 'neutral', temperature: 1,
  monthlyLimit: 2, rememberKey: true, prompt: null, stoplistRU: null, stoplistEN: null,
})

class Settings extends Observable {
  values: Values = defaults()

  constructor() {
    super()
    this.values = { ...this.values, ...readStored() }
    this.apply()
    // Another tab of the same app changed something.
    addEventListener('storage', (event) => {
      if (event.key !== KEY) return
      this.values = { ...defaults(), ...readStored() }
      this.apply()
      this.changed()
    })
  }

  set(change: Partial<Values>) {
    this.values = { ...this.values, ...change }
    try { localStorage.setItem(KEY, JSON.stringify(this.values)) } catch { /* private browsing: kept until the app is closed */ }
    this.apply()
    this.changed()
  }

  private apply() { document.documentElement.lang = this.values.language }
}

function readStored(): Partial<Values> {
  try {
    const stored = JSON.parse(localStorage.getItem(KEY) ?? '{}') as Record<string, unknown>
    // Only known fields of the right kind, so that a damaged entry cannot break the start.
    return Object.fromEntries(Object.entries(defaults()).flatMap(([name, value]) => {
      const saved = stored[name]
      if (name === 'convert') return [[name, convertValues(saved)]]
      const fits = value === null || saved === null ? saved === null || Array.isArray(saved) || typeof saved === 'string'
        : typeof saved === typeof value && Array.isArray(saved) === Array.isArray(value)
      return saved !== undefined && fits ? [[name, saved]] : []
    })) as Partial<Values>
  } catch { return {} }
}

export const settings = new Settings()
