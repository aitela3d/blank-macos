import { describe, expect, it } from 'vitest'
import { BLOCK, BlockReader, BlockWriter } from '../src/engine/blocks'
import { CleanError } from '../src/engine/types'
import { padLargeFunctions } from '../scripts/pad-wasm.mjs'

const bytes = (length: number, seed = 0) => Uint8Array.from({ length }, (_, i) => (i * 31 + (i >> 8) + seed) & 255)

/** A file in memory with the interface of the phone's disk. */
function memory(limit = Infinity) {
  let data = new Uint8Array(0)
  return {
    data: () => data,
    calls: 0,
    write(part: Uint8Array, { at }: { at: number }) {
      this.calls++
      const length = Math.max(0, Math.min(part.length, limit - at))
      if (at + length > data.length) { const larger = new Uint8Array(at + length); larger.set(data); data = larger }
      data.set(part.subarray(0, length), at)
      return length
    },
    read: () => 0,
    truncate(size: number) { const other = new Uint8Array(size); other.set(data.subarray(0, size)); data = other },
  }
}

describe('reading in blocks', () => {
  const content = bytes(2 * BLOCK + 777)
  // Blob.slice is enough here; the real reader (FileReaderSync) exists only in workers of a browser.
  const fake = { size: content.length, slice: (from: number, to: number) => content.subarray(from, to) } as unknown as Blob
  const reader = () => new BlockReader(fake, (part) => part as unknown as Uint8Array)

  it('gives the same bytes at any place', () => {
    const r = reader()
    for (const [at, length] of [[0, 10], [BLOCK - 5, 10], [BLOCK * 2 - 1, 2], [100, 2 * BLOCK], [2 * BLOCK + 700, 77], [5, 32768]] as const) {
      const target = new Uint8Array(length)
      expect(r.read(target, at)).toBe(length)
      expect(Buffer.compare(target, content.subarray(at, at + length))).toBe(0)
    }
  })
  it('stops at the end of the file', () => {
    const target = new Uint8Array(1000)
    expect(reader().read(target, content.length - 100)).toBe(100)
    expect(reader().read(target, content.length)).toBe(0)
    expect(reader().read(target, content.length + 5)).toBe(0)
  })
})

describe('writing in blocks', () => {
  it('writes the same file with few real writes, also when it jumps back', () => {
    const file = memory()
    const writer = new BlockWriter(file)
    const content = bytes(3 * BLOCK + 123)
    for (let at = 0; at < content.length; at += 32768) writer.write(content.subarray(at, at + 32768), at)
    writer.write(bytes(8, 9), 40)
    writer.write(bytes(4, 5), content.length)
    writer.flush()
    const expected = new Uint8Array(content.length + 4)
    expected.set(content)
    expected.set(bytes(8, 9), 40)
    expected.set(bytes(4, 5), content.length)
    expect(writer.size).toBe(expected.length)
    expect(Buffer.compare(file.data(), expected)).toBe(0)
    expect(file.calls).toBeLessThan(10)
  })
  it('writes pieces larger than a block, and truncates', () => {
    const file = memory()
    const writer = new BlockWriter(file)
    writer.write(bytes(10), 0)
    writer.write(bytes(BLOCK + 50, 3), 10)
    writer.write(bytes(7, 4), BLOCK + 60)
    writer.truncate(BLOCK + 62)
    expect(writer.size).toBe(BLOCK + 62)
    expect(Buffer.compare(file.data().subarray(10, BLOCK + 60), bytes(BLOCK + 50, 3))).toBe(0)
  })
  it('a full disk is an error, never a cut-off file', () => {
    const writer = new BlockWriter(memory(100))
    writer.write(bytes(200), 0)
    expect(() => writer.flush()).toThrow(CleanError)
  })
})

it('padded WebAssembly functions still give the same results', async () => {
  // (func (export "f") (param i32) (result i32) (local i32) local.get 0 local.get 0 i32.mul)
  const small = Buffer.from([0, 97, 115, 109, 1, 0, 0, 0, 1, 6, 1, 96, 1, 127, 1, 127, 3, 2, 1, 0, 7, 5, 1, 1, 102, 0, 0, 10, 11, 1, 9, 1, 1, 127, 32, 0, 32, 0, 108, 11])
  const padded = padLargeFunctions(small, 5)
  expect(padded.length).toBeGreaterThan(100_000)
  const { instance } = await WebAssembly.instantiate(new Uint8Array(padded))
  expect((instance.exports.f as (x: number) => number)(12)).toBe(144)
})
