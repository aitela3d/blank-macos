import { useDeferredValue, useEffect, useMemo, useState, type ReactNode } from 'react'
import { Icon } from '../app/icons'
import { Button, dialogs, Notice, Progress, Segments, Switch, TextField } from '../app/kit'
import { decimal, fileSize, L, LM } from '../app/loc'
import { useModel } from '../app/observable'
import { updates } from '../app/pwa'
import { back, open } from '../app/router'
import { toolsSize } from '../engine/tools'
import { account, dollars } from '../text/account'
import { standard } from '../text/prompt'
import { settings, type Values } from './settings'

export function SettingsScreen({ page }: { page?: string }) {
  if (page === 'models') return <Models />
  if (page === 'prompt') return <Prompt />
  if (page === 'stoplists') return <Stoplists />
  if (page === 'licenses') return <Licenses />
  return <Main />
}

function Page({ title, children, action }: { title: string; children: ReactNode; action?: ReactNode }) {
  return <main className="screen"><header><Button kind="plain" icon="back" label={L('web.back')} onClick={() => back('settings')} /><h1 className="long">{title}</h1>{action}</header><div className="stack">{children}</div></main>
}

function Link({ title, hint, value, path }: { title: string; hint?: string; value?: string; path: string }) {
  return <button type="button" className="row" onClick={() => { open(`settings/${path}`); scrollTo(0, 0) }}>
    <span className="grow"><span>{title}</span>{hint && <small>{hint}</small>}</span>{value && <span className="value">{value}</span>}<Icon name="next" size={18} /></button>
}

function Offline() {
  const pwa = useModel(updates)
  useEffect(() => { void pwa.checkTools() }, [pwa])
  if (pwa.offlineReady) return <div className="row"><span className="grow">{L('web.offline')}</span><span className="ok"><Icon name="seal" size={20} /></span></div>
  if (pwa.saving !== null) return <div className="row column"><span className="line"><span className="grow">{L('web.offline.saving')}</span><span className="muted">{Math.round(pwa.saving * 100)}%</span></span><Progress value={pwa.saving} /></div>
  return <div className="row"><span className="grow"><span>{L('web.offline.missing')}</span><small>{L('web.offline.hint', fileSize(toolsSize))}</small></span>
    <Button small onClick={() => void pwa.save()}>{L('web.offline.save')}</Button></div>
}

function Main() {
  const { values } = useModel(settings)
  const model = useModel(account)
  const pwa = useModel(updates)
  const lists = [values.stoplistRU ?? standard.stoplistRU, values.stoplistEN ?? standard.stoplistEN]
  return (
    <main className="screen">
      <header><h1>{L('tab.settings')}</h1></header>
      <div className="stack">
        {pwa.install && <Notice kind="info"><p>{L('web.update')}</p><p><Button small kind="accent" onClick={() => {
          void dialogs.ask(L('web.update'), L('web.update.hint'), L('web.update.install')).then((yes) => { if (yes) pwa.install?.() }) }}>{L('web.update.install')}</Button></p></Notice>}

        <h3 className="caption">{L('settings.language')}</h3>
        <Segments<Values['language']> label={L('settings.language')} value={values.language} onChange={(language) => settings.set({ language })} options={[['ru', 'Русский'], ['en', 'English']]} />

        <h3 className="caption">{L('settings.section.media')}</h3>
        <div className="card">
          <Switch label={L('settings.rename')} hint={L('settings.rename.hint')} value={values.randomNames} onChange={(randomNames) => settings.set({ randomNames })} />
        </div>

        <h3 className="caption">{L('settings.section.openrouter')}</h3>
        <Key />
        <div className="card">
          <Link title={L('settings.models')} hint={L('settings.models.hint', values.favorites.length)} path="models" />
          <label className="row"><span className="grow"><span>{L('settings.limit')}</span><small>{L('settings.limit.hint', dollars(model.spent))}</small></span>
            <span className="short"><TextField label={L('settings.limit')} value={decimal(values.monthlyLimit)} inputMode="decimal" onCommit={(value) => {
              const limit = Number(value.replace(',', '.'))
              settings.set({ monthlyLimit: Number.isFinite(limit) && limit >= 0 ? limit : values.monthlyLimit })
            }} /></span></label>
        </div>

        <h3 className="caption">{L('settings.section.rewrite')}</h3>
        <div className="card">
          <Link title={L('settings.prompt')} hint={L(values.prompt === null ? 'settings.prompt.default' : 'settings.prompt.custom')} path="prompt" />
          <Link title={L('settings.stoplists')} hint={L('web.stoplists.hint', lists[0]!.length, lists[1]!.length)} path="stoplists" />
        </div>

        <h3 className="caption">{L('settings.section.about')}</h3>
        <div className="card">
          <div className="row"><span className="grow"><span>Blank · {L('about.version', __VERSION__)}</span><small>{L('web.about')}</small></span></div>
          <Offline />
          <Link title={L('about.licenses')} path="licenses" />
        </div>
      </div>
    </main>
  )
}

