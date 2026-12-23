import { registerSW } from 'virtual:pwa-register'
import { saveTools, toolsSaved } from '../engine/tools'
import { Observable } from './observable'

const HOUR = 3_600_000

/** A new version waits until the person agrees: work in progress is never interrupted. */
class Updates extends Observable {
  install: (() => void) | null = null
  /** The app and its tools are on the phone: everything but the Text tab's requests works without the internet. */
  offlineReady = false
  /** The part of the tools that is downloaded, 0–1; null when nothing is being downloaded. */
  saving: number | null = null

  register() {
    if (!('serviceWorker' in navigator)) return
    void navigator.serviceWorker.ready.then(async () => {
      await this.checkTools()
      // An app on the Home Screen should work anywhere from its first day; a page in Safari waits for the first file.
      if (!this.offlineReady && matchMedia('(display-mode: standalone)').matches) await this.save()
    })
    const update = registerSW({
      onNeedRefresh: () => { this.install = () => void update(true); this.changed() },
      onRegisteredSW: (_url, registration) => {
        if (!registration) return
        // Safari does not look for a new version when the app starts, and an app on the Home Screen can also
        // live in memory for weeks without a single real start.
        let checked = 0
        const check = () => {
          if (document.visibilityState !== 'visible' || Date.now() - checked < HOUR) return
          checked = Date.now()
          void registration.update().catch(() => {})
        }
        check()
        document.addEventListener('visibilitychange', check)
      },
    })
  }

  async checkTools() {
    if (this.offlineReady) return
    const registration = await navigator.serviceWorker?.getRegistration()
    if (!registration?.active || !(await toolsSaved())) return
    this.offlineReady = true
    this.changed()
  }

  async save() {
    if (this.saving !== null) return
    this.saving = 0
    this.changed()
    try {
      await saveTools((part) => {
        if (this.saving !== null && part - this.saving < 0.01) return
        this.saving = part
        this.changed()
      })
    } catch { /* No internet or no space: the row in Settings stays, and the first file asks again. */ }
    this.saving = null
    await this.checkTools()
    this.changed()
  }
}
export const updates = new Updates()
