import { dialogs } from '../app/kit'
import { fileSize, L, LM } from '../app/loc'
import { Observable } from '../app/observable'
import { shareFiles } from '../app/share'
import { Cancelled, Engine } from '../engine/client'
import { extensionOf, formatOf, labelOf, kindOf, usesFFprobe, type Format } from '../engine/formats'
import type { ToolName } from '../engine/tools'
import { informativeFields, type Message, type Metadata, type ConvertTask, type Stage, type Task } from '../engine/types'
import { settings } from '../settings/settings'
import { drawSVG, sameDrawing } from './svg-check'
import { makeThumb } from './thumbs'

export type Job =
  | { state: 'none' } | { state: 'queued' } | { state: 'running'; stage: Stage }
  | { state: 'done'; notes: Message[] } | { state: 'skipped'; reason: Message } | { state: 'failed'; reason: Message; details: string }

/** A file and what is known about it. */
interface Version { format: Format; file: File; diskId: string | null; metadata: Metadata | null }

export interface Item extends Version {
  id: number
  /** What the person chose; never changed. */
  original: File
  /** The file before it was converted: another format is made from it again, not from the converted copy. */
  source: Version | null
  readError: string | null
  thumb: string | null
  job: Job
}

export interface Run { total: number; done: number; finished: boolean; cancelled: boolean }

const MAX_FILES = 500
/** Safari can only share so much at once. */
const SHARE_COUNT = 100

class MediaModel extends Observable {
  items: Item[] = []
  run: Run | null = null
  download: { tool: ToolName; loaded: number; total: number } | null = null
  /** The tools could not be downloaded (first start without the internet). */
  toolError: string | null = null
  private readonly engine = new Engine()
  private counter = 0
  private reading = false
  private lock: { release(): Promise<void> } | null = null

