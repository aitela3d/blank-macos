import { unzipSync, zipSync, type Zippable } from 'fflate'
import { CleanError, msg } from './types'

/** Office and EPUB packages. Parts keep their order; dates of the parts are not written. */
export interface Part { path: string; data: Uint8Array }

/** A bigger document would make the phone close the app. */
const UNPACKED_LIMIT = 300 << 20

export function readZip(data: Uint8Array): Part[] {
  let total = 0
  const files = unzipSync(data, { filter: ({ originalSize }) => {
    total += originalSize
    if (total > UNPACKED_LIMIT) throw new CleanError(msg('clean.skip.big'))
    return true
  } })
  return Object.entries(files).filter(([path]) => !path.endsWith('/')).map(([path, content]) => ({ path, data: content }))
}

export function writeZip(parts: Part[]): Uint8Array {
  const files: Zippable = {}
  // The "mimetype" part of an EPUB must be the first one and not compressed.
  const ordered = [...parts.filter((part) => part.path === 'mimetype'), ...parts.filter((part) => part.path !== 'mimetype')]
  for (const { path, data } of ordered) files[path] = [data, { level: path === 'mimetype' ? 0 : 6, mtime: new Date(1980, 0, 1) }]
  return zipSync(files)
}
