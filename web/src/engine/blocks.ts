import { writeAll, type Handle } from './disk'

/**
 * ffmpeg reads and writes 32 KB at a time. Each such step through the browser is slow and leaves memory behind that
 * Safari frees late (gigabytes for a long video), so real reads and writes are done in large blocks.
 */
export const BLOCK = 1 << 20

export class BlockReader {
  /** The last blocks used, newest first: sound and picture are often read from two places in turn. */
  private blocks: { index: number; data: Uint8Array }[] = []

  constructor(private readonly content: Blob, private readonly load = readSync, private readonly keep = 4) {}

  /** Fills `target` from `position`; returns the number of bytes, 0 at the end of the file. */
  read(target: Uint8Array, position: number): number {
    const length = Math.max(0, Math.min(target.length, this.content.size - position))
    let done = 0
    while (done < length) {
      const at = position + done
      const data = this.block(Math.floor(at / BLOCK))
      const part = data.subarray(at % BLOCK, at % BLOCK + length - done)
      if (part.length === 0) throw new Error('the file became shorter')
      target.set(part, done)
      done += part.length
    }
    return length
  }

  private block(index: number): Uint8Array {
    const known = this.blocks.findIndex((block) => block.index === index)
    const block = known < 0 ? { index, data: this.load(this.content.slice(index * BLOCK, (index + 1) * BLOCK)) } : this.blocks.splice(known, 1)[0]!
    this.blocks = [block, ...this.blocks.slice(0, this.keep - 1)]
    return block.data
  }
}

let reader: { readAsArrayBuffer(blob: Blob): ArrayBuffer } | null = null
/** Only workers have FileReaderSync, so the types of a page do not know it. */
function readSync(part: Blob): Uint8Array {
  reader ??= new (globalThis as unknown as { FileReaderSync: new () => NonNullable<typeof reader> }).FileReaderSync()
  return new Uint8Array(reader.readAsArrayBuffer(part))
}

export class BlockWriter {
  private readonly block = new Uint8Array(BLOCK)
  private start = 0
  private used = 0
  /** Size of the file including what is still waiting here. */
  size = 0

  constructor(private readonly handle: Handle) {}

  write(data: Uint8Array, position: number) {
    if (position !== this.start + this.used || this.used + data.length > BLOCK) {
      this.flush()
      this.start = position
    }
    if (data.length > BLOCK) {
      writeAll(this.handle, data, position)
      this.start = position + data.length
    } else {
      this.block.set(data, this.used)
      this.used += data.length
    }
    this.size = Math.max(this.size, position + data.length)
  }

  flush() {
    if (this.used === 0) return
    writeAll(this.handle, this.block.subarray(0, this.used), this.start)
    this.start += this.used
    this.used = 0
  }

  truncate(size: number) {
    this.flush()
    this.handle.truncate(size)
    this.size = size
  }
}
