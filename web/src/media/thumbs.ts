import { formatOf, kindOf } from '../engine/formats'

/** Small previews, made one after another so that a batch of large photos does not fill the memory. */
let queue = Promise.resolve()

export function makeThumb(file: File): Promise<string | null> {
  const format = formatOf(file.name)
  const drawable = format && kindOf(format) === 'photo' && format !== 'svg' && format !== 'tiff' && file.size < 60_000_000
  if (!drawable) return Promise.resolve(null)
  const result = queue.then(async () => {
    try {
      const bitmap = await createImageBitmap(file, { resizeWidth: 144, resizeQuality: 'medium' })
      const canvas = document.createElement('canvas')
      const side = Math.min(bitmap.width, bitmap.height)
      canvas.width = canvas.height = 144
      canvas.getContext('2d')?.drawImage(bitmap, (bitmap.width - side) / 2, (bitmap.height - side) / 2, side, side, 0, 0, 144, 144)
      bitmap.close()
      const url = canvas.toDataURL('image/jpeg', 0.75)
      canvas.width = canvas.height = 0
      return url
    } catch { return null }
  })
  queue = result.then(() => undefined)
  return result
}
