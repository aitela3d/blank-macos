import { memo, useEffect, useMemo, useRef, useState, type CSSProperties, type ReactNode } from 'react'
import { Icon } from '../app/icons'
import { Button, Details, dialogs, MenuRow, Notice, Progress, Segments, Sheet, Switch } from '../app/kit'
import { L, LM, locale, sourceTitle } from '../app/loc'
import { useModel } from '../app/observable'
import { open } from '../app/router'
import { copyValue, shareFiles } from '../app/share'
import type { Message } from '../engine/types'
import { settings, type Values } from '../settings/settings'
import { account, dollars } from './account'
import { copyText, defaultExport, documentWords, exportFormats, finalText, plainText, countWords, type Block, type ExportFormat, type TextDocument } from './document'
import { text, type View } from './model'
import { doneParts } from './rewrite'
import { compareWords, highlight, isMonotonous, stoplistHits, type Piece, type SignsReport, type StoplistMatcher } from './signs'

const accept = '.txt,.md,.markdown,.docx,.epub,.pdf,text/plain,text/markdown,application/pdf,application/epub+zip,application/vnd.openxmlformats-officedocument.wordprocessingml.document'
const labels = { pasted: '', txt: 'TXT', md: 'Markdown', docx: 'DOCX', epub: 'EPUB', pdf: 'PDF' }

export function TextScreen() {
  useModel(settings)
  const model = useModel(text)
  if (model.isLoading && !model.document) return <main className="screen"><header><h1>{L('tab.text')}</h1></header><Progress value={null} /></main>
  return model.document ? <Workspace document={model.document} /> : <Start />
}

function ErrorNotice({ error }: { error: { message: Message; details: string } }) {
  return <Notice kind="error"><p>{LM(error.message)}</p><Details text={error.details} /></Notice>
}

// MARK: Empty page

function Start() {
  const model = useModel(text)
  const input = useRef<HTMLInputElement>(null)
  const words = useMemo(() => countWords(model.draft), [model.draft])
  const paste = async () => {
    try {
      const pasted = await navigator.clipboard.readText()
      if (pasted.trim()) model.setDraft(model.draft.trim() ? `${model.draft.trimEnd()}\n\n${pasted}` : pasted)
    } catch { /* the person closed the "Paste" bubble */ }
  }
  return (
    <main className="screen with-actions">
      <header><h1>{L('tab.text')}</h1></header>
      <div className="stack">
        {model.error && <ErrorNotice error={model.error} />}
        <textarea className="field paste" value={model.draft} placeholder={`${L('web.text.placeholder')}\n${L('text.empty.hint')}`} aria-label={L('web.text.placeholder')}
          onChange={(event) => model.setDraft(event.target.value)} />
        {/* The keyboard stays open: closing it moves the page, and iOS then loses the tap. */}
        <div className="line" onMouseDown={(event) => event.preventDefault()}>
          <Button small icon="paste" onClick={() => void paste()}>{L('text.paste.clipboard')}</Button>
          <span className="grow" />
          {model.draft && <Button small kind="plain" onClick={() => model.setDraft('')}>{L('web.text.clear')}</Button>}
        </div>
      </div>
      <input ref={input} type="file" accept={accept} hidden onChange={(event) => {
        const file = event.target.files?.[0]
        event.target.value = ''
        if (file) void model.load(file)
      }} />
      <div className="actions">
        {model.draft.trim()
          ? <Button kind="accent" wide onClick={() => model.usePasted()}>{`${L('text.continue')} · ${L('text.words', words)}`}</Button>
          : <Button kind="accent" wide icon="plus" onClick={() => input.current?.click()}>{L('text.choose.file')}</Button>}
      </div>
    </main>
  )
}

// MARK: Loaded text

