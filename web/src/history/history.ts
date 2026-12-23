import { db } from '../app/db'
import { Observable } from '../app/observable'

/** Finished rewrites, the last 50; they stay on this phone. */
export interface Entry { id: string; date: number; name: string; models: string[]; cost: number; words: number; preview: string }
const LIMIT = 50

class History extends Observable {
  entries: Entry[] = []
  isLoaded = false

  constructor() {
    super()
    void this.load()
  }

  private async load() {
    try {
      const stored = await db.all<Entry>('history')
      const known = new Set(this.entries.map((entry) => entry.id))
      this.entries = [...this.entries, ...stored.filter((entry) => !known.has(entry.id))].sort((a, b) => b.date - a.date)
    } catch { /* private browsing: the list is kept until the app is closed */ }
    this.isLoaded = true
    this.changed()
  }

  async add(entry: Entry, text: string) {
    const all = [entry, ...this.entries]
    this.entries = all.slice(0, LIMIT)
    this.changed()
    await db.write(['history', 'texts'], (store) => {
      store('history').put(entry, entry.id)
      store('texts').put(text, entry.id)
      for (const { id } of all.slice(LIMIT)) { store('history').delete(id); store('texts').delete(id) }
    })
  }

  text = async (entry: Entry) => (await db.get<string>('texts', entry.id).catch(() => undefined)) ?? entry.preview

  async remove({ id }: Entry) {
    this.entries = this.entries.filter((entry) => entry.id !== id)
    this.changed()
    await db.write(['history', 'texts'], (store) => { store('history').delete(id); store('texts').delete(id) })
  }

  async clear() {
    this.entries = []
    this.changed()
    await db.clear('history', 'texts')
  }
}
export const history = new History()
