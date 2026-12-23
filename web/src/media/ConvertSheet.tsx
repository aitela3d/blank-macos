import { Button, Segments, Sheet, Switch } from '../app/kit'
import { L } from '../app/loc'
import { useModel } from '../app/observable'
import { audioTargets, isLossless, isSame, photoTargets, qualities, targetFor, videoTargets, type ConvertValues } from '../engine/convert-options'
import { kindOf, labelOf, type Format } from '../engine/formats'
import { settings } from '../settings/settings'
import { media, type Item } from './model'

const options = <T extends Format>(list: readonly T[]) => list.map((format): [T, string] => [format, format === 'webp' ? 'WebP' : labelOf(format)])

/** Choice of the new format for every kind of file in the list. The choice is remembered. */
export function ConvertSheet({ items, only, onClose }: { items: Item[]; only?: Item; onClose: () => void }) {
  const values = useModel(settings).values.convert
  const set = (change: Partial<ConvertValues>) => settings.set({ convert: { ...values, ...change } })
  const formats = items.map((item) => item.source?.format ?? item.format)
  const count = (...kinds: string[]) => formats.filter((format) => kinds.includes(kindOf(format))).length
  const [photos, videos, sounds, documents] = [count('photo', 'raw'), count('video'), count('audio'), count('document')]
  const targets = formats.map((format) => targetFor(format, values))
  const same = formats.filter((format, i) => targets[i] && isSame(format, targets[i], values.quality)).length
  const lossy = targets.some((target) => target && !isLossless(target))
  const soundOnly = !['mp4', 'mov'].includes(values.video)
  return (
    <Sheet title={L('convert.title')} onClose={onClose} footer={
      <Button kind="accent" disabled={same + documents === items.length} onClick={() => { onClose(); void media.process({ kind: 'convert', values }, only) }}>{L('convert.start')}</Button>}>
      <p className="muted">{L('web.convert.subtitle', items.length)}</p>
      {photos > 0 && <section className="stack choice-group">
        <h3 className="caption">{L('convert.photo', photos)}</h3>
        <Segments label={L('convert.photo', photos)} value={values.photo} options={options(photoTargets)} onChange={(photo) => set({ photo })} />
        {(values.photo === 'png' || values.photo === 'gif') && <small>{L(`web.convert.${values.photo}.hint`)}</small>}
      </section>}
      {videos > 0 && <section className="stack choice-group">
        <h3 className="caption">{L('convert.video', videos)}</h3>
        <Segments label={L('convert.video', videos)} value={values.video} options={options(videoTargets)} onChange={(video) => set({ video })} />
        <small>{L(soundOnly ? 'web.convert.sound.only' : 'web.convert.video.hint')}</small>
      </section>}
      {sounds > 0 && <section className="stack choice-group">
        <h3 className="caption">{L('convert.audio', sounds)}</h3>
        <Segments label={L('convert.audio', sounds)} value={values.audio} options={options(audioTargets)} onChange={(audio) => set({ audio })} />
      </section>}
      {lossy && <section className="stack choice-group">
        <h3 className="caption">{L('convert.quality')}</h3>
        <Segments label={L('convert.quality')} value={values.quality} options={qualities.map((quality) => [quality, L(`convert.quality.${quality}`)])} onChange={(quality) => set({ quality })} />
        <small>{L(values.quality === 'compact' ? 'web.convert.compact.hint' : `convert.quality.${values.quality}.hint`)}</small>
      </section>}
      <div className="card"><Switch label={L('web.convert.metadata')} hint={L('web.convert.metadata.hint')} value={values.removeMetadata} onChange={(removeMetadata) => set({ removeMetadata })} /></div>
      {same > 0 && <small>{L('convert.same', same)}</small>}
      {documents > 0 && <small>{L('convert.documents', documents)}</small>}
      {photos > 0 && <small className="tertiary">{L('web.convert.mac')}</small>}
    </Sheet>
  )
}
