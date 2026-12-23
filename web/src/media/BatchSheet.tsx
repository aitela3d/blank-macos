import { useState } from 'react'
import { Button, Notice, Segments, Sheet } from '../app/kit'
import { L } from '../app/loc'
import { validateBatch, type BatchProblem } from '../engine/args'
import type { BatchValues } from '../engine/types'
import { media } from './model'

const names = ['make', 'model', 'lens', 'exposureTime', 'fNumber', 'iso', 'focalLength', 'author'] as const
const problems: Record<BatchProblem, string> = { exposure: 'exposure', fNumber: 'fnumber', iso: 'iso', focalLength: 'focal', shift: 'shift' }

/** Batch edit of date, camera, lens, exposure and author. Empty fields are not written. */
export function BatchSheet({ onClose }: { onClose: () => void }) {
  const [mode, setMode] = useState<BatchValues['dateMode']>('none')
  const [date, setDate] = useState(() => { const now = new Date(); now.setMinutes(now.getMinutes() - now.getTimezoneOffset()); return now.toISOString().slice(0, 19) })
  const [hours, setHours] = useState(1)
  const [fields, setFields] = useState<Partial<Record<(typeof names)[number], string>>>({})
  const [problem, setProblem] = useState<BatchProblem | null>(null)
  const filled = Object.fromEntries(Object.entries(fields).filter(([, value]) => value.trim() !== ''))
  const apply = () => {
    const [day, time = '00:00'] = date.split('T')
    const values: BatchValues = { dateMode: mode, date: `${day!.replaceAll('-', ':')} ${time.length === 5 ? `${time}:00` : time.slice(0, 8)}`, shiftHours: hours, ...filled }
    const found = validateBatch(values)
    setProblem(found)
    if (found) return
    onClose()
    void media.process({ kind: 'batch', values })
  }
  return (
    <Sheet title={L('batch.title')} onClose={onClose} footer={<Button kind="accent" disabled={mode === 'none' && Object.keys(filled).length === 0} onClick={apply}>{L('batch.apply')}</Button>}>
      <p className="muted">{L('web.batch.subtitle', media.items.length)}</p>
      <h3 className="caption">{L('batch.date')}</h3>
      <Segments label={L('batch.date')} value={mode} onChange={setMode} options={[['none', L('batch.date.none')], ['set', L('batch.date.set')], ['shift', L('batch.date.shift')]]} />
      {mode === 'set' && <input className="field" type="datetime-local" step={1} value={date} aria-label={L('batch.date.value')} onChange={(event) => { if (event.target.value) setDate(event.target.value) }} />}
      {mode === 'shift' && (
        <div className="card"><div className="row"><span className="grow">{L('batch.shift.hours', hours)}</span>
          <Button small label="−" onClick={() => setHours(hours - 1)}>−</Button><Button small label="+" onClick={() => setHours(hours + 1)}>+</Button></div></div>
      )}
      <h3 className="caption">{L('batch.fields')}</h3>
      {names.map((name) => (
        <label key={name} className="stack" style={{ gap: 4 }}><small>{L(`batch.field.${name}`)}</small>
          <input className="field" value={fields[name] ?? ''} placeholder={L(`batch.placeholder.${name}`)} autoComplete="off" autoCorrect="off" spellCheck={false}
            inputMode={name === 'iso' ? 'numeric' : 'text'} onChange={(event) => setFields({ ...fields, [name]: event.target.value })} /></label>
      ))}
      {problem && <Notice kind="error">{L(`batch.error.${problems[problem]}`)}</Notice>}
      <small>{L('web.batch.hint')}</small>
    </Sheet>
  )
}