function Workspace({ document }: { document: TextDocument }) {
  const model = useModel(text)
  const [sheet, setSheet] = useState<'rewrite' | 'export' | 'menu' | null>(null)
  const words = useMemo(() => documentWords(document), [document.sourceName, document.blocks.length])
  const isOld = model.hasResult || model.isUnfinished
  const { job } = model
  const reset = async () => {
    setSheet(null)
    if (isOld && !(await dialogs.ask(L('text.new'), L(model.isUnfinished ? 'web.text.new.unfinished' : 'web.text.new.confirm'), L('text.new'), true))) return
    model.reset()
  }
  return (
    <main className="screen with-actions">
      <header>
        <h1 className="long">{sourceTitle(document.sourceName)}</h1>
        <Button kind="plain" icon="more" label={L('web.more')} onClick={() => setSheet('menu')} />
      </header>
      <div className="stack">
        <small>{[labels[document.source], L('text.words', words)].filter(Boolean).join(' · ')}</small>
        {document.warnings.map((warning, i) => <small key={i} className="tertiary">{LM(warning)}</small>)}
        {model.rewriteError && <Notice kind="error"><p>{L('rewrite.error.title')}</p><p className="muted">{LM(model.rewriteError.message)}</p><Details text={model.rewriteError.details} /></Notice>}
        {model.notices.map((notice, i) => <Notice key={i} kind="info">{LM(notice)}</Notice>)}
        {(model.hasResult || model.isRunning) && (
          <Segments<View> label={L('rewrite.title')} value={model.view} onChange={(view) => model.setView(view)}
            options={[['original', L('text.view.original')], ['result', L('text.view.result')], ['compare', L('text.view.compare')]]} />
        )}
        {model.signs && <Signs original={model.signs.original} result={model.signs.result} />}
        <Prose document={document} view={model.hasResult || model.isRunning ? model.view : 'original'} matcher={model.highlight ? model.matcher : null} />
      </div>
      <div className="actions">
        {job && model.isUnfinished && (
          <>
            <div className="line"><small className="grow">{L('rewrite.progress', doneParts(job), job.parts.length)}{model.received > 0 && ` · ${L('web.rewrite.received', model.received)}`}</small>
              <small>${dollars(job.spent, 3)}</small></div>
            <Progress value={model.isRunning && job.parts.length === 1 ? null : doneParts(job) / job.parts.length} />
          </>
        )}
        <div className="line">
          {model.isRunning ? <Button wide icon="pause" onClick={() => model.pause()}>{L('rewrite.pause')}</Button>
            : model.isUnfinished ? <>
                <Button onClick={() => model.stop()}>{L('rewrite.discard')}</Button>
                <Button kind="accent" wide onClick={() => model.resume()}>{L('rewrite.continue')}</Button></>
              : model.hasResult ? <>
                  <Button wide onClick={() => setSheet('rewrite')}>{L('web.rewrite.again')}</Button>
                  <Button kind="accent" wide icon="share" onClick={() => setSheet('export')}>{L('web.text.save')}</Button></>
                : <Button kind="accent" wide onClick={() => setSheet('rewrite')}>{L('rewrite.start')}</Button>}
        </div>
      </div>
      {sheet === 'rewrite' && <RewriteSheet onClose={() => setSheet(null)} />}
      {sheet === 'export' && <ExportSheet document={document} onClose={() => setSheet(null)} />}
      {sheet === 'menu' && (
        <Sheet title={sourceTitle(document.sourceName)} onClose={() => setSheet(null)}>
          <div className="card">
            <MenuRow icon="copy" title={L('text.copy')} onClick={() => { setSheet(null); void copyValue(copyText(document, model.hasResult && model.view !== 'original')) }} />
            <MenuRow icon="share" title={L('web.text.save.as')} onClick={() => setSheet('export')} />
            <MenuRow icon="plus" title={L('text.new')} disabled={model.isRunning} onClick={() => void reset()} />
          </div>
        </Sheet>
      )}
    </main>
  )
}

const marks: Record<NonNullable<Piece['mark']>, (value: string, key: number) => ReactNode> = {
  phrase: (value, key) => <mark key={key}>{value}</mark>, dash: (value, key) => <mark key={key} className="dash">{value}</mark>,
  removed: (value, key) => <del key={key}>{value}</del>, inserted: (value, key) => <ins key={key}>{value}</ins>,
}
const draw = (pieces: Piece[]) => pieces.map(({ text: value, mark }, i) => (mark ? marks[mark](value, i) : value))

/** Long texts are drawn step by step while the person scrolls. */
function Prose({ document, view, matcher }: { document: TextDocument; view: View; matcher: StoplistMatcher | null }) {
  const [count, setCount] = useState(80)
  const end = useRef<HTMLDivElement>(null)
  const blocks = view === 'compare' ? document.blocks.filter((block) => block.rewritable) : document.blocks
  const hasMore = count < blocks.length
  useEffect(() => {
    if (!end.current) return
    const observer = new IntersectionObserver((entries) => { if (entries.some((entry) => entry.isIntersecting)) setCount((value) => value + 80) }, { rootMargin: '1200px' })
    observer.observe(end.current)
    return () => observer.disconnect()
  }, [hasMore, count])
  return (
    <div className="prose">
      {blocks.slice(0, count).map((block) => (view === 'compare' ? <Pair key={block.id} block={block} /> : <Paragraph key={block.id} block={block} isResult={view === 'result'} matcher={matcher} />))}
      {hasMore && <div ref={end} className="more" />}
    </div>
  )
}

