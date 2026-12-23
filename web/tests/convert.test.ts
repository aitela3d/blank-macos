import { expect, test } from 'vitest'
import { convertValues, isSame, targetFor } from '../src/engine/convert-options'
import { convertedName } from '../src/engine/convert'
import { jpegSize } from '../src/engine/jpeg'
import { toPlanes } from '../src/engine/yuv'

test('a damaged stored choice becomes the standard one', () => {
  const standard = { photo: 'jpeg', video: 'mp4', audio: 'mp3', quality: 'high', removeMetadata: true }
  for (const stored of [null, 5, 'x', [], {}, { photo: 'heic', video: 1, quality: 'best' }]) expect(convertValues(stored)).toEqual(standard)
  expect(convertValues({ photo: 'webp', removeMetadata: false, extra: 1 })).toEqual({ ...standard, photo: 'webp', removeMetadata: false })
})
test('formats, same formats and names', () => {
  const values = convertValues({ photo: 'jpeg', video: 'm4a' })
  expect([targetFor('cr3', values), targetFor('mkv', values), targetFor('flac', values), targetFor('pdf', values)]).toEqual(['jpeg', 'm4a', 'mp3', null])
  expect([isSame('jpeg', 'jpeg', 'high'), isSame('jpeg', 'jpeg', 'compact'), isSame('png', 'png', 'compact'), isSame('m4v', 'mp4', 'high')]).toEqual([true, false, true, false])
  expect([convertedName('IMG_1.HEIC', 'jpeg'), convertedName('my.trip.mov', 'mp4'), convertedName('noext', 'png')]).toEqual(['IMG_1.jpg', 'my.trip.mp4', 'noext.png'])
})
test('the size of a JPEG from its header', () => {
  const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 4, 1, 2, 0xff, 0xc0, 0, 11, 8, 0x0b, 0xd0, 0x0f, 0xc0, 1, 1, 0x11, 0, 0xff, 0xda, 0, 2])
  expect(jpegSize(jpeg)).toEqual({ width: 4032, height: 3024 })
  expect(jpegSize(new Uint8Array([1, 2, 3, 4, 5]))).toBeNull()
})
test('pixels as brightness and colour planes', () => {
  const pixel = (r: number, g: number, b: number, a = 255) => [r, g, b, a]
  const white = toPlanes(new Uint8ClampedArray([...pixel(255, 255, 255), ...pixel(255, 255, 255), ...pixel(0, 0, 0)]), 3, 1)
  expect([[...white.y], [...white.u], [...white.v], white.opaque]).toEqual([[235, 235, 16], [128, 128], [128, 128], true])
  const red = toPlanes(new Uint8ClampedArray([...pixel(255, 0, 0), ...pixel(0, 0, 0, 0), ...pixel(0, 0, 0, 0), ...pixel(0, 0, 0, 0)]), 2, 2)
  expect([red.y[0], red.u[0], red.v[0], [...red.alpha], red.opaque]).toEqual([82, 90, 240, [255, 0, 0, 0], false])
})
