import { useEffect, useRef, useState, type ReactNode } from 'react'
import { Icon, type IconName } from './icons'
import { L } from './loc'
import { Observable, useModel } from './observable'

export function Button({ children, onClick, kind = 'secondary', icon, disabled, wide, small, label }: {
  children?: ReactNode; onClick: () => void; kind?: 'accent' | 'secondary' | 'plain' | 'danger'; icon?: IconName; disabled?: boolean; wide?: boolean; small?: boolean; label?: string
}) {
  return (
    <button type="button" className={`button ${kind}${wide ? ' wide' : ''}${small ? ' small' : ''}${children ? '' : ' icon-only'}`} disabled={disabled}
      onClick={onClick} aria-label={label}>
      {icon && <Icon name={icon} size={small ? 18 : 22} />}{children && <span>{children}</span>}
    </button>
  )
}

export function Switch({ label, hint, value, onChange, disabled }: { label: string; hint?: string; value: boolean; onChange: (value: boolean) => void; disabled?: boolean }) {
  return (
    <label className="row switch-row">
      <span className="grow"><span>{label}</span>{hint && <small>{hint}</small>}</span>
      <input type="checkbox" role="switch" checked={value} disabled={disabled} onChange={(event) => onChange(event.target.checked)} />
    </label>
  )
}

export function Segments<T extends string>({ value, options, onChange, label }: { value: T; options: [T, string][]; onChange: (value: T) => void; label: string }) {
  return (
    <div className="segments" role="radiogroup" aria-label={label}>
      {options.map(([id, title]) => (
        <button key={id} type="button" role="radio" aria-checked={id === value} className={id === value ? 'on' : ''} onClick={() => onChange(id)}>{title}</button>
      ))}
    </div>
  )
}

export function Progress({ value }: { value: number | null }) {
  return <div className={`progress${value === null ? ' endless' : ''}`} role="progressbar" aria-valuenow={value === null ? undefined : Math.round(value * 100)}>
    <i style={value === null ? undefined : { width: `${Math.max(2, value * 100)}%` }} /></div>
}

/** Panel from the bottom edge. */
export function Sheet({ title, onClose, children, footer }: { title: string; onClose: () => void; children: ReactNode; footer?: ReactNode }) {
  const panel = useRef<HTMLDivElement>(null)
  useEffect(() => {
    const before = document.activeElement
    panel.current?.focus()
    const onKey = (event: KeyboardEvent) => { if (event.key === 'Escape') onClose() }
    addEventListener('keydown', onKey)
    document.body.classList.add('has-sheet')
    return () => {
      removeEventListener('keydown', onKey)
      document.body.classList.remove('has-sheet')
      if (before instanceof HTMLElement) before.focus({ preventScroll: true })
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])
  return (
    <div className="shade" onClick={(event) => { if (event.target === event.currentTarget) onClose() }}>
      <div className="sheet" role="dialog" aria-modal="true" aria-label={title} tabIndex={-1} ref={panel}>
        <header><h2>{title}</h2><Button kind="plain" icon="close" label={L('common.close')} onClick={onClose} /></header>
        <div className="sheet-body">{children}</div>
        {footer && <footer>{footer}</footer>}
      </div>
    </div>
  )
}

export function MenuRow({ icon, title, hint, onClick, danger, disabled }: { icon: IconName; title: string; hint?: string; onClick: () => void; danger?: boolean; disabled?: boolean }) {
  return (
    <button type="button" className={`row menu-row${danger ? ' danger' : ''}`} onClick={onClick} disabled={disabled}>
      <Icon name={icon} /><span className="grow"><span>{title}</span>{hint && <small>{hint}</small>}</span>
    </button>
  )
}

export function Details({ text }: { text: string }) {
  if (!text.trim()) return null
  return <details className="details"><summary>{L('common.details')}</summary><pre>{text}</pre></details>
}

export function Notice({ kind, children }: { kind: 'error' | 'warning' | 'success' | 'info'; children: ReactNode }) {
  return <div className={`notice ${kind}`} role={kind === 'error' ? 'alert' : undefined}>
    {kind !== 'info' && <Icon name={kind === 'success' ? 'seal' : 'warning'} size={20} />}<div className="grow">{children}</div></div>
}

export function Empty({ icon, title, hint, children }: { icon: IconName; title: string; hint?: string; children?: ReactNode }) {
  return <div className="empty"><Icon name={icon} size={44} /><h2>{title}</h2>{hint && <p>{hint}</p>}{children}</div>
}

// MARK: Short messages and questions

class Dialogs extends Observable {
  message = ''
  question: { title: string; text: string; action: string; danger: boolean; answer: (yes: boolean) => void } | null = null
  private timer = 0

  toast(message: string) {
    this.message = message
    clearTimeout(this.timer)
    this.timer = window.setTimeout(() => { this.message = ''; this.changed() }, 3500)
    this.changed()
  }

  ask(title: string, text: string, action: string, danger = false): Promise<boolean> {
    this.question?.answer(false)
    return new Promise((resolve) => {
      this.question = { title, text, action, danger, answer: (yes) => { this.question = null; this.changed(); resolve(yes) } }
      this.changed()
    })
  }
}
export const dialogs = new Dialogs()

export function DialogLayer() {
  const { message, question } = useModel(dialogs)
  return (
    <>
      {question && (
        <Sheet title={question.title} onClose={() => question.answer(false)} footer={<>
          <Button onClick={() => question.answer(false)}>{L('common.cancel')}</Button>
          <Button kind={question.danger ? 'danger' : 'accent'} onClick={() => question.answer(true)}>{question.action}</Button>
        </>}><p className="question">{question.text}</p></Sheet>
      )}
      <div className="toast-area" aria-live="polite">{message && <div className="toast">{message}</div>}</div>
    </>
  )
}

/** Text that is saved when the person leaves the field. */
export function TextField({ value, onCommit, placeholder, type = 'text', inputMode, label, multiline }: {
  value: string; onCommit: (value: string) => void; placeholder?: string; type?: string; inputMode?: 'decimal' | 'numeric' | 'text'; label: string; multiline?: boolean
}) {
  const [draft, setDraft] = useState(value)
  useEffect(() => setDraft(value), [value])
  const common = {
    className: 'field', value: draft, placeholder, 'aria-label': label, autoCapitalize: 'off', autoCorrect: 'off', spellCheck: false,
    onBlur: () => { if (draft !== value) onCommit(draft) },
  }
  return multiline
    ? <textarea {...common} rows={10} onChange={(event) => setDraft(event.target.value)} />
    : <input {...common} type={type} inputMode={inputMode} autoComplete="off" onChange={(event) => setDraft(event.target.value)}
        onKeyDown={(event) => { if (event.key === 'Enter') event.currentTarget.blur() }} />
}
