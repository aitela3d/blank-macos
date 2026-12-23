import { db } from '../app/db'
import { dialogs } from '../app/kit'
import { L, LM, sourceTitle } from '../app/loc'
import { Observable } from '../app/observable'
import { Engine } from '../engine/client'
import { msg, type Message } from '../engine/types'
import { history } from '../history/history'
import { settings } from '../settings/settings'
import { account, describe, dollars } from './account'
import { copyText, documentWords, finalText, ImportError, plainText, type ExportFormat, type TextDocument } from './document'
import { OpenRouterError } from './openrouter'
import { parsePlain } from './plain'
import { chunks } from './placeholders'
import { contextOf, estimate, standard, type Estimate } from './prompt'
import { doneParts, rewritePart, type Job } from './rewrite'
import { analyze, StoplistMatcher, type SignsReport } from './signs'

export type View = 'original' | 'result' | 'compare'
interface Saved { document: TextDocument; job: Job | null }
interface Files { original: ArrayBuffer | null; pictures: ArrayBuffer[] }

/**
 * The Text tab. The text, its file and the rewrite are saved on the phone after every step: iOS often closes an app that
 * is in the background, and everything must be there again on the next start.
 */
class TextModel extends Observable {
  document: TextDocument | null = null
  job: Job | null = null
  draft = ''
  isLoading = true
  isRunning = false
  error: { message: Message; details: string } | null = null
  rewriteError: { message: Message; details: string } | null = null
  notices: Message[] = []
  view: View = 'original'
  highlight = false
  /** Characters of the answer that is being received. */
  received = 0
  estimate: Estimate | null = null
  signs: { original: SignsReport; result: SignsReport | null } | null = null
  matcher = new StoplistMatcher([])

  /** Its own worker, so that cancelling a batch in the Media tab does not touch the text. */
  private readonly engine = new Engine()
  private original: Blob | null = null
  private pictures: Blob[] = []
  private abort: AbortController | null = null
  private wake: WakeLockSentinel | null = null
  private estimateKey = ''
  private lists: unknown = null
  private timer = 0