function Key() {
  const { values } = useModel(settings)
  const model = useModel(account)
  const [draft, setDraft] = useState('')
  const save = () => { if (!draft.trim()) return; model.setKey(draft); setDraft(''); void model.checkKey(); if (model.models.length === 0) void model.refresh() }
  const { keyState: state } = model
  return (
    <div className="card">
      <div className="row column">
        <div className="line">
          <input className="field" type="password" value={draft} placeholder={L(model.key ? 'settings.key.saved' : 'settings.key.placeholder')} aria-label={L('settings.key')} autoComplete="off" autoCapitalize="off"
            onChange={(event) => setDraft(event.target.value)} onKeyDown={(event) => { if (event.key === 'Enter') save() }} />
          {draft.trim() && <Button kind="accent" onClick={save}>{L('common.save')}</Button>}
        </div>
        <div className="line">
          <small className={`grow ${state === 'valid' ? 'ok' : state === 'invalid' || state === 'failed' ? 'bad' : ''}`} role="status">
            {!model.key ? L('settings.key.none') : state === 'unknown' ? L('settings.key.stored') : state === 'failed' ? (model.keyError ? LM(model.keyError) : '') : L(`settings.key.${state}`)}</small>
          {model.key && <><Button small disabled={state === 'checking'} onClick={() => void model.checkKey()}>{L('settings.key.check')}</Button>
            <Button small kind="danger" onClick={() => model.setKey('')} label={L('settings.key.remove')}>{L('settings.stoplists.remove')}</Button></>}
        </div>
        <small>{L('web.key.hint')}</small>
      </div>
      <Switch label={L('web.key.dontremember')} value={!values.rememberKey} onChange={(value) => model.setRemember(!value)} />
    </div>
  )
}

// MARK: Models

function Models() {
  const { values } = useModel(settings)
  const model = useModel(account)
  const [query, setQuery] = useState('')
  const [onlyFavorites, setOnlyFavorites] = useState(false)
  const search = useDeferredValue(query.trim().toLowerCase())
  useEffect(() => { if (account.models.length === 0) void account.refresh() }, [])
  const list = useMemo(() => {
    const favorites = new Set(values.favorites)
    const words = search.split(/\s+/).filter(Boolean)
    return model.models.filter((item) => (!onlyFavorites || favorites.has(item.id)) && words.every((word) => `${item.name} ${item.id}`.toLowerCase().includes(word)))
      .sort((a, b) => Number(favorites.has(b.id)) - Number(favorites.has(a.id)))
  }, [model.models, search, onlyFavorites, values.favorites])
  return (
    <Page title={L('settings.models.title')} action={<Button small disabled={model.isLoading} onClick={() => void model.refresh()}>{L('web.refresh')}</Button>}>
      <input className="field" type="search" value={query} placeholder={L('settings.models.search')} aria-label={L('settings.models.search')} autoCorrect="off" autoCapitalize="off" onChange={(event) => setQuery(event.target.value)} />
      <div className="card"><Switch label={L('settings.models.favorites')} value={onlyFavorites} onChange={setOnlyFavorites} /></div>
      {model.isLoading && <Progress value={null} />}
      {model.error && <Notice kind="error"><p>{L('settings.models.error')}</p><p className="muted">{LM(model.error)}</p></Notice>}
      <small>{L('web.models.price')}</small>
      <div className="card">{list.map((item) => {
        const isFavorite = values.favorites.includes(item.id)
        return (
          <button key={item.id} type="button" className="row model" aria-pressed={isFavorite} onClick={() => model.toggleFavorite(item.id)}>
            <span className={isFavorite ? 'starred' : 'tertiary'}><Icon name="star" filled={isFavorite} /></span>
            <span className="grow"><span>{item.name}</span><small>${dollars(item.prompt * 1e6)} / ${dollars(item.completion * 1e6)}</small></span>
          </button>)
      })}</div>
    </Page>
  )
}

