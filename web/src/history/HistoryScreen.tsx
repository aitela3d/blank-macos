import { useEffect, useState } from 'react'
import { Button, dialogs, Empty, Progress } from '../app/kit'
import { Icon } from '../app/icons'
import { L, locale, sourceTitle } from '../app/loc'
import { useModel } from '../app/observable'
import { back, open } from '../app/router'
import { copyValue, shareFiles } from '../app/share'
import { account, dollars } from '../text/account'
import { history, type Entry } from './history'

const when = (entry: Entry) => new Date(entry.date).toLocaleString(locale(), { day: 'numeric', month: 'long', hour: '2-digit', minute: '2-digit' })
const meta = (entry: Entry) => `${L('history.meta', entry.words, dollars(entry.cost, 3))} · ${entry.models.map(account.name).join(' + ')}`

export function HistoryScreen({ id }: { id?: string }) {
  const model = useModel(history)
  const entry = model.entries.find((item) => item.id === id)
  if (entry) return <EntryPage entry={entry} />
  const clear = async () => {
    if (await dialogs.ask(L('history.clear'), L('history.clear.confirm'), L('history.clear'), true)) await model.clear().catch(() => dialogs.toast(L('web.storage.failed')))
  }
  return (
    <main className="screen">
      <header><h1>{L('tab.history')}</h1>{model.entries.length > 0 && <Button kind="plain" icon="trash" label={L('history.clear')} onClick={() => void clear()} />}</header>
      {!model.isLoaded ? <Progress value={null} /> : model.entries.length === 0
        ? <Empty icon="history" title={L('history.empty.title')} hint={L('history.empty.hint')} />
        : <div className="card">{model.entries.map((item) => (
            <button key={item.id} type="button" className="row entry" onClick={() => { open(`history/${item.id}`); scrollTo(0, 0) }}>
              <span className="grow"><span className="name">{sourceTitle(item.name)}</span><small>{when(item)} · {L('history.meta', item.words, dollars(item.cost, 3))}</small><small className="preview">{item.preview}</small></span>
              <Icon name="next" size={18} />
            </button>))}</div>}
    </main>
  )
}

function EntryPage({ entry }: { entry: Entry }) {
  useModel(account)
  const [text, setText] = useState<string | null>(null)
  useEffect(() => { void history.text(entry).then(setText) }, [entry])
  const share = () => {
    if (text === null) return
    void shareFiles([new File([text], `${sourceTitle(entry.name).replace(/\.[^.]*$/, '') || 'text'}.txt`, { type: 'text/plain' })])
  }
  return (
    <main className="screen with-actions">
      <header><Button kind="plain" icon="back" label={L('web.back')} onClick={() => back('history')} /><h1 className="long">{sourceTitle(entry.name)}</h1>
        <Button kind="plain" icon="trash" label={L('history.delete')} onClick={() => { back('history'); void history.remove(entry).catch(() => dialogs.toast(L('web.storage.failed'))) }} /></header>
      <div className="stack">
        <small>{when(entry)}<br />{meta(entry)}</small>
        {text === null ? <Progress value={null} /> : <div className="prose">{text.split('\n\n').map((paragraph, i) => <p key={i} className="lines">{paragraph}</p>)}</div>}
      </div>
      <div className="actions"><div className="line">
        <Button wide icon="copy" disabled={text === null} onClick={() => { if (text !== null) void copyValue(text) }}>{L('history.copy')}</Button>
        <Button icon="share" label={L('web.share.one')} disabled={text === null} onClick={share} />
      </div></div>
    </main>
  )
}
