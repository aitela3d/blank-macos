import { Component, StrictMode, type ReactNode } from 'react'
import { createRoot } from 'react-dom/client'
import { App } from './App'
import { Button, Details } from './app/kit'
import { L } from './app/loc'
import { updates } from './app/pwa'
import './app/styles.css'

/** An unexpected error in a screen shows a plain page with a way out instead of an empty one. */
class Boundary extends Component<{ children: ReactNode }, { error: Error | null }> {
  override state: { error: Error | null } = { error: null }
  static getDerivedStateFromError(error: Error) { return { error } }
  override render() {
    const { error } = this.state
    if (!error) return this.props.children
    return <main className="screen"><div className="empty"><h2>{L('web.start.failed')}</h2><Details text={`${error.message}\n${error.stack ?? ''}`} />
      <Button kind="accent" onClick={() => location.reload()}>{L('web.retry')}</Button></div></main>
  }
}

const root = document.getElementById('root')
if (root) createRoot(root).render(<StrictMode><Boundary><App /></Boundary></StrictMode>)
// Asks the browser not to throw the downloaded tools and the history away when space runs low.
void navigator.storage?.persist?.().catch(() => false)
if (import.meta.env.PROD) updates.register()
