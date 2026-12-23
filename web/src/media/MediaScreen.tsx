import { useRef, useState } from 'react'
import { Icon } from '../app/icons'
import { Button, Details, dialogs, Empty, MenuRow, Notice, Progress, Sheet, Switch } from '../app/kit'
import { fileSize, L } from '../app/loc'
import { useModel } from '../app/observable'
import { open } from '../app/router'
import { kindOf, labelOf } from '../engine/formats'
import { informativeFields } from '../engine/types'
import { settings } from '../settings/settings'
import { BatchSheet } from './BatchSheet'
import { ConvertSheet } from './ConvertSheet'
import { media, stateText, type Item } from './model'

/** What the file dialogs of iOS may offer. RAW and rare formats have no common type, so extensions are listed too. */
const accept = ['image/*', 'video/*', 'audio/*', 'application/pdf', '.docx', '.xlsx', '.pptx', '.svg', '.dng', '.cr2', '.cr3', '.nef', '.arw', '.raf', '.orf', '.rw2',
  '.heic', '.heif', '.avif', '.webp', '.tif', '.tiff', '.mkv', '.webm', '.avi', '.mpg', '.mpeg', '.3gp', '.flac', '.ogg', '.oga', '.opus', '.aiff', '.aif', '.wav',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document'].join(',')

export function MediaScreen() {
  useModel(settings)
  const model = useModel(media)
  const input = useRef<HTMLInputElement>(null)
  const [sheet, setSheet] = useState<'more' | 'batch' | 'convert' | 'heic' | null>(null)
  const choose = () => input.current?.click()
  const picker = (
    <input ref={input} type="file" multiple accept={accept} hidden data-testid="files" onChange={(event) => {
      const files = [...(event.target.files ?? [])]
      event.target.value = ''
      if (files.length) model.add(files)
    }} />
  )

  if (model.items.length === 0) {
    return (
      <main className="screen">
        {picker}
        <header><h1>{L('tab.media')}</h1></header>
        <Empty icon="media" title={L('web.media.empty.title')} hint={L('web.media.empty.hint')}>
          <Button kind="accent" icon="plus" onClick={choose}>{L('web.media.choose')}</Button>
          <Button kind="plain" onClick={() => setSheet('heic')}>{L('web.heic.link')}</Button>
        </Empty>
        {sheet === 'heic' && <HeicSheet onClose={() => setSheet(null)} />}
      </main>
    )
  }

  const run = model.run
  /** Documents cannot be converted. */
  const hasMedia = model.items.some((item) => kindOf(item.source?.format ?? item.format) !== 'document')
  const converted = model.items.some((item) => /^image\.jpe?g$|^IMG_\d+\.jpe?g$/i.test(item.original.name)) && !settings.values.heicHintSeen
  return (
    <main className="screen with-actions">
      {picker}
      <header>
        <h1>{L('tab.media')}</h1>
        <Button kind="plain" icon="trash" label={L('media.clear.list')} disabled={model.isRunning} onClick={() => void askClear()} />
        <Button icon="plus" small label={L('common.add')} disabled={model.isRunning} onClick={choose} />
      </header>
      <div className="stack">
        {model.toolError && <Notice kind="error"><p>{L('web.tools.failed')}</p><Details text={model.toolError} />
          <Button small onClick={() => model.retryReading()}>{L('web.retry')}</Button></Notice>}
        <Download />
        {converted && <Notice kind="info"><p>{L('web.heic.converted')}</p>
          <Button kind="plain" small onClick={() => { settings.set({ heicHintSeen: true }); setSheet('heic') }}>{L('web.heic.link')}</Button></Notice>}
        <div className="card">{model.items.map((item) => <FileRow key={item.id} item={item} />)}</div>
      </div>
      <div className="actions">
        {model.isRunning && run ? (
          <>
            <Progress value={run.done / run.total} />
            <div className="line"><span className="grow muted">{L('media.progress', run.done, run.total)}</span>
              <Button small onClick={() => model.cancel()}>{L('common.cancel')}</Button></div>
          </>
        ) : (
          <>
            {run?.finished && <Summary />}
            {model.results.length > 0 && (
              <Button kind="accent" wide icon="share" onClick={() => void model.share(model.results)}>{L('web.share.all', model.results.length)}</Button>
            )}
            <div className="line">
              <Button kind={model.results.length ? 'secondary' : 'accent'} wide disabled={model.isReading} onClick={() => void model.process({ kind: 'clean', preset: 'boom' })}>
                {model.isReading ? L('media.reading') : model.items.length > 1 ? `${L('media.boom')} · ${model.items.length}` : L('media.boom')}
              </Button>
              {!model.isReading && hasMedia && <Button onClick={() => setSheet('convert')}>{L('convert.title')}</Button>}
              <Button icon="more" label={L('web.more')} disabled={model.isReading} onClick={() => setSheet('more')} />
            </div>
          </>
        )}
      </div>
      {sheet === 'more' && <MoreSheet onClose={() => setSheet(null)} onBatch={() => setSheet('batch')} />}
      {sheet === 'batch' && <BatchSheet onClose={() => setSheet(null)} />}
      {sheet === 'convert' && <ConvertSheet items={model.items} onClose={() => setSheet(null)} />}
      {sheet === 'heic' && <HeicSheet onClose={() => setSheet(null)} />}
    </main>
  )
}

async function askClear() {
  if (media.results.length === 0 || await dialogs.ask(L('media.clear.list'), L('web.clear.confirm'), L('media.clear.list'))) media.clear()
}

/** Progress of the one-time download of exiftool and ffmpeg. */
export function Download() {
  const { download } = useModel(media)
  if (!download) return null
  return (
    <div className="card pad stack" role="status">
      <span>{L(download.tool === 'ffmpeg' ? 'web.tools.download.video' : 'web.tools.download')}</span>
      <Progress value={download.loaded / download.total} />
      <small>{L('web.tools.download.hint', fileSize(download.loaded), fileSize(download.total))}</small>
    </div>
  )
}

function Summary() {
  const count = (state: string) => media.items.filter((item) => item.job.state === state).length
  const [failed, skipped] = [count('failed'), count('skipped')]
  return (
    <div className="line" role="status">
      <span className="grow">
        <span className="ok">{L('media.summary.done', count('done'))}</span>
        {skipped > 0 && <span className="muted"> · {L('media.summary.skipped', skipped)}</span>}
        {failed > 0 && <span className="bad"> · {L('media.summary.failed', failed)}</span>}
        {media.results.length > 0 && <small style={{ display: 'block' }}>{L('web.originals')}</small>}
      </span>
    </div>
  )
}

export function Thumb({ item }: { item: Item }) {
  if (item.thumb) return <img className="thumb" src={item.thumb} alt="" />
  const kind = kindOf(item.format)
  return <span className="thumb">{kind === 'video' ? <Icon name="film" /> : kind === 'audio' ? <Icon name="sound" /> : labelOf(item.format)}</span>
}

function FileRow({ item }: { item: Item }) {
  const { text, tone } = stateText(item)
  const fields = item.metadata ? informativeFields(item.metadata) : []
  return (
    <button type="button" className="file" onClick={() => open(`media/${item.id}`)}>
      <Thumb item={item} />
      <span className="grow">
        <span className="name">{item.file.name}</span>
        <small className={`state ${tone}`}>{text || `${labelOf(item.format)} · ${fileSize(item.file.size)}`}</small>
      </span>
      {item.metadata?.gps && <span className="gps" role="img" aria-label={L('media.has.gps')}><Icon name="pin" size={20} /></span>}
      {fields.some((field) => field.isAI) && <span className="badge">{L('media.ai.badge')}</span>}
      {item.metadata && (fields.length === 0
        ? <span className="ok" role="img" aria-label={L('media.clean')}><Icon name="check" size={22} /></span>
        : <span className="count" aria-label={L('media.fields.with.info', fields.length)}>{fields.length}</span>)}
    </button>
  )
}

function MoreSheet({ onClose, onBatch }: { onClose: () => void; onBatch: () => void }) {
  const { values } = useModel(settings)
  return (
    <Sheet title={L('web.actions.title', media.items.length)} onClose={onClose}>
      <div className="card">
        <MenuRow icon="pin" title={L('media.preset.gps')} hint={L('media.preset.gps.help')} onClick={() => { onClose(); void media.process({ kind: 'clean', preset: 'gpsOnly' }) }} />
        <MenuRow icon="seal" title={L('media.preset.essentials')} hint={L('media.preset.essentials.help')} onClick={() => { onClose(); void media.process({ kind: 'clean', preset: 'keepEssentials' }) }} />
        <MenuRow icon="edit" title={L('media.batch.edit')} hint={L('media.batch.edit.help')} onClick={onBatch} />
      </div>
      <div className="card"><Switch label={L('settings.rename')} hint={L('settings.rename.hint')} value={values.randomNames} onChange={(randomNames) => settings.set({ randomNames })} /></div>
    </Sheet>
  )
}

export function HeicSheet({ onClose }: { onClose: () => void }) {
  return (
    <Sheet title={L('web.heic.title')} onClose={onClose}>
      <p>{L('web.heic.why')}</p>
      <div className="card">
        {[1, 2, 3].map((step) => <div className="row" key={step}><span className="count">{step}</span><span className="grow">{L(`web.heic.step${step}`)}</span></div>)}
      </div>
      <p className="muted">{L('web.heic.files')}</p>
    </Sheet>
  )
}
