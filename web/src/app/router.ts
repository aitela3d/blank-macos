import { useSyncExternalStore } from 'react'

/** Address after "#": #/media, #/media/12, #/text, #/history/<id>, #/settings, #/settings/models. */
const subscribe = (listener: () => void) => { addEventListener('hashchange', listener); return () => removeEventListener('hashchange', listener) }
export const useRoute = () => useSyncExternalStore(subscribe, () => location.hash.replace(/^#\/?/, '')).split('/')

let depth = 0
/** Opens a page inside a tab; "back" returns to the list. */
export function open(path: string) { depth++; location.hash = `#/${path}` }
export function back(fallback: string) {
  if (depth > 0) { depth--; history.back() } else location.replace(`#/${fallback}`)
}
/** Switching tabs does not fill the history. */
export function switchTab(tab: string) { depth = 0; location.replace(`#/${tab}`) }