  constructor() {
    super()
    void this.restore()
    settings.subscribe(() => this.refreshSoon())
    account.subscribe(() => this.refreshSoon())
    // The screen lock is released whenever the app goes to the background.
    document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'visible' && this.isRunning) void this.keepAwake() })
  }

  get hasResult() { return this.document?.blocks.some((block) => block.rewritten !== undefined) ?? false }
  get isUnfinished() { return this.job !== null && this.job.status !== 'completed' }

  private async restore() {
    try {
      const [saved, files, draft] = await Promise.all([db.get<Saved>('work', 'state'), db.get<Files>('work', 'files'), db.get<string>('work', 'draft')])
      if (saved && files) {
        this.document = saved.document
        this.original = files.original ? new Blob([files.original]) : null
        this.pictures = files.pictures.map((data) => new Blob([data], { type: 'image/jpeg' }))
        this.job = saved.job
        if (this.job && this.job.status !== 'completed') {
          this.job.status = 'paused'
          this.notices = [msg('rewrite.restored', doneParts(this.job), this.job.parts.length)]
        }
        if (this.hasResult) this.view = 'result'
      }
      this.draft = draft ?? ''
    } catch { /* nothing was saved */ }
    this.isLoading = false
    this.refresh()
  }

  private async save(withFiles = false) {
    const { document, job } = this
    if (!document) return
    try {
      const files: Files | null = withFiles ? { original: await this.original?.arrayBuffer() ?? null, pictures: await Promise.all(this.pictures.map((blob) => blob.arrayBuffer())) } : null
      await db.write(['work'], (store) => {
        store('work').put({ document, job } satisfies Saved, 'state')
        if (files) store('work').put(files, 'files')
      })
    } catch { dialogs.toast(L('web.storage.failed')) }
  }

  setDraft(draft: string) {
    this.draft = draft
    this.changed()
    clearTimeout(this.timer)
    this.timer = window.setTimeout(() => void db.put('work', 'draft', draft).catch(() => {}), 600)
  }

  usePasted() {
    const blocks = parsePlain(this.draft, false)
    if (!blocks.some((block) => block.rewritable)) { this.error = { message: msg('text.error.empty'), details: '' }; this.changed(); return }
    this.accept({ source: 'pasted', sourceName: '', blocks, warnings: [] }, null, [])
  }

  async load(file: File) {
    if (this.isLoading || this.isRunning) return
    this.isLoading = true
    this.error = null
    this.changed()
    try {
      const { document, original, pictures } = await this.engine.importText(file)
      this.isLoading = false
      this.accept(document, original, pictures)
    } catch (error) {
      this.isLoading = false
      this.error = error instanceof ImportError ? { message: error.text, details: error.details } : { message: msg('text.error.import'), details: LM(describe(error)) }
      this.changed()
    }
  }

  private accept(document: TextDocument, original: Blob | null, pictures: Blob[]) {
    this.document = document
    this.original = original
    this.pictures = pictures
    this.job = null
    this.error = null
    this.rewriteError = null
    this.notices = []
    this.view = 'original'
    this.refresh()
    void this.save(true)
  }

  /** Back to the empty page. */
  reset() {
    this.abort?.abort()
    this.document = null
    this.job = null
    this.original = null
    this.pictures = []
    this.error = null
    this.rewriteError = null
    this.notices = []
    this.draft = ''
    clearTimeout(this.timer)
    this.refresh()
    void db.clear('work').catch(() => {})
  }

  setView(view: View) { this.view = view; this.changed() }
  setHighlight(highlight: boolean) { this.highlight = highlight; this.changed() }

  // MARK: Estimate and signs

  private refreshSoon() {
    if (this.document) queueMicrotask(() => { if (this.updateEstimate() || this.updateLists()) this.changed() })
  }

  private refresh() {
    this.estimateKey = ''
    this.updateEstimate()
    this.lists = null
    this.updateLists()
    this.changed()
  }

  private updateEstimate(): boolean {
    const options = account.options()
    const key = options ? JSON.stringify([options.model, options.secondModel, options.level, options.selfCheck, options.prompt.length, options.prices]) : ''
    if (key === this.estimateKey) return false
    this.estimateKey = key
    this.estimate = this.document && options ? estimate(this.document, options) : null
    return true
  }

  private updateLists(): boolean {
    const { stoplistRU, stoplistEN } = settings.values
    const lists = JSON.stringify([stoplistRU, stoplistEN])
    if (lists === this.lists) return false
    this.lists = lists
    this.matcher = new StoplistMatcher([...stoplistRU ?? standard.stoplistRU, ...stoplistEN ?? standard.stoplistEN])
    this.updateSigns()
    return true
  }

  private updateSigns() {
    const blocks = this.document?.blocks.filter((block) => block.rewritable) ?? []
    this.signs = blocks.length ? {
      original: analyze(blocks.map(plainText).join('\n'), this.matcher),
      result: this.hasResult ? analyze(blocks.map(finalText).join('\n'), this.matcher) : null,
    } : null
  }

  // MARK: Rewrite

  async start() {
    if (!this.document || this.isRunning) return
    const options = account.options()
    if (!account.key || !options) { this.rewriteError = { message: msg(account.key ? 'rewrite.error.nomodel' : 'or.error.nokey'), details: '' }; this.changed(); return }
    const cost = this.estimate?.cost ?? 0
    const limit = settings.values.monthlyLimit
    if (account.spent + cost > limit
      && !(await dialogs.ask(L('rewrite.limit.title'), L('rewrite.limit.message', dollars(account.spent), dollars(cost), dollars(limit)), L('rewrite.limit.continue')))) return
    if (!this.document || this.isRunning) return
    this.document = { ...this.document, blocks: this.document.blocks.map((block) => ({ ...block, rewritten: undefined, failed: false })) }
    this.job = { id: crypto.randomUUID(), createdAt: Date.now(), options, status: 'running', spent: 0,
      parts: chunks(this.document).map((blocks) => ({ blocks, status: 'pending', cost: 0 })) }
    this.notices = []
    this.view = 'result'
    void this.run(this.job)
  }

  resume() {
    if (!this.job || this.isRunning || !this.isUnfinished) return
    if (!account.key) { this.rewriteError = { message: msg('or.error.nokey'), details: '' }; this.changed(); return }
    this.job.status = 'running'
    this.notices = []
    void this.run(this.job)
  }

  pause() { this.abort?.abort() }

  /** Forgets the rest of the rewrite; the finished parts stay. */
  stop() {
    this.job = null
    this.abort?.abort()
    this.notices = []
    this.rewriteError = null
    this.updateSigns()
    this.changed()
    void this.save()
  }

  private async run(job: Job) {
    const abort = new AbortController()
    this.abort = abort
    this.isRunning = true
    this.rewriteError = null
    this.received = 0
    this.updateSigns()
    this.changed()
    void this.keepAwake()
    await this.save()
    const isCurrent = () => this.job?.id === job.id
    while (!abort.signal.aborted && isCurrent()) {
      const index = job.parts.findIndex((part) => part.status === 'pending')
      const part = job.parts[index]
      if (!part || !this.document) break
      const byId = new Map(this.document.blocks.map((block) => [block.id, block]))
      const blocksOf = (position: number) => (job.parts[position]?.blocks ?? []).flatMap((id) => byId.get(id) ?? [])
      let shown = 0
      try {
        const result = await rewritePart(account.client, blocksOf(index), contextOf(blocksOf(index - 1), true), contextOf(blocksOf(index + 1), false), job.options, account.key, abort.signal,
          // Paid requests count even when the part is not finished.
          (cost) => { part.cost += cost; job.spent += cost; account.spend(cost) },
          (length) => { this.received = length; if (Date.now() - shown > 250) { shown = Date.now(); this.changed() } })
        if (!isCurrent()) break
        part.status = result.texts ? 'done' : 'failed'
        if (!result.texts) part.error = result.error
        if (result.notes.length) this.notices = result.notes
        const members = new Set(part.blocks)
        this.document = { ...this.document, blocks: this.document.blocks.map((block) =>
          !members.has(block.id) ? block : result.texts ? { ...block, rewritten: result.texts.get(block.id), failed: false } : { ...block, failed: true }) }
        this.received = 0
        this.updateSigns()
        this.changed()
        await this.save()
      } catch (error) {
        if (!abort.signal.aborted) this.rewriteError = { message: describe(error), details: error instanceof OpenRouterError ? error.detail : '' }
        break
      }
    }
    if (this.abort === abort) {
      this.isRunning = false
      this.abort = null
      this.received = 0
      void this.wake?.release().catch(() => {})
      this.wake = null
    }
    if (isCurrent() && this.document) {
      const isFinished = job.parts.every((part) => part.status !== 'pending')
      job.status = isFinished ? 'completed' : 'paused'
      if (isFinished) {
        const failed = job.parts.filter((part) => part.status === 'failed')
        if (failed.length) this.notices = [msg('rewrite.done.partial', failed.length)]
        if (failed.length < job.parts.length) await this.remember(job, this.document)
      }
      await this.save()
    }
    this.changed()
  }

  private async remember(job: Job, document: TextDocument) {
    const text = copyText(document, true)
    await history.add({ id: job.id, date: Date.now(), name: document.sourceName, models: [job.options.model, ...(job.options.secondModel ? [job.options.secondModel] : [])],
      cost: job.spent, words: documentWords(document), preview: text.slice(0, 240) }, text).catch(() => dialogs.toast(L('web.storage.failed')))
  }

  /** iOS stops the network of an app when the screen turns off. */
  private async keepAwake() {
    try { this.wake = await navigator.wakeLock?.request('screen') ?? null } catch { /* low power mode */ }
  }

  // MARK: Export

  export(format: ExportFormat): Promise<{ file: File; note: Message | null }> {
    if (!this.document) return Promise.reject(new Error('no text'))
    // The name of the file is made from the name of the text.
    return this.engine.exportText({ ...this.document, sourceName: sourceTitle(this.document.sourceName) }, format, this.original, this.pictures)
  }
}
export const text = new TextModel()