const Paragraph = memo(function Paragraph({ block, isResult, matcher }: { block: Block; isResult: boolean; matcher: StoplistMatcher | null }) {
  const value = isResult ? finalText(block) : plainText(block)
  const failed = isResult && block.failed ? 'failed' : undefined
  if (block.role === 'image') return <p className="verbatim">{L('text.image.placeholder')}</p>
  if (block.role === 'verbatim') return <p className="verbatim">{value}</p>
  const content = matcher && block.rewritable ? draw(highlight(value, matcher)) : value
  if (block.role === 'heading') return (block.level ?? 2) <= 1 ? <h2 className={failed}>{content}</h2> : <h3 className={failed}>{content}</h3>
  if (block.role === 'quote') return <blockquote className={failed}>{content}</blockquote>
  return <p className={failed ?? (block.rewritable ? undefined : 'muted')}>{block.role === 'listItem' && (/^\d/.test(block.prefix) ? block.prefix : '• ')}{content}
    {failed && <small>{L('rewrite.block.failed')}</small>}</p>
})

const Pair = memo(function Pair({ block }: { block: Block }) {
  const [before, after] = useMemo(() => (block.rewritten === undefined ? [null, null] : compareWords(plainText(block), finalText(block))), [block])
  return (
    <div className="pair">
      <p>{before ? draw(before) : plainText(block)}</p>
      <p>{after ? draw(after) : <span className="tertiary">{L(block.failed ? 'rewrite.block.failed' : 'compare.pending')}</span>}</p>
    </div>
  )
})

// MARK: AI signs

function Signs({ original, result }: { original: SignsReport; result: SignsReport | null }) {
  const model = useModel(text)
  const row = (title: string, value: (report: SignsReport) => string, isGood: (report: SignsReport) => boolean) => (
    <div className="metric"><span className="grow">{title}</span>
      {[original, ...(result ? [result] : [])].map((report, i) => <b key={i} className={isGood(report) ? 'ok' : 'attention'}>{i > 0 && <span className="tertiary">→ </span>}{value(report)}</b>)}</div>
  )
  const starts = (report: SignsReport) => report.repeatedStarts.slice(0, 2).map((hit) => `«${hit.phrase}» ×${hit.count}`).join(', ') || L('web.no')
  const total = (report: SignsReport) => stoplistHits(report) + report.dashes
  return (
    <details className="card signs">
      <summary className="row"><span className="grow">{L('signs.title')}</span><span className="value">{result ? `${total(original)} → ${total(result)}` : total(original)}</span><Icon name="next" size={18} /></summary>
      {row(L('signs.stoplist'), (report) => String(stoplistHits(report)), (report) => stoplistHits(report) === 0)}
      {row(L('signs.dashes'), (report) => String(report.dashes), (report) => report.dashes === 0)}
      {row(L('signs.variation'), (report) => report.variation.toLocaleString(locale(), { minimumFractionDigits: 2, maximumFractionDigits: 2 }), (report) => !isMonotonous(report))}
      {row(L('signs.starts'), starts, (report) => report.repeatedStarts.length === 0)}
      <Switch label={L('signs.highlight')} hint={L('signs.disclaimer')} value={model.highlight} onChange={(value) => model.setHighlight(value)} />
    </details>
  )
}

// MARK: Rewrite settings

function Choice({ label, value, onChange, children }: { label: string; value: string; onChange: (value: string) => void; children: ReactNode }) {
  return <label className="row"><span className="grow">{label}</span><select className="choice" value={value} onChange={(event) => onChange(event.target.value)}>{children}</select></label>
}

function ModelChoice({ label, value, onChange }: { label: string; value: string; onChange: (value: string) => void }) {
  const { favorites } = settings.values
  return <Choice label={label} value={favorites.includes(value) ? value : ''} onChange={onChange}>
    {!favorites.includes(value) && <option value="">{L('rewrite.model.none')}</option>}
    {favorites.map((id) => <option key={id} value={id}>{account.name(id)}</option>)}</Choice>
}

