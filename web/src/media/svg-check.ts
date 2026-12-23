/** Draws an SVG small and hashes nothing: just returns its pixels, or null when it does not draw. */
async function pixels(file: File): Promise<Uint8ClampedArray | null> {
  const url = URL.createObjectURL(file.type === 'image/svg+xml' ? file : new File([file], file.name, { type: 'image/svg+xml' }))
  try {
    const image = new Image()
    image.src = url
    await image.decode()
    const width = image.naturalWidth || 512
    const height = image.naturalHeight || 512
    const scale = Math.min(1, 1024 / Math.max(width, height))
    const canvas = document.createElement('canvas')
    canvas.width = Math.max(1, Math.round(width * scale))
    canvas.height = Math.max(1, Math.round(height * scale))
    const context = canvas.getContext('2d', { willReadFrequently: true })
    if (!context) return null
    context.drawImage(image, 0, 0, canvas.width, canvas.height)
    return context.getImageData(0, 0, canvas.width, canvas.height).data
  } catch { return null } finally { URL.revokeObjectURL(url) }
}

/** The cleaned drawing looks exactly like the original one (only a page can draw an SVG, the worker cannot). */
export async function sameDrawing(before: File, after: File): Promise<boolean> {
  const [a, b] = [await pixels(before), await pixels(after)]
  if (!a || !b) return a === b
  return a.length === b.length && a.every((value, i) => value === b[i])
}

/** Draws an SVG as a sharp PNG for converting: at least 2048 pixels on the long side. */
export async function drawSVG(file: File): Promise<Blob | null> {
  const url = URL.createObjectURL(new File([file], file.name, { type: 'image/svg+xml' }))
  const canvas = document.createElement('canvas')
  try {
    const image = new Image()
    image.src = url
    await image.decode()
    const [width, height] = [image.naturalWidth || 512, image.naturalHeight || 512]
    const scale = Math.min(8192, Math.max(2048, width, height)) / Math.max(width, height)
    canvas.width = Math.max(1, Math.round(width * scale))
    canvas.height = Math.max(1, Math.round(height * scale))
    const context = canvas.getContext('2d')
    if (!context) return null
    context.drawImage(image, 0, 0, canvas.width, canvas.height)
    return await new Promise((resolve) => { canvas.toBlob(resolve, 'image/png') })
  } catch { return null } finally {
    URL.revokeObjectURL(url)
    canvas.width = canvas.height = 1
  }
}
