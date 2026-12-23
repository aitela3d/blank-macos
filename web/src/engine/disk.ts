import { CleanError, msg } from './types'

/**
 * Working files on the phone's disk (origin private file system), so that long videos and results of big batches do
 * not have to fit into memory. Each open page has its own folder, protected by a lock that the page holds; folders
 * without a living owner are removed at the start. Without such a disk (private browsing) files stay in memory.
 */
export const WORK_ROOT = 'blank-work'
export const lockName = (session: string) => `${WORK_ROOT}-${session}`

type Names = { keys(): AsyncIterable<string> }

/** Called once by the page before it starts the worker. */
export async function openSession(): Promise<string> {
  const session = crypto.randomUUID()
  try {
    // Held until the page is closed.
    await new Promise<void>((resolve) => {
      void navigator.locks.request(lockName(session), () => { resolve(); return new Promise(() => {}) })
    })
    const root = await (await navigator.storage.getDirectory()).getDirectoryHandle(WORK_ROOT, { create: true })
    const alive = new Set((await navigator.locks.query()).held?.map((lock) => lock.name))
    const names: string[] = []
    for await (const name of (root as unknown as Names).keys()) names.push(name)
    for (const name of names) if (!alive.has(lockName(name))) await root.removeEntry(name, { recursive: true }).catch(() => {})
  } catch { /* no disk: createDiskFile falls back to memory */ }
  return session
}

let session = ''
export const useSession = (id: string) => { session = id }

const directory = async () =>
  (await (await navigator.storage.getDirectory()).getDirectoryHandle(WORK_ROOT, { create: true })).getDirectoryHandle(session, { create: true })

/** Frees the space of a result that is no longer needed. */
export async function removeDiskFile(owner: string, id: string): Promise<void> {
  try {
    const root = await (await navigator.storage.getDirectory()).getDirectoryHandle(WORK_ROOT)
    await (await root.getDirectoryHandle(owner)).removeEntry(id)
  } catch { /* already gone */ }
}

/** The same inside the worker, for a result that will not be used. */
export const discardResult = async (id: string | null) => { if (id) await removeDiskFile(session, id) }

/** The part of FileSystemSyncAccessHandle that is used here. */
export interface Handle {
  read(buffer: Uint8Array, options: { at: number }): number
  write(buffer: Uint8Array, options: { at: number }): number
  truncate(size: number): void
}

/** Writes everything or fails: a full phone must never give a cut-off file. */
export function writeAll(handle: Handle, data: Uint8Array, at: number) {
  let written = 0
  try { written = handle.write(data, { at }) } catch (error) { throw new CleanError(msg('web.clean.nospace'), String(error)) }
  if (written !== data.length) throw new CleanError(msg('web.clean.nospace'), `${written} of ${data.length} bytes at ${at}`)
}

export interface DiskFile {
  handle: Handle
  /** Closes it for writing and returns it as a normal file that is read from the disk when needed. */
  finish(name: string, type: string): Promise<{ file: File; diskId: string | null }>
  discard(): Promise<void>
}

export async function createDiskFile(): Promise<DiskFile> {
  let dir: FileSystemDirectoryHandle
  let entry: FileSystemFileHandle
  let handle: Handle & { flush(): void; close(): void }
  const id = crypto.randomUUID()
  try {
    dir = await directory()
    entry = await dir.getFileHandle(id, { create: true })
    // Only workers have this method, so the types of a page do not know it.
    handle = await (entry as unknown as { createSyncAccessHandle(): Promise<typeof handle> }).createSyncAccessHandle()
  } catch { return memoryFile() }
  return {
    handle,
    async finish(name, type) {
      handle.flush()
      handle.close()
      const file = await entry.getFile()
      return { file: new File([file], name, { type, lastModified: Date.now() }), diskId: id }
    },
    async discard() {
      try { handle.close() } catch { /* already closed */ }
      await dir.removeEntry(id).catch(() => {})
    },
  }
}

function memoryFile(): DiskFile {
  let data = new Uint8Array(1 << 20)
  let size = 0
  return {
    handle: {
      read(buffer, { at }) {
        const part = data.subarray(at, Math.min(size, at + buffer.length))
        buffer.set(part)
        return part.length
      },
      write(buffer, { at }) {
        const end = at + buffer.length
        if (end > data.length) {
          const larger = new Uint8Array(Math.max(end, data.length * 2))
          larger.set(data.subarray(0, size))
          data = larger
        }
        data.set(buffer, at)
        size = Math.max(size, end)
        return buffer.length
      },
      truncate(value) { size = value },
    },
    finish: (name, type) => Promise.resolve({ file: new File([data.subarray(0, size)], name, { type, lastModified: Date.now() }), diskId: null }),
    discard: () => { data = new Uint8Array(0); return Promise.resolve() },
  }
}

/** Keeps a finished result on the disk instead of in memory. */
export async function storeResult(content: Uint8Array | Blob, name: string, type: string): Promise<{ file: File; diskId: string | null }> {
  const disk = await createDiskFile()
  try {
    if (content instanceof Uint8Array) writeAll(disk.handle, content, 0)
    else {
      const step = 8 << 20
      for (let at = 0; at < content.size; at += step) writeAll(disk.handle, new Uint8Array(await content.slice(at, at + step).arrayBuffer()), at)
    }
    return await disk.finish(name, type)
  } catch (error) {
    await disk.discard()
    throw error
  }
}
