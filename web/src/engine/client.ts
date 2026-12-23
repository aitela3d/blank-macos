import { ImportError, type ExportFormat, type Imported, type TextDocument } from '../text/document'
import { openSession, removeDiskFile } from './disk'
import type { ToolName } from './tools'
import type { JobResult, Message, Metadata, ReadResult, Stage, Task } from './types'
import type { Reply, Request } from './worker'

export class Cancelled extends Error {}

interface Pending { resolve(value: unknown): void; reject(error: Error): void; onStage?: (stage: Stage) => void; timer?: number }
type Body<T> = T extends { id: number } ? Omit<T, 'id'> : never

/** Page side of the engine worker. Cancelling simply ends the worker: the originals are never written to. */
export class Engine {
  onDownload: (tool: ToolName, loaded: number, total: number) => void = () => {}
  private worker: Worker | null = null
  private readonly session = openSession()
  private readonly pending = new Map<number, Pending>()
  private counter = 0
  private processed = 0

  private async start(): Promise<Worker> {
    const name = await this.session
    if (this.worker) return this.worker
    const worker = new Worker(new URL('./worker.ts', import.meta.url), { type: 'module', name })
    worker.onmessage = (event: MessageEvent<Reply>) => {
      const reply = event.data
      if (reply.kind === 'download') { this.onDownload(reply.tool, reply.loaded, reply.total); return }
      const call = this.pending.get(reply.id)
      if (!call) return
      if (reply.kind === 'stage') { call.onStage?.(reply.stage); return }
      this.pending.delete(reply.id)
      if (reply.kind === 'result') call.resolve(reply.value)
      else call.reject(reply.text ? new ImportError(reply.text, reply.message === reply.text.key ? '' : reply.message) : new Error(reply.message))
    }
    // The worker ran out of memory or could not be loaded.
    worker.onerror = (event) => { event.preventDefault(); this.stop(new Error(event.message || 'The background process stopped')) }
    this.worker = worker
    return worker
  }

  private async call<T>(request: Body<Request>, onStage?: (stage: Stage) => void): Promise<T> {
    const worker = await this.start()
    const id = ++this.counter
    return new Promise<T>((resolve, reject) => {
      this.pending.set(id, { resolve: resolve as (value: unknown) => void, reject, onStage })
      worker.postMessage({ ...request, id })
    })
  }

  read(files: File[]): Promise<ReadResult[]> { return this.call({ kind: 'read', files }) }

  warmup(ffmpeg: boolean): Promise<null> { return this.call({ kind: 'warmup', ffmpeg }) }

  importText(file: File): Promise<Imported> { return this.call({ kind: 'importText', file }) }

  exportText(document: TextDocument, format: ExportFormat, original: Blob | null, pictures: Blob[]): Promise<{ file: File; note: Message | null }> {
    return this.call({ kind: 'exportText', document, format, original, pictures })
  }

  async process(file: File, task: Task, before: Metadata | null, onStage: (stage: Stage) => void): Promise<JobResult> {
    // Memory of the tools only grows: a fresh worker now and then keeps long batches safe on a phone.
    if (this.processed >= 60 && this.pending.size === 0) this.stop(new Cancelled())
    // Safari frees the memory of decoded pictures late.
    this.processed += task.kind === 'convert' ? 4 : 1
    return this.call({ kind: 'process', file, task, before }, onStage)
  }

  cancel() { this.stop(new Cancelled()) }

  private stop(reason: Error) {
    this.worker?.terminate()
    this.worker = null
    this.processed = 0
    const calls = [...this.pending.values()]
    this.pending.clear()
    for (const call of calls) call.reject(reason)
  }

  /** Frees the space of a result on the phone. */
  async discard(diskId: string | null) { if (diskId) await removeDiskFile(await this.session, diskId) }
}
