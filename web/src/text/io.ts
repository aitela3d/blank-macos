import { mimeOf } from '../engine/formats'
import { msg, type Message } from '../engine/types'
import { readZip, writeZip } from '../engine/zip'
import { exportDocx, loadDocx } from './docx-text'
import { ImportError, sourceOf, type ExportFormat, type Imported, type TextDocument } from './document'
import { exportEpub, loadEpub } from './epub'
import { decodeTextFile, parsePlain, writeMarkdown, writePlain } from './plain'
import { newDocx, type Picture } from './writers'

/** Opening and saving texts; runs in the background worker. */
export async function importText(file: File): Promise<Imported> {
  const source = sourceOf(file.name)
  if (!source) throw new ImportError(msg('text.error.format'))
  const data = new Uint8Array(await file.arrayBuffer())
  let result: Imported
  try {
    if (source === 'pdf') result = await (await import('./pdf-text')).loadPDF(data, file.name)
    else if (source === 'docx') result = { document: loadDocx(readZip(data), file.name), original: new Blob([data]), pictures: [] }
    else if (source === 'epub') result = { document: loadEpub(readZip(data), file.name), original: new Blob([data]), pictures: [] }
    else result = { document: { source, sourceName: file.name, blocks: parsePlain(decodeTextFile(data), source === 'md'), warnings: [] }, original: null, pictures: [] }
  } catch (error) {
    if (error instanceof ImportError) throw error
    throw new ImportError(msg('text.error.import'), String(error))
  }
  if (!result.document.blocks.some((block) => block.rewritable)) throw new ImportError(msg('text.error.empty'))
  return result
}

export async function exportText(document: TextDocument, format: ExportFormat, original: Blob | null, pictures: Blob[]): Promise<{ file: File; note: Message | null }> {
  const parts = async () => readZip(new Uint8Array(await original!.arrayBuffer()))
  let data: Uint8Array | string
  let note: Message | null = null
  if (format === 'txt') data = writePlain(document)
  else if (format === 'md') data = writeMarkdown(document)
  else if (format === 'pdf') {
    const { data: pdf, missing } = await (await import('./pdf-writer')).writePDF(document)
    data = pdf
    if (missing) note = msg('web.pdf.missing', missing)
  } else if (format === 'epub') {
    if (!original || document.source !== 'epub') throw new ImportError(msg('text.error.export'))
    data = writeZip(exportEpub(await parts(), document))
  } else if (original && document.source === 'docx') data = writeZip(exportDocx(await parts(), document))
  else data = writeZip(newDocx(document, await Promise.all(pictures.map(measure))))
  const base = document.sourceName.replace(/\.[^.]*$/, '') || 'text'
  const type = { txt: 'text/plain', md: 'text/markdown', epub: 'application/epub+zip', pdf: 'application/pdf', docx: mimeOf('docx') }[format]
  return { file: new File([data as BlobPart], `${base}.${format}`, { type }), note }
}

async function measure(blob: Blob): Promise<Picture | null> {
  try {
    const bitmap = await createImageBitmap(blob)
    const { width, height } = bitmap
    bitmap.close()
    return { data: new Uint8Array(await blob.arrayBuffer()), width, height }
  } catch { return null }
}
