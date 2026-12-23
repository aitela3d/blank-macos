/** The app's own database on the phone. The address is shared with other apps, hence the name. */
const stores = ['work', 'history', 'texts', 'cache'] as const
export type Store = (typeof stores)[number]

let opening: Promise<IDBDatabase> | null = null

function connect(): Promise<IDBDatabase> {
  opening ??= new Promise<IDBDatabase>((resolve, reject) => {
    const request = indexedDB.open('blank', 1)
    request.onupgradeneeded = () => { for (const name of stores) request.result.createObjectStore(name) }
    request.onsuccess = () => {
      const database = request.result
      // Safari closes the connection when the app sleeps for long; it is opened again on the next call.
      database.onclose = () => { opening = null }
      database.onversionchange = () => { database.close(); opening = null }
      resolve(database)
    }
    request.onerror = () => reject(request.error ?? new Error('IndexedDB'))
    request.onblocked = () => reject(new Error('IndexedDB is blocked'))
  }).catch((error: unknown) => { opening = null; throw error })
  return opening
}

async function run<T>(store: Store | Store[], mode: IDBTransactionMode, work: (transaction: IDBTransaction) => IDBRequest<T> | void): Promise<T | undefined> {
  const attempt = async () => {
    const database = await connect()
    return new Promise<T | undefined>((resolve, reject) => {
      const transaction = database.transaction(store, mode)
      const request = work(transaction)
      transaction.oncomplete = () => resolve(request ? request.result : undefined)
      transaction.onabort = transaction.onerror = () => reject(transaction.error ?? new Error('IndexedDB'))
    })
  }
  try { return await attempt() } catch (error) {
    if (error instanceof DOMException && error.name === 'QuotaExceededError') throw error
    opening = null
    return attempt()
  }
}

export const db = {
  get: <T>(store: Store, key: string) => run<T>(store, 'readonly', (t) => t.objectStore(store).get(key) as IDBRequest<T>),
  all: async <T>(store: Store) => (await run<T[]>(store, 'readonly', (t) => t.objectStore(store).getAll() as IDBRequest<T[]>)) ?? [],
  put: (store: Store, key: string, value: unknown) => run(store, 'readwrite', (t) => { t.objectStore(store).put(value, key) }),
  clear: (...names: Store[]) => run(names, 'readwrite', (t) => { for (const name of names) t.objectStore(name).clear() }),
  /** Several changes that happen together or not at all. */
  write: (names: Store[], work: (store: (name: Store) => IDBObjectStore) => void) => run(names, 'readwrite', (t) => work((name) => t.objectStore(name))),
}