// MARK: Prompt and stop-lists

function Prompt() {
  const { values } = useModel(settings)
  const [draft, setDraft] = useState(values.prompt ?? standard.prompt)
  const save = (text: string) => settings.set({ prompt: text.trim() === '' || text === standard.prompt ? null : text })
  const reset = async () => {
    if (await dialogs.ask(L('settings.prompt.reset'), L('web.prompt.reset.confirm'), L('settings.prompt.reset'), true)) { setDraft(standard.prompt); save(standard.prompt) }
  }
  return (
    <Page title={L('settings.prompt.title')}>
      <small>{L('settings.prompt.explain')}</small>
      {!draft.includes('⟦P') && <Notice kind="warning">{L('settings.prompt.warning')}</Notice>}
      <textarea className="field prompt" value={draft} aria-label={L('settings.prompt.title')} spellCheck={false} autoCapitalize="off" onChange={(event) => { setDraft(event.target.value); save(event.target.value) }} />
      {values.prompt !== null && <Button onClick={() => void reset()}>{L('settings.prompt.reset')}</Button>}
    </Page>
  )
}

function Stoplists() {
  const { values } = useModel(settings)
  const [language, setLanguage] = useState<'RU' | 'EN'>(values.language === 'ru' ? 'RU' : 'EN')
  const [draft, setDraft] = useState('')
  const name = `stoplist${language}` as const
  const list = values[name] ?? standard[name]
  const add = () => {
    const phrase = draft.trim().toLowerCase()
    if (phrase && !list.includes(phrase)) settings.set({ [name]: [phrase, ...list] })
    setDraft('')
  }
  const reset = async () => { if (await dialogs.ask(L('settings.stoplists.reset'), L('web.stoplists.reset.confirm'), L('settings.stoplists.reset'), true)) settings.set({ [name]: null }) }
  return (
    <Page title={L('settings.stoplists.title')}>
      <small>{L('settings.stoplists.explain')}</small>
      <Segments label={L('settings.stoplists.title')} value={language} onChange={setLanguage} options={[['RU', 'Русский'], ['EN', 'English']]} />
      <div className="line">
        <input className="field" value={draft} placeholder={L('settings.stoplists.add.placeholder')} aria-label={L('settings.stoplists.add.placeholder')} autoCapitalize="off"
          onChange={(event) => setDraft(event.target.value)} onKeyDown={(event) => { if (event.key === 'Enter') add() }} />
        <Button disabled={!draft.trim()} onClick={add}>{L('settings.stoplists.add')}</Button>
      </div>
      <div className="line"><small className="grow">{L('settings.stoplists.count', list.length)}</small>{values[name] !== null && <Button small onClick={() => void reset()}>{L('settings.stoplists.reset')}</Button>}</div>
      <div className="card">{list.map((phrase) => (
        <div key={phrase} className="row"><span className="grow">{phrase}</span>
          <Button small kind="plain" icon="close" label={`${L('settings.stoplists.remove')}: ${phrase}`} onClick={() => settings.set({ [name]: list.filter((other) => other !== phrase) })} /></div>))}</div>
    </Page>
  )
}

function Licenses() {
  const [text, setText] = useState('')
  useEffect(() => { void fetch(`${import.meta.env.BASE_URL}licenses.txt`).then((response) => response.text()).then(setText).catch(() => setText('—')) }, [])
  return <Page title={L('about.licenses')}>{text ? <pre className="licenses">{text}</pre> : <Progress value={null} />}</Page>
}
