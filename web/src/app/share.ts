import { dialogs } from './kit'
import { L } from './loc'

/** Opens the system panel: "Save Images", "Save to Files", AirDrop… Must be called directly after a tap. */
export async function shareFiles(files: File[]) {
  if (navigator.canShare?.({ files })) {
    try { await navigator.share({ files }) } catch (error) {
      if (error instanceof DOMException && error.name === 'AbortError') return // the person closed the panel
      dialogs.toast(L('web.share.failed'))
    }
    return
  }
  // A browser without sharing of files: normal downloads.
  for (const file of files) {
    const link = document.createElement('a')
    link.href = URL.createObjectURL(file)
    link.download = file.name
    link.click()
    setTimeout(() => URL.revokeObjectURL(link.href), 60_000)
  }
}

export async function copyValue(text: string) {
  try { await navigator.clipboard.writeText(text); dialogs.toast(L('common.copied')) } catch { dialogs.toast(L('web.copy.failed')) }
}