function RewriteSheet({ onClose }: { onClose: () => void }) {
  const { values } = useModel(settings)
  const { key } = useModel(account)
  const model = useModel(text)
  const { estimate } = model
  const isReady = key !== '' && values.model !== ''
  // Without the list of models there are no prices.
  useEffect(() => { if (key && account.models.length === 0) void account.refresh() }, [key])
  const goTo = (path: string) => { onClose(); open(path) }
  return (
    <Sheet title={L('rewrite.title')} onClose={onClose} footer={<Button kind="accent" disabled={!isReady} onClick={() => { onClose(); scrollTo(0, 0); void model.start() }}>{L(model.hasResult ? 'rewrite.again' : 'rewrite.start')}</Button>}>
      {!key ? <Notice kind="info"><p>{L('rewrite.need.key')}</p><p><Button small onClick={() => goTo('settings')}>{L('rewrite.open.settings')}</Button></p></Notice>
        : values.favorites.length === 0 && <Notice kind="info"><p>{L('web.need.models')}</p><p><Button small onClick={() => goTo('settings/models')}>{L('web.choose.models')}</Button></p></Notice>}
      <div className="card">
        <ModelChoice label={L('rewrite.model')} value={values.model} onChange={(value) => settings.set({ model: value })} />
        <Choice label={L('rewrite.style')} value={values.style} onChange={(value) => settings.set({ style: value as Values['style'] })}>
          {(['neutral', 'conversational', 'business', 'scientific', 'literary'] as const).map((style) => <option key={style} value={style}>{L(`rewrite.style.${style}`)}</option>)}
        </Choice>
      </div>
      <h3 className="caption">{L('rewrite.level')}</h3>
      <Segments<Values['level']> label={L('rewrite.level')} value={values.level} onChange={(level) => settings.set({ level })}
        options={[['light', L('rewrite.level.light')], ['medium', L('rewrite.level.medium')], ['strong', L('rewrite.level.strong')]]} />
      <div className="card">
        <label className="row column"><span className="line"><span className="grow">{L('rewrite.liveliness')}</span><span className="muted">{values.temperature.toLocaleString(locale(), { minimumFractionDigits: 2 })}</span></span>
          <input type="range" min={0.6} max={1.3} step={0.05} value={values.temperature}
            style={{ '--fill': `${((values.temperature - 0.6) / 0.7) * 100}%` } as CSSProperties} onChange={(event) => settings.set({ temperature: Number(event.target.value) })} />
          <small>{L('rewrite.liveliness.hint')}</small></label>
        <Switch label={L('rewrite.selfcheck')} hint={L('rewrite.selfcheck.hint')} value={values.selfCheck} onChange={(selfCheck) => settings.set({ selfCheck })} />
        <Switch label={L('rewrite.double')} hint={L('rewrite.double.hint')} value={values.doublePass} onChange={(doublePass) => settings.set({ doublePass })} />
        {values.doublePass && <ModelChoice label={L('web.second.model')} value={values.secondModel} onChange={(value) => settings.set({ secondModel: value })} />}
      </div>
      <div className="estimate">
        {estimate && <><span>{L('rewrite.estimate', estimate.tokens, estimate.parts)}</span>
          <b>{estimate.pricesKnown ? L('rewrite.estimate.cost', dollars(estimate.cost, 3)) : L('rewrite.estimate.cost.unknown')}</b></>}
        <small>{account.spentText}</small>
      </div>
    </Sheet>
  )
}

// MARK: Saving

/** The file is prepared beforehand: iOS opens the share panel only directly after a tap. */
function ExportSheet({ document, onClose }: { document: TextDocument; onClose: () => void }) {
  const [format, setFormat] = useState<ExportFormat>(() => defaultExport(document.source))
  const [ready, setReady] = useState<{ file: File; note: string } | null>(null)
  const [error, setError] = useState('')
  useEffect(() => {
    let isCurrent = true
    setReady(null)
    setError('')
    text.export(format).then(({ file, note }) => { if (isCurrent) setReady({ file, note: note ? LM(note) : '' }) })
      .catch((reason: unknown) => { if (isCurrent) setError(reason instanceof Error ? reason.message : String(reason)) })
    return () => { isCurrent = false }
  }, [format, document])
  return (
    <Sheet title={L('web.text.save.as')} onClose={onClose} footer={
      <Button kind="accent" icon="share" disabled={!ready} onClick={() => { if (ready) void shareFiles([ready.file]) }}>{L('web.share.one')}</Button>}>
      <Segments label={L('text.export.format')} value={format} onChange={setFormat} options={exportFormats(document.source).map((id) => [id, id.toUpperCase()])} />
      {format === document.source && (format === 'docx' || format === 'epub') && <small>{L('web.export.same')}</small>}
      {error ? <Notice kind="error"><p>{L('text.error.export')}</p><Details text={error} /></Notice> : !ready && <Progress value={null} />}
      {ready && <small>{ready.file.name}</small>}
      {ready?.note && <Notice kind="warning">{ready.note}</Notice>}
      <Button icon="copy" onClick={() => { void copyValue(copyText(document, true)) }}>{L('text.copy')}</Button>
    </Sheet>
  )
}

