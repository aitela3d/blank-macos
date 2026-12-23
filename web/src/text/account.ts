import { db } from '../app/db'
import { decimal, L } from '../app/loc'
import { Observable } from '../app/observable'
import { plain, type Message } from '../engine/types'
import { settings } from '../settings/settings'
import { OpenRouter, OpenRouterError, type Model } from './openrouter'
import { standard, type Options } from './prompt'

const KEY = 'blank.openrouter.key'
const SPEND = 'blank.spend'

export const describe = (error: unknown): Message => (error instanceof OpenRouterError ? error.text : plain(error instanceof Error ? error.message : String(error)))
export const dollars = decimal

/** OpenRouter: key, list of models (kept on the phone) and spending per month. */
class Account extends Observable {
  client = new OpenRouter()
  models: Model[] = []
  isLoading = false
  error: Message | null = null
  key = ''
  keyState: 'unknown' | 'checking' | 'valid' | 'invalid' | 'failed' = 'unknown'
  keyError: Message | null = null

  constructor() {
    super()
    try { this.key = settings.values.rememberKey ? localStorage.getItem(KEY) ?? '' : '' } catch { /* no storage */ }
    void db.get<Model[]>('cache', 'models').then((models) => {
      if (models?.length && this.models.length === 0) { this.models = models; this.changed() }
    }).catch(() => {})
  }

  setKey(key: string) {
    // A key copied from a page often brings spaces and line breaks along.
    this.key = key.replace(/\s+/g, '')
    this.keyState = 'unknown'
    this.storeKey()
    this.changed()
  }

  setRemember(rememberKey: boolean) {
    settings.set({ rememberKey })
    this.storeKey()
  }

  private storeKey() {
    try {
      if (this.key && settings.values.rememberKey) localStorage.setItem(KEY, this.key)
      else localStorage.removeItem(KEY)
    } catch { /* kept until the app is closed */ }
  }

  async checkKey() {
    const { key } = this
    this.keyState = 'checking'
    this.changed()
    let state: Account['keyState'] = 'failed'
    try { state = await this.client.checkKey(key) ? 'valid' : 'invalid' } catch (error) { this.keyError = describe(error) }
    if (this.key !== key) return
    this.keyState = state
    this.changed()
  }

  async refresh() {
    if (this.isLoading) return
    this.isLoading = true
    this.error = null
    this.changed()
    try {
      const models = await this.client.models()
      if (models.length) { this.models = models; await db.put('cache', 'models', models).catch(() => {}) }
    } catch (error) { this.error = describe(error) }
    this.isLoading = false
    this.changed()
  }

  model = (id: string) => this.models.find((model) => model.id === id)
  name = (id: string) => this.model(id)?.name ?? id

  toggleFavorite(id: string) {
    const { favorites, model, secondModel } = settings.values
    const list = favorites.includes(id) ? favorites.filter((other) => other !== id) : [...favorites, id]
    settings.set({ favorites: list, model: list.includes(model) ? model : list[0] ?? '', secondModel: list.includes(secondModel) ? secondModel : '' })
  }

  /** Snapshot of the settings for a new rewrite; null when no model is chosen. */
  options(): Options | null {
    const { model, secondModel, doublePass, level, style, temperature, prompt, stoplistRU, stoplistEN, selfCheck } = settings.values
    if (!model) return null
    const second = doublePass && secondModel ? secondModel : null
    const prices = Object.fromEntries([model, second].flatMap((id) => { const found = id && this.model(id); return found ? [[found.id, { prompt: found.prompt, completion: found.completion }]] : [] }))
    return { model, secondModel: second, level, style, temperature, prompt: prompt ?? standard.prompt, stoplistRU: stoplistRU ?? standard.stoplistRU,
      stoplistEN: stoplistEN ?? standard.stoplistEN, prices, selfCheck }
  }

  get spent(): number { return readSpend()[month()] ?? 0 }
  spend(amount: number) {
    if (!(amount > 0) || !Number.isFinite(amount)) return
    const months = readSpend()
    months[month()] = (months[month()] ?? 0) + amount
    try { localStorage.setItem(SPEND, JSON.stringify(months)) } catch { /* no storage */ }
    this.changed()
  }

  get spentText() { return L('rewrite.spent', dollars(this.spent), dollars(settings.values.monthlyLimit)) }
}

const month = (date = new Date()) => `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}`
function readSpend(): Record<string, number> {
  try {
    const stored: unknown = JSON.parse(localStorage.getItem(SPEND) ?? '{}')
    return stored && typeof stored === 'object' ? Object.fromEntries(Object.entries(stored).filter(([, value]) => typeof value === 'number' && Number.isFinite(value))) : {}
  } catch { return {} }
}

export const account = new Account()
