import { expect, test } from 'vitest'
import { acceptedFiles, allFormats, kindOf } from '../src/engine/formats'

test('the file dialog of the iPhone offers every supported format', () => {
  const offered = new Set(acceptedFiles.split(','))
  // "audio/*" means video for iOS, so sound, RAW and documents are offered only by their extensions.
  const missing = allFormats.filter((format) => !['photo', 'video'].includes(kindOf(format)) && !offered.has(`.${format}`))
  expect(missing).toEqual([])
  for (const name of ['.heic', '.webp', '.avif', '.tiff', '.svg', '.mkv', '.webm', '.avi', '.oga', '.aif', 'image/*', 'video/*']) expect(offered).toContain(name)
})
