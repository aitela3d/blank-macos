import * as pdfjs from 'pdfjs-dist/legacy/build/pdf.min.mjs'
// Makes pdf.js work in this thread (it is already a background worker).
import * as pdfWorker from 'pdfjs-dist/legacy/build/pdf.worker.min.mjs'

;(globalThis as unknown as { pdfjsWorker: unknown }).pdfjsWorker = pdfWorker

export interface PDFTextItem { str: string; transform: number[]; width: number; height: number; hasEOL: boolean; fontName: string }

/** Opens a PDF for reading only; throws when it is damaged or needs a password. */
export async function openPDF(data: Uint8Array) {
  const task = pdfjs.getDocument({
    data: data.slice(), useSystemFonts: false, disableFontFace: true, verbosity: 0, stopAtErrors: false,
    // Tables for Chinese, Japanese and Korean fonts; loaded only when a file needs them.
    useWorkerFetch: true, cMapUrl: `${import.meta.env.BASE_URL}cmaps/`, cMapPacked: true,
    // Helvetica, Times… that a file uses without carrying them; without these the pages are compared with a stand-in font.
    standardFontDataUrl: `${import.meta.env.BASE_URL}pdf-fonts/`,
  })
  const document = await task.promise
  return { document, close: () => task.destroy() }
}
