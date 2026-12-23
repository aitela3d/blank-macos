import { useSyncExternalStore } from 'react'

/** A tiny observable model: change the fields, then call `changed()`; screens that use it are drawn again. */
export class Observable {
  private version = 0
  private readonly listeners = new Set<() => void>()
  protected changed() { this.version++; for (const listener of this.listeners) listener() }
  readonly subscribe = (listener: () => void) => { this.listeners.add(listener); return () => { this.listeners.delete(listener) } }
  readonly snapshot = () => this.version
}

export function useModel<T extends Observable>(model: T): T {
  useSyncExternalStore(model.subscribe, model.snapshot)
  return model
}
