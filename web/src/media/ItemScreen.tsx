import { useState } from 'react'
import { Icon } from '../app/icons'
import { Button, Details, MenuRow, Notice, Progress, Sheet } from '../app/kit'
import { dictionary, groupName } from '../app/fields'
import { fileSize, L, LM } from '../app/loc'
import { useModel } from '../app/observable'
import { back } from '../app/router'
import { copyValue } from '../app/share'
import { capability } from '../engine/editor'
import { kindOf, labelOf } from '../engine/formats'
import type { Category, Field, GPS } from '../engine/types'
import { informativeFields } from '../engine/types'
import { settings } from '../settings/settings'
import { ConvertSheet } from './ConvertSheet'
import { Download } from './MediaScreen'
import { media, type Item } from './model'

export function ItemScreen({ id }: { id: number }) {
  useModel(settings)
  const model = useModel(media)
  useModel(dictionary)
  const [selected, setSelected] = useState<Field | null>(null)
  const [converting, setConverting] = useState(false)
  const item = model.item(id)
  if (!item) return <main className="screen"><header><Button kind="plain" icon="back" label={L('web.back')} onClick={() => back('media')} /><h1>{L('tab.media')}</h1></header></main>
  const { metadata } = item
  const fields = metadata ? informativeFields(metadata) : []
  const busy = model.isRunning || model.isReading
  const section = (title: string, category: Category) => <Section title={title} fields={metadata?.fields.filter((f) => f.category === category) ?? []} technical={category === 2} onSelect={setSelected} />
  return (
    <main className="screen with-actions">
      <header>
        <Button kind="plain" icon="back" label={L('web.back')} onClick={() => back('media')} />
        <h1 className="long">{item.file.name}</h1>
      </header>
      <div className="stack">
        <small>{labelOf(item.format)} · {fileSize(item.file.size)}</small>
        <Download />
        <JobNotice item={item} />
        {item.readError && item.job.state !== 'failed' && <Notice kind="error"><p>{L('media.error.read')}</p><p className="muted">{L('media.error.read.hint')}</p><Details text={item.readError} /></Notice>}
        {!metadata && !item.readError && <><span className="muted">{L('media.reading')}</span><Progress value={null} /></>}
        {metadata && (
          <>
            {fields.length === 0
              ? <div className="summary ok"><Icon name="seal" />{L('media.zero.fields')}</div>
              : <div className="summary">{L('media.fields.with.info', fields.length)}{fields.some((f) => f.isAI) && <span className="badge" title={L('media.ai.help')}>{L('media.ai.badge')}</span>}</div>}
            {metadata.gps && <GPSCard gps={metadata.gps} />}
            {metadata.warnings.map((warning, i) => <small className="tertiary" key={i}>{dictionary.remark(warning)}</small>)}
            {section(L('media.section.important'), 0)}
            {section(L('media.section.secondary'), 1)}
            {section(L('media.section.technical'), 2)}
          </>
        )}
        <div className="card">
          {kindOf(item.source?.format ?? item.format) !== 'document' && <MenuRow icon="convert" title={L('convert.title')} disabled={busy || !metadata} onClick={() => setConverting(true)} />}
          {item.file !== item.original && <MenuRow icon="undo" title={L('web.restore')} hint={L('web.restore.hint')} disabled={busy} onClick={() => model.restore(item)} />}
          <MenuRow icon="trash" title={L('media.remove.from.list')} disabled={busy} onClick={() => { back('media'); model.remove(item) }} />
        </div>
      </div>
      <div className="actions">
        {(item.job.state === 'done' || item.file !== item.original) && <Button kind="accent" wide icon="share" disabled={busy} onClick={() => void model.share([item])}>{L('web.share.one')}</Button>}
        <div className="line">
          <Button wide kind={item.file === item.original ? 'accent' : 'secondary'} disabled={busy || !metadata} onClick={() => void model.process({ kind: 'clean', preset: 'boom' }, item)}>{L('media.boom')}</Button>
          <Button wide disabled={busy || !metadata} onClick={() => void model.process({ kind: 'clean', preset: 'gpsOnly' }, item)}>{L('media.preset.gps')}</Button>
        </div>
      </div>
      {converting && <ConvertSheet items={[item]} only={item} onClose={() => setConverting(false)} />}
      {selected && <FieldSheet item={item} field={selected} busy={busy} onClose={() => setSelected(null)} />}
    </main>
  )
}

