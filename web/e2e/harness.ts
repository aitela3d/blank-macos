// Page used by the engine tests only (not part of the app): runs real files through the engine worker.
import { Engine } from '../src/engine/client'
import { FieldDictionary, type Packed } from '../src/engine/field-names'
import type { Metadata, Task } from '../src/engine/types'
import { informativeFields } from '../src/engine/types'
import packed from '../src/generated/fields.json'
import { drawSVG } from '../src/media/svg-check'

const engine = new Engine()
const load = async (url: string, name: string) => new File([await (await fetch(url)).blob()], name)
const dictionary = new FieldDictionary(packed as unknown as Packed)
/** Fields and remarks that have no Russian words (names invented by the author of the file stay as they are). */
const unknown = ({ fields, warnings }: Metadata) => [
  ...fields.filter((f) => !f.group.endsWith('-Custom') && dictionary.known(f, 'ru') === null).map((f) => `${f.group}:${f.name}`),
  ...warnings.filter((warning) => dictionary.remark(warning, 'ru') === null)]
const brief = (metadata: Metadata | null) => metadata && {
  fields: informativeFields(metadata).map((f) => `${f.source}|${f.group}:${f.name}=${f.value.slice(0, 200)}`), gps: metadata.gps, all: metadata.fields.length, unknown: unknown(metadata),
}
const base64 = async (file: File) => new Promise<string>((resolve) => {
  const reader = new FileReader()
  reader.onload = () => resolve(String(reader.result).split(',')[1] ?? '')
  reader.readAsDataURL(file)
})
export const harness = {
  async text(url: string, name: string) {
    const started = performance.now()
    const { document, pictures } = await engine.importText(await load(url, name))
    return { ms: Math.round(performance.now() - started), pictures: pictures.length, blocks: document.blocks.map(({ role, text, rewritable }) => ({ role, text, rewritable })) }
  },
  async read(url: string, name: string) {
    const [result] = await engine.read([await load(url, name)])
    return result?.ok ? brief(result.metadata) : result
  },
  async run(url: string, name: string, task: Task, withFile = true) {
    const file = await load(url, name)
    const started = performance.now()
    const [read] = await engine.read([file])
    const readMs = Math.round(performance.now() - started)
    if (!read?.ok) return { error: read?.error ?? 'nothing' }
    const stages: string[] = []
    let resolved = task
    if (task.kind === 'edit') {
      const field = read.metadata.fields.find((f) => f.group === task.field.group && f.name === task.field.name)
      if (!field) return { error: `no field ${task.field.group}:${task.field.name}`, before: brief(read.metadata) }
      resolved = { ...task, field }
    }
    if (task.kind === 'convert' && name.endsWith('.svg')) resolved = { ...task, drawing: await drawSVG(file) ?? undefined }
    const processStarted = performance.now()
    const result = await engine.process(file, resolved, read.metadata, (stage) => stages.push(stage))
    const ms = Math.round(performance.now() - processStarted)
    const before = brief(read.metadata)
    if (result.status !== 'done') return { ...result, before, readMs, ms, stages }
    if (!result.file) return { status: 'unchanged', notes: result.notes.map((n) => n.key), before, after: brief(result.remaining), readMs, ms, stages }
    return { status: 'done', size: result.file.size, name: result.file.name, type: result.file.type, disk: result.diskId !== null,
      notes: result.notes.map((n) => n.key), before, after: brief(result.remaining), readMs, ms, stages,
      data: withFile ? await base64(result.file) : null }
  },
}
Object.assign(window, { harness })
