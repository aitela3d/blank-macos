import { Cleaner } from './cleaner'
import { useSession } from './disk'
import { ExifTool } from './exiftool'
import { FFmpeg } from './ffmpeg'
import { ImportError, type ExportFormat, type Imported, type TextDocument } from '../text/document'
import { exportText, importText } from '../text/io'
import type { ToolName } from './tools'
import type { JobResult, Message, Metadata, ReadResult, Stage, Task } from './types'

export type Request =
  | { id: number; kind: 'read'; files: File[] }
  | { id: number; kind: 'process'; file: File; task: Task; before: Metadata | null }
  | { id: number; kind: 'warmup'; ffmpeg: boolean }
  | { id: number; kind: 'importText'; file: File }
  | { id: number; kind: 'exportText'; document: TextDocument; format: ExportFormat; original: Blob | null; pictures: Blob[] }
export type Result = ReadResult[] | JobResult | Imported | { file: File; note: Message | null } | null
export type Reply =
  | { id: number; kind: 'result'; value: Result }
  | { id: number; kind: 'error'; message: string; text: Message | null }
  | { id: number; kind: 'stage'; stage: Stage }
  | { kind: 'download'; tool: ToolName; loaded: number; total: number }

const send = (reply: Reply) => self.postMessage(reply)
const onProgress = (tool: ToolName, loaded: number, total: number) => send({ kind: 'download', tool, loaded, total })

/** Starts a tool once; after a failure (no network, a crash of the tool) the next call starts it again. */
function once<T extends { broken: boolean }>(load: () => Promise<T>): () => Promise<T> {
  let value: Promise<T> | null = null
  return async () => {
    if (value && (await value.catch(() => null))?.broken !== false) value = null
    return (value ??= load())
  }
}
const tools = { exiftool: once(() => ExifTool.load(onProgress)), ffmpeg: once(() => FFmpeg.load(onProgress)) }
const cleaner = new Cleaner(tools)
useSession(self.name)

async function handle(request: Request): Promise<Result> {
  switch (request.kind) {
    case 'read':
      return cleaner.reader.readAll(request.files.map((file) => ({ name: file.name, content: file })))
    case 'process':
      return cleaner.process(request.file, request.task, request.before, (stage) => send({ id: request.id, kind: 'stage', stage }))
    case 'warmup':
      await tools.exiftool()
      if (request.ffmpeg) await tools.ffmpeg()
      return null
    case 'importText':
      return importText(request.file)
    case 'exportText':
      return exportText(request.document, request.format, request.original, request.pictures)
  }
}

// One request at a time: both tools have a single thread and a single memory.
let queue = Promise.resolve()
self.onmessage = (event: MessageEvent<Request>) => {
  const request = event.data
  queue = queue.then(async () => {
    try { send({ id: request.id, kind: 'result', value: await handle(request) }) } catch (error) {
      send({ id: request.id, kind: 'error', message: error instanceof Error ? error.message : String(error), text: error instanceof ImportError ? error.text : null })
    }
  })
}