function JobNotice({ item }: { item: Item }) {
  const { job } = item
  switch (job.state) {
    case 'running': return <><span className="muted">{L(`media.stage.${job.stage}`)}</span><Progress value={null} /></>
    case 'done': return job.notes.length ? <Notice kind="info">{job.notes.map((note) => <p key={note.key}>{LM(note)}</p>)}</Notice> : null
    case 'skipped': return <Notice kind="warning"><p>{LM(job.reason)}</p></Notice>
    case 'failed': return <Notice kind="error"><p>{LM(job.reason)}</p><Details text={job.details} /></Notice>
    default: return null
  }
}

function GPSCard({ gps }: { gps: GPS }) {
  const text = `${gps.latitude.toFixed(5)}, ${gps.longitude.toFixed(5)}`
  return (
    <div className="card"><div className="row place">
      <span className="gps"><Icon name="pin" /></span>
      <span className="grow"><small>{L('media.gps.title')}</small><span className="coordinates">{text}</span></span>
      <a className="button secondary small" href={`https://maps.apple.com/?ll=${gps.latitude},${gps.longitude}&q=${gps.latitude},${gps.longitude}`} target="_blank" rel="noreferrer noopener"
        aria-label={L('media.open.maps')} style={{ textDecoration: 'none', color: 'inherit' }}>{L('web.open.maps')}</a>
    </div></div>
  )
}

function Section({ title, fields, technical, onSelect }: { title: string; fields: Field[]; technical: boolean; onSelect: (field: Field) => void }) {
  const [open, setOpen] = useState(!technical)
  if (fields.length === 0) return null
  return (
    <section className="stack">
      {technical
        ? <button type="button" className="row card" aria-expanded={open} onClick={() => setOpen(!open)}>
            <span className="grow"><span>{title}: {fields.length}</span><small>{L('media.technical.hint')}</small></span>
            <span style={{ transform: open ? 'rotate(90deg)' : 'none', display: 'flex' }}><Icon name="next" size={20} /></span></button>
        : <h3 className="caption">{title} · {fields.length}</h3>}
      {open && <div className="card">{fields.map((field) => (
        <button type="button" key={`${field.source}:${field.group}:${field.name}:${field.index}`} className={`meta${technical ? ' technical' : ''}`} onClick={() => onSelect(field)}>
          <span className="key">{dictionary.name(field)}{field.isAI && <span className="badge">{L('media.ai.badge')}</span>}<span className="group">{groupName(field.group)}</span></span>
          <span className="content">{field.value.length > 300 ? `${field.value.slice(0, 300)}…` : dictionary.value(field)}</span>
        </button>
      ))}</div>}
    </section>
  )
}

/** The whole value and what can be done with it. */
function FieldSheet({ item, field, busy, onClose }: { item: Item; field: Field; busy: boolean; onClose: () => void }) {
  const can = capability(field, item.format)
  const [draft, setDraft] = useState<string | null>(null)
  const act = (action: { kind: 'delete' } | { kind: 'set'; value: string }) => { onClose(); void media.process({ kind: 'edit', field, action }, item) }
  const value = draft?.trim() ?? ''
  return (
    <Sheet title={dictionary.name(field)} onClose={onClose} footer={draft === null ? undefined : <>
      <Button onClick={() => setDraft(null)}>{L('common.cancel')}</Button>
      <Button kind="accent" disabled={!value || value === field.value} onClick={() => act({ kind: 'set', value })}>{L('common.save')}</Button>
    </>}>
      <small className="origin">{field.group}: {field.name}</small>
      {draft === null
        ? <div className="card pad"><span className="meta content" style={{ padding: 0 }}>{dictionary.value(field).slice(0, 20_000)}</span></div>
        : <TextFieldLive value={draft} onChange={setDraft} label={dictionary.name(field)} />}
      {draft === null && (
        <div className="card">
          <MenuRow icon="copy" title={L('web.copy')} onClick={() => void copyValue(dictionary.value(field))} />
          {can.canEdit && <MenuRow icon="edit" title={L('edit.field.edit')} disabled={busy} onClick={() => setDraft(field.value)} />}
          {can.canDelete && <MenuRow icon="trash" danger title={L('edit.field.delete')} disabled={busy} onClick={() => act({ kind: 'delete' })} />}
        </div>
      )}
    </Sheet>
  )
}

function TextFieldLive({ value, onChange, label }: { value: string; onChange: (value: string) => void; label: string }) {
  return <textarea className="field" rows={3} aria-label={label} value={value} autoFocus autoCapitalize="off" spellCheck={false} onChange={(event) => onChange(event.target.value)} />
}
