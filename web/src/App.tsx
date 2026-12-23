import { Icon, type IconName } from './app/icons'
import { DialogLayer } from './app/kit'
import { L } from './app/loc'
import { useModel } from './app/observable'
import { updates } from './app/pwa'
import { switchTab, useRoute } from './app/router'
import { HistoryScreen } from './history/HistoryScreen'
import { ItemScreen } from './media/ItemScreen'
import { MediaScreen } from './media/MediaScreen'
import { settings } from './settings/settings'
import { SettingsScreen } from './settings/SettingsScreen'
import { TextScreen } from './text/TextScreen'

const tabs: IconName[] = ['media', 'text', 'history', 'settings']

export function App() {
  useModel(settings)
  const update = useModel(updates)
  const [tab = 'media', page] = useRoute()
  const current = tabs.find((name) => name === tab) ?? 'media'
  return (
    <>
      <div key={`${current}/${page ?? ''}`}>
        {current === 'media' && (page ? <ItemScreen id={Number(page)} /> : <MediaScreen />)}
        {current === 'text' && <TextScreen />}
        {current === 'history' && <HistoryScreen id={page} />}
        {current === 'settings' && <SettingsScreen page={page} />}
      </div>
      <nav className="tabbar" aria-label="Blank">
        {tabs.map((name) => (
          <button key={name} type="button" className={name === current ? 'on' : ''} aria-current={name === current ? 'page' : undefined}
            onClick={() => { switchTab(name); scrollTo(0, 0) }}>
            <Icon name={name} />{L(`tab.${name}`)}
            {name === 'settings' && update.install && <span className="dot" role="img" aria-label={L('web.update')} />}
          </button>
        ))}
      </nav>
      <DialogLayer />
    </>
  )
}
