import createCore from '@ffmpeg/core'
import { BlockReader, BlockWriter } from './blocks'
import { createDiskFile, type DiskFile } from './disk'
import { loadTool, type DownloadProgress } from './tools'

/** ffmpeg and ffprobe compiled for the browser (one thread). Inputs are read from disk, outputs go to disk. */
interface Node { stream_ops: Record<string, unknown>; node_ops: Record<string, unknown>; usedBytes: number }
interface FS {
  writeFile(path: string, data: Uint8Array): void
  readFile(path: string): Uint8Array
  unlink(path: string): void
  lookupPath(path: string): { node: Node }
}
interface Core {
  FS: FS
  ret: number
  exec(...args: string[]): number
  ffprobe(...args: string[]): number
  reset(): void
  setLogger(logger: (entry: { type: string; message: string }) => void): void
  setProgress(handler: (entry: { progress: number; time: number }) => void): void
  setTimeout(ms: number): void
}

interface Stream { position: number }
const seek = (size: () => number) => (stream: Stream, offset: number, whence: number) => offset + (whence === 1 ? stream.position : whence === 2 ? size() : 0)

export interface FFResult { code: number; log: string; out: string }

export class FFmpeg {
  private log: string[] = []
  private out: string[] = []
  private counter = 0
  broken = false

  private constructor(private readonly core: Core) {
    core.setLogger(({ type, message }) => (type === 'stdout' ? this.out : this.log).push(message))
  }

  static async load(onProgress?: DownloadProgress): Promise<FFmpeg> {
    const wasm = await loadTool('ffmpeg', onProgress)
    const url = URL.createObjectURL(new Blob([wasm], { type: 'application/wasm' }))
    try {
      // The core takes the address of its .wasm file from the part after "#".
      const core = await createCore({ mainScriptUrlOrBlob: `core.js#${btoa(JSON.stringify({ wasmURL: url, workerURL: '' }))}` }) as Core
      return new FFmpeg(core)
    } finally {
      URL.revokeObjectURL(url)
    }
  }

  private call(command: 'exec' | 'ffprobe', args: string[]): FFResult {
    this.log = []
    this.out = []
    this.core.setTimeout(-1)
    // An error in the middle leaves the program half way: the worker then starts a new one.
    this.broken = true
    this.core[command](...args)
    this.broken = false
    const code = this.core.ret
    this.core.reset()
    // The core reports its own abort() this way even after a successful run.
    const log = this.log.filter((line) => line !== 'Aborted()').join('\n')
    return { code, log, out: this.out.join('\n') }
  }

  run(args: string[]): FFResult { return this.call('exec', args) }
  probe(args: string[]): FFResult { return this.call('ffprobe', args) }

  /** Makes a file readable for ffmpeg without loading it into memory. */
  mount(content: Blob, extension: string): { path: string; unmount(): void } {
    const { FS } = this.core
    const path = `/in${++this.counter}.${extension}`
    FS.writeFile(path, new Uint8Array(0))
    const { node } = FS.lookupPath(path)
    const blocks = new BlockReader(content)
    node.stream_ops = {
      ...node.stream_ops,
      open() {}, close() {}, mmap: undefined, msync: undefined,
      write() { throw new Error('read-only file') },
      read: (_: Stream, buffer: Uint8Array, offset: number, length: number, position: number) =>
        blocks.read(buffer.subarray(offset, offset + length), position),
      llseek: seek(() => content.size),
    }
    this.report(node, () => content.size)
    return { path, unmount: () => FS.unlink(path) }
  }

  /** An output file that ffmpeg writes straight to the disk of the phone. */
  async createOutput(extension: string): Promise<{ path: string; disk: DiskFile; size(): number; remove(): void }> {
    const disk = await createDiskFile()
    const { FS } = this.core
    const path = `/out${++this.counter}.${extension}`
    FS.writeFile(path, new Uint8Array(0))
    const { node } = FS.lookupPath(path)
    const writer = new BlockWriter(disk.handle)
    node.stream_ops = {
      ...node.stream_ops,
      open() {}, close: () => writer.flush(), mmap: undefined, msync: undefined,
      write(_: Stream, buffer: Uint8Array, offset: number, length: number, position: number) {
        writer.write(buffer.subarray(offset, offset + length), position)
        node.usedBytes = writer.size
        return length
      },
      read(_: Stream, buffer: Uint8Array, offset: number, length: number, position: number) {
        writer.flush()
        return disk.handle.read(buffer.subarray(offset, offset + length), { at: position })
      },
      llseek: seek(() => writer.size),
    }
    this.report(node, () => writer.size, (size) => writer.truncate(size))
    return { path, disk, size: () => { writer.flush(); return writer.size }, remove: () => { writer.flush(); FS.unlink(path) } }
  }

  /** The size that ffmpeg sees. */
  private report(node: Node, size: () => number, truncate?: (size: number) => void) {
    const original = node.node_ops as { getattr(node: Node): { size: number } }
    node.node_ops = {
      ...node.node_ops,
      setattr(_: Node, change: { size?: number }) { if (change.size !== undefined) truncate?.(change.size) },
      getattr: (n: Node) => ({ ...original.getattr(n), size: size() }),
    }
  }

  /** Takes a small output out of the memory of ffmpeg. */
  readData(path: string): Uint8Array | null {
    try {
      const data = this.core.FS.readFile(path)
      this.core.FS.unlink(path)
      return data
    } catch { return null }
  }

  readText(path: string): string { return new TextDecoder().decode(this.readData(path) ?? new Uint8Array(0)) }
}
