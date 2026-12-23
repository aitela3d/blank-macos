/**
 * RGBA pixels as the brightness and half-size colour planes that WebP stores (BT.601, studio range). Done here because
 * ffmpeg would need the whole picture in memory twice for the same job. `rgba` must start at an even row.
 */
export interface Planes { y: Uint8Array; u: Uint8Array; v: Uint8Array; alpha: Uint8Array; opaque: boolean }

export function toPlanes(rgba: Uint8ClampedArray, width: number, height: number): Planes {
  const half = (width + 1) >> 1
  const rows = (height + 1) >> 1
  const y = new Uint8Array(width * height)
  const alpha = new Uint8Array(width * height)
  const u = new Uint8Array(half * rows)
  const v = new Uint8Array(half * rows)
  let all = 255
  for (let i = 0, at = 0; i < y.length; i++, at += 4) {
    y[i] = (16843 * rgba[at]! + 33030 * rgba[at + 1]! + 6423 * rgba[at + 2]! + 1081344) >> 16
    const a = rgba[at + 3]!
    alpha[i] = a
    all &= a
  }
  for (let row = 0, out = 0; row < rows; row++) {
    const top = row * 2 * width * 4
    const down = row * 2 + 1 < height ? width * 4 : 0
    for (let column = 0; column < half; column++, out++) {
      const a = top + column * 8
      const b = column * 2 + 1 < width ? a + 4 : a
      const c = a + down
      const d = b + down
      let red: number, green: number, blue: number
      const [wa, wb, wc, wd] = all === 255 ? opaque : [rgba[a + 3]!, rgba[b + 3]!, rgba[c + 3]!, rgba[d + 3]!]
      const sum = wa + wb + wc + wd
      if (sum === 0) red = green = blue = 0
      else {
        // Transparent pixels have no colour: they must not darken the edge.
        red = (rgba[a]! * wa + rgba[b]! * wb + rgba[c]! * wc + rgba[d]! * wd) / sum
        green = (rgba[a + 1]! * wa + rgba[b + 1]! * wb + rgba[c + 1]! * wc + rgba[d + 1]! * wd) / sum
        blue = (rgba[a + 2]! * wa + rgba[b + 2]! * wb + rgba[c + 2]! * wc + rgba[d + 2]! * wd) / sum
      }
      u[out] = (-9699 * red - 19071 * green + 28770 * blue + 8421376) >> 16
      v[out] = (28770 * red - 24117 * green - 4653 * blue + 8421376) >> 16
    }
  }
  return { y, u, v, alpha, opaque: all === 255 }
}
const opaque = [1, 1, 1, 1] as const
