// Safari compiles WebAssembly in two steps; the second one ("OMG") needs hundreds of megabytes for each very large
// function, and Perl has dozens of them: more than 1 GB in all, enough for iOS to close the page. JavaScriptCore skips
// that step for functions larger than 100 000 bytes (maximumOMGCandidateCost), so large functions get a block of
// "nop" in front that is never executed. What the program does is not changed, and it even runs faster.
// If Safari changes that number, only the saving is lost.
const LIMIT = 100_001

const leb = (value) => {
  const out = []
  do { out.push((value & 127) | (value > 127 ? 128 : 0)); value >>>= 7 } while (value)
  return Buffer.from(out)
}

/** Pads the functions larger than `from` bytes; `bytes` is a .wasm module. */
export function padLargeFunctions(bytes, from) {
  let at = 8
  const read = () => {
    let value = 0
    for (let shift = 0; ; shift += 7) {
      const byte = bytes[at++]
      value += (byte & 127) * 2 ** shift
      if (byte < 128) return value
    }
  }
  while (at < bytes.length) {
    const start = at
    const id = bytes[at++]
    const size = read()
    const end = at + size
    if (id !== 10) { at = end; continue }
    const count = read()
    const parts = [leb(count)]
    let padded = 0
    for (let i = 0; i < count; i++) {
      const length = read()
      const body = at
      at += length
      if (length <= from || length >= LIMIT) { parts.push(leb(length), bytes.subarray(body, at)); continue }
      // Local variables come first, then the code.
      const next = at
      at = body
      for (let groups = read(); groups > 0; groups--) { read(); at++ }
      const code = at
      at = next
      // block (no result), br 0, nop…, end
      const dead = Buffer.alloc(Math.max(5, LIMIT - length), 1)
      dead.set([0x02, 0x40, 0x0c, 0x00])
      dead[dead.length - 1] = 0x0b
      parts.push(leb(length + dead.length), bytes.subarray(body, code), dead, bytes.subarray(code, next))
      padded++
    }
    if (at !== end || padded === 0) throw new Error('unexpected WebAssembly module')
    const section = Buffer.concat(parts)
    return Buffer.concat([bytes.subarray(0, start), Buffer.from([10]), leb(section.length), section, bytes.subarray(end)])
  }
  throw new Error('no code in the WebAssembly module')
}
