import { MemoryFileSystem, ZeroPerl } from '@6over3/zeroperl-ts'
import { loadTool, type DownloadProgress } from './tools'

/**
 * exiftool on a Perl interpreter compiled for the browser. Files live in a memory file system; big inputs stay
 * on disk (Blob) and are read piece by piece.
 */
interface FileNode { type: string; content: Uint8Array | Blob; grown?: boolean }

const scope = globalThis as unknown as Record<string, unknown>

// The library copies the whole output on every write. vite.config.ts replaces that line with this function,
// which keeps spare room at the end (writing a 60 MB file takes a second instead of a minute).
scope.__blankGrow = (node: FileNode, size: number): Uint8Array => {
  const content = node.content as Uint8Array
  if (node.grown && content.buffer.byteLength - content.byteOffset >= size) return new Uint8Array(content.buffer, content.byteOffset, size)
  const spare = Math.min(content.length, 64_000_000)
  const larger = new Uint8Array(Math.max(size, content.length + spare, 65_536))
  larger.set(content)
  node.grown = true
  return larger.subarray(0, size)
}

export interface ExifToolResult { code: number; out: string; err: string }

export class ExifTool {
  private readonly files: MemoryFileSystem
  private perl!: ZeroPerl
  private out: Uint8Array[] = []
  private err: Uint8Array[] = []
  private counter = 0
  broken = false

  private constructor() { this.files = new MemoryFileSystem({ '/': '' }) }

  static async load(onProgress?: DownloadProgress): Promise<ExifTool> {
    const [wasm, script] = await Promise.all([loadTool('perl', onProgress), loadTool('exiftool')])
    const tool = new ExifTool()
    tool.files.addFile('/exiftool', script)
    const encoder = new TextEncoder()
    const collect = (list: 'out' | 'err') => (data: string | Uint8Array) => { tool[list].push(typeof data === 'string' ? encoder.encode(data) : data.slice()) }
    // The library looks for a page around it to decide how to load itself; a worker has none.
    scope.window = globalThis
    scope.document = {}
    try {
      tool.perl = await ZeroPerl.create({
        fileSystem: tool.files, stdout: collect('out'), stderr: collect('err'),
        fetch: () => Promise.resolve(new Response(wasm, { headers: { 'content-type': 'application/wasm' } })),
      })
    } finally {
      delete scope.window
      delete scope.document
    }
    return tool
  }

  async run(args: string[]): Promise<ExifToolResult> {
    this.out = []
    this.err = []
    // An error in the middle leaves the program half way: the worker then starts a new one.
    this.broken = true
    await this.perl.reset()
    const result = await this.perl.runFile('/exiftool', ['-config', '', ...args])
    this.perl.flush()
    this.broken = false
    const decoder = new TextDecoder()
    const text = (parts: Uint8Array[]) => parts.map((part) => decoder.decode(part, { stream: true })).join('') + decoder.decode()
    const err = text(this.err) || (result.exitCode !== 0 ? this.perl.getLastError() ?? '' : '')
    return { code: result.exitCode, out: text(this.out), err }
  }

  /** Puts a file in; returns its path. Remove it with `remove`. */
  put(content: Uint8Array | Blob, extension: string): string {
    const path = `/f${++this.counter}.${extension}`
    this.files.addFile(path, content as Uint8Array)
    return path
  }

  newPath(extension: string): string { return `/f${++this.counter}.${extension}` }

  /** Takes a file out (and removes it); null when exiftool did not write it. */
  take(path: string): Uint8Array | null {
    const node = this.files.lookup(path) as FileNode | null
    if (!node || node.type !== 'file') return null
    this.files.removeFile(path)
    return node.content instanceof Uint8Array ? node.content : null
  }

  remove(...paths: string[]) { for (const path of paths) if (this.files.lookup(path)) this.files.removeFile(path) }
}