  constructor() {
    super()
    this.engine.onDownload = (tool, loaded, total) => {
      this.download = loaded < total ? { tool, loaded, total } : null
      this.changed()
    }
    // The screen lock is lost whenever the app goes to the background.
    document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'visible' && this.isRunning) void this.keepAwake() })
  }

  get isRunning() { return this.run !== null && !this.run.finished }
  get isReading() { return this.items.some((item) => !item.metadata && !item.readError) }
  get results() { return this.items.filter((item) => item.job.state === 'done' || item.file !== item.original) }
  item(id: number) { return this.items.find((item) => item.id === id) ?? null }

  // MARK: List

  add(files: File[]) {
    if (this.isRunning) return
    const free = MAX_FILES - this.items.length
    const supported = files.filter((file) => formatOf(file.name))
    const added = supported.slice(0, free).map((file): Item => ({
      id: ++this.counter, format: formatOf(file.name)!, original: file, file, diskId: null, source: null, metadata: null, readError: null, thumb: null, job: { state: 'none' },
    }))
    if (added.length === 0) dialogs.toast(L('media.notice.nothing'))
    else if (supported.length < files.length) dialogs.toast(L('media.notice.unsupported', files.length - supported.length))
    else if (added.length < supported.length) dialogs.toast(L('media.notice.limit', MAX_FILES))
    this.items = [...this.items, ...added]
    this.run = null
    this.changed()
    for (const item of added) void makeThumb(item.original).then((thumb) => { if (thumb) this.update(item, { thumb }) })
    void this.readAll()
  }

  remove(item: Item) {
    if (this.isRunning) return
    this.items = this.items.filter((other) => other !== this.item(item.id))
    this.free(item)
    if (this.items.length === 0) this.run = null
    this.changed()
  }

  clear() {
    if (this.isRunning) this.engine.cancel()
    for (const item of this.items) this.free(item)
    this.items = []
    this.run = null
    this.changed()
  }

  /** Back to the file as it was chosen. */
  restore(item: Item) {
    this.free(item)
    this.update(item, { format: formatOf(item.original.name) ?? item.format, file: item.original, diskId: null, source: null, metadata: null, readError: null, job: { state: 'none' } })
    void this.readAll()
  }

  /** Frees the space of the results on the phone. */
  private free(item: Item) {
    void this.engine.discard(item.diskId)
    void this.engine.discard(item.source?.diskId ?? null)
  }

  private update(item: Item, change: Partial<Item>) {
    const index = this.items.findIndex((other) => other.id === item.id)
    if (index < 0) return
    this.items = this.items.with(index, { ...this.items[index]!, ...change })
    this.changed()
  }

  // MARK: Reading

  retryReading() {
    this.toolError = null
    for (const item of this.items) if (item.readError && !item.metadata) this.update(item, { readError: null })
    void this.readAll()
  }

  /** Small groups: the list fills up step by step, and videos do not hold up photos. */
  private async readAll() {
    if (this.reading) return
    this.reading = true
    try {
      for (;;) {
        const waiting = this.items.filter((item) => !item.metadata && !item.readError)
        const first = waiting[0]
        if (!first) return
        const isHeavy = (item: Item) => kindOf(item.format) !== 'photo' || item.file.size > 30_000_000
        const group = isHeavy(first) ? [first] : waiting.filter((item) => !isHeavy(item)).slice(0, 6)
        try {
          const results = await this.engine.read(group.map((item) => item.file))
          group.forEach((item, i) => {
            const result = results[i]
            this.update(item, result?.ok ? { metadata: result.metadata } : { readError: result?.error ?? '—' })
          })
          this.toolError = null
        } catch (error) {
          const text = error instanceof Error ? error.message : String(error)
          for (const item of group) this.update(item, { readError: text })
          if (!(error instanceof Cancelled)) {
            const tool = !navigator.onLine || /download|Load failed|fetch|network/i.test(text)
            if (tool) {
              this.toolError = text
              for (const item of waiting) this.update(item, { readError: text })
              this.changed()
              return
            }
          }
        }
      }
    } finally {
      this.reading = false
      this.download = null
      this.changed()
      // Files of the ffmpeg family are coming: have the tool ready before the button is pressed.
      if (!this.toolError && this.items.some((item) => ['video', 'audio'].includes(kindOf(item.format)) && !usesFFprobe(item.format))) {
        void this.engine.warmup(true).catch(() => {})
      }
    }
  }

  // MARK: Processing

  async process(task: Task, only?: Item) {
    if (this.isRunning || this.isReading) return
    const targets = (only ? [this.item(only.id)] : this.items).filter((item): item is Item => item?.metadata != null)
    if (targets.length === 0) return
    const run: Run = { total: targets.length, done: 0, finished: false, cancelled: false }
    this.run = run
    for (const item of targets) this.update(item, { job: { state: 'queued' } })
    await this.keepAwake()
    for (const target of targets) {
      const item = this.item(target.id)
      if (!item || run.cancelled) break
      this.update(item, { job: { state: 'running', stage: 'preparing' } })
      try {
        const onStage = (stage: Stage) => this.update(item, { job: { state: 'running', stage } })
        if (task.kind === 'convert') {
          await this.convert(item, task, onStage)
          run.done++
          this.changed()
          continue
        }
        const result = await this.engine.process(item.file, task, item.metadata, onStage)
        if (result.status === 'done') {
          if (result.file && item.format === 'svg' && !(await sameDrawing(item.file, result.file))) {
            await this.engine.discard(result.diskId)
            this.update(item, { job: { state: 'failed', reason: { key: 'clean.error.verify' }, details: 'rendered SVG differs' } })
          } else {
            const content = result.file ?? item.file
            const file = task.kind === 'clean' && settings.values.randomNames ? this.renamed(content) : content
            if (result.file) this.free(item)
            this.update(item, { file, source: result.file ? null : item.source, diskId: result.file ? result.diskId : item.diskId, metadata: result.remaining, readError: result.remaining ? null : '—', job: { state: 'done', notes: result.notes } })
          }
        } else if (result.status === 'skipped') this.update(item, { job: { state: 'skipped', reason: result.reason } })
        else this.update(item, { job: { state: 'failed', reason: result.reason, details: result.details } })
      } catch (error) {
        if (error instanceof Cancelled) { run.cancelled = true; this.update(item, { job: { state: 'none' } }); break }
        this.update(item, { job: { state: 'failed', reason: { key: 'clean.error.crash' }, details: error instanceof Error ? error.message : String(error) } })
      }
      run.done++
      this.changed()
    }
    for (const item of this.items) if (item.job.state === 'queued') this.update(item, { job: { state: 'none' } })
    run.finished = true
    this.download = null
    this.changed()
    void this.lock?.release().catch(() => {})
    this.lock = null
  }

  cancel() {
    if (!this.run || this.run.finished) return
    this.run.cancelled = true
    this.engine.cancel()
    this.changed()
  }

  private async convert(item: Item, task: ConvertTask, onStage: (stage: Stage) => void) {
    const source: Version = item.source ?? { format: item.format, file: item.file, diskId: item.diskId, metadata: item.metadata }
    // Only a page can draw an SVG, the worker cannot.
    const drawing = source.format === 'svg' ? await drawSVG(source.file) : undefined
    const result = drawing === null ? { status: 'failed' as const, reason: { key: 'web.convert.decode' }, details: 'SVG' }
      : await this.engine.process(source.file, { ...task, drawing }, source.metadata, onStage)
    if (result.status === 'failed') this.update(item, { job: { state: 'failed', reason: result.reason, details: result.details } })
    else if (result.status === 'skipped' || !result.file) {
      // Nothing to convert: an earlier converted copy gives way to the file it was made from.
      if (item.source) void this.engine.discard(item.diskId)
      this.update(item, { ...source, source: null, readError: null, job: result.status === 'skipped' ? { state: 'skipped', reason: result.reason } : { state: 'none' } })
    } else {
      if (item.source) void this.engine.discard(item.diskId)
      const file = this.unique(result.file, item)
      this.update(item, { format: formatOf(file.name) ?? source.format, file, diskId: result.diskId, source, metadata: result.remaining,
        readError: result.remaining ? null : '—', job: { state: 'done', notes: result.notes } })
      // RAW, TIFF and SVG have no preview in the list, the new file does.
      if (!item.thumb) void makeThumb(file).then((thumb) => { if (thumb) this.update(item, { thumb }) })
    }
  }

  /** "photo.heic" and "photo.png" both become "photo.jpg": the second one gets a number. */
  private unique(file: File, item: Item): File {
    const used = new Set(this.items.filter((other) => other.id !== item.id).map((other) => other.file.name.toLowerCase()))
    if (!used.has(file.name.toLowerCase())) return file
    const extension = extensionOf(file.name)
    const stem = file.name.slice(0, -extension.length - 1)
    for (let number = 2; ; number++) {
      const name = `${stem} ${number}.${extension}`
      if (!used.has(name.toLowerCase())) return new File([file], name, { type: file.type, lastModified: file.lastModified })
    }
  }

  private renamed(file: File): File {
    const used = new Set(this.items.map((item) => item.file.name))
    for (;;) {
      const bytes = crypto.getRandomValues(new Uint8Array(8))
      const name = `${Array.from(bytes, (byte) => 'abcdefghijklmnopqrstuvwxyz0123456789'[byte % 36]).join('')}.${extensionOf(file.name)}`
      if (!used.has(name)) return new File([file], name, { type: file.type, lastModified: file.lastModified })
    }
  }

  private async keepAwake() {
    try { this.lock = await navigator.wakeLock.request('screen') } catch { /* low power mode: the screen may go dark */ }
  }

  // MARK: Saving

  /** Opens the system share sheet: "Save Images", "Save to Files", AirDrop… */
  async share(items: Item[]) {
    const files = items.map((item) => item.file)
    if (files.length === 0) return
    if (files.length > SHARE_COUNT) {
      dialogs.toast(L('web.share.parts', SHARE_COUNT))
      files.length = SHARE_COUNT
    }
    await shareFiles(files)
  }
}

export const media = new MediaModel()

/** One line about the state of a file for the list. */
export function stateText(item: Item): { text: string; tone: '' | 'ok' | 'bad' } {
  switch (item.job.state) {
    case 'queued': return { text: L('media.job.queued'), tone: '' }
    case 'running': return { text: L(`media.stage.${item.job.stage}`), tone: '' }
    case 'failed': return { text: LM(item.job.reason), tone: 'bad' }
    case 'skipped': return { text: LM(item.job.reason), tone: item.job.reason.key.startsWith('convert.skip') ? '' : 'bad' }
    case 'done': {
      if (item.source) return { text: `${labelOf(item.format)} · ${fileSize(item.file.size)}`, tone: 'ok' }
      const left = item.metadata ? informativeFields(item.metadata).length : -1
      return left === 0 ? { text: L('media.zero.fields'), tone: 'ok' } : { text: L('media.job.done'), tone: 'ok' }
    }
    default:
      if (item.readError) return { text: L('media.error.read'), tone: 'bad' }
      return { text: '', tone: '' }
  }
}
