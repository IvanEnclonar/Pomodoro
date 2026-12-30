'use client'

import { useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { clock, openClock } from '@/lib/format'
import { playSound, unlockSound } from '@/lib/sounds'
import { supabase } from '@/lib/supabase'
import { useOpenSession } from '@/lib/useOpenSession'
import { usePreferences, type Preferences } from '@/lib/usePreferences'
import { useTimer } from '@/lib/useTimer'
import Dashboard from './Dashboard'
import Settings from './Settings'
import TimerView, { PHASE_NAMES } from './TimerView'
import { Icon, Segmented } from './ui'
import Unlock from './Unlock'

const TOKEN_KEY = 'pomodoro-token'
const TABS = ['timer', 'dashboard'] as const

export default function Page() {
  const [preferences, changePreferences] = usePreferences()
  // undefined until we've looked for one saved on this device
  const [token, setToken] = useState<string | null | undefined>(undefined)

  useEffect(() => setToken(localStorage.getItem(TOKEN_KEY)), [])

  function unlock(token: string) {
    localStorage.setItem(TOKEN_KEY, token)
    setToken(token)
  }

  function forget() {
    localStorage.removeItem(TOKEN_KEY)
    setToken(null)
  }

  if (!supabase) {
    return <Message>Set NEXT_PUBLIC_SUPABASE_URL and NEXT_PUBLIC_SUPABASE_ANON_KEY, then build the page again.</Message>
  }
  if (token === undefined) return <Message>Connecting…</Message>
  if (token === null) return <Unlock supabase={supabase} onUnlock={unlock} />
  return <App supabase={supabase} token={token} onLock={forget} preferences={preferences} changePreferences={changePreferences} />
}

function Message({ children }: { children: React.ReactNode }) {
  return (
    <main className="message">
      <h1>Pomodoro</h1>
      <p className="muted">{children}</p>
    </main>
  )
}

interface AppProps {
  supabase: SupabaseClient
  token: string
  onLock: () => void
  preferences: Preferences
  changePreferences: (changes: Partial<Preferences>) => void
}

function App({ supabase, token, onLock, preferences, changePreferences }: AppProps) {
  const state = useTimer(supabase, token, () => playSound(preferences.sound), onLock)
  const open = useOpenSession(state)
  const [tab, setTab] = useState<(typeof TABS)[number]>('timer')
  const [showsSettings, setShowsSettings] = useState(false)
  const { timer, remaining, error } = state

  const title = open.isOpen
    ? `${openClock(open.elapsed)} · Open session`
    : timer && timer.status !== 'stopped'
      ? `${clock(remaining)} · ${PHASE_NAMES[timer.phase]}`
      : 'Pomodoro'
  useEffect(() => {
    document.title = title
    return () => {
      document.title = 'Pomodoro'
    }
  }, [title])

  // Browsers only allow sound after a tap or key press.
  useEffect(() => {
    window.addEventListener('pointerup', unlockSound)
    window.addEventListener('keydown', unlockSound)
    return () => {
      window.removeEventListener('pointerup', unlockSound)
      window.removeEventListener('keydown', unlockSound)
    }
  }, [])

  async function lock() {
    await supabase.rpc('timer_lock', { p_token: token })
    onLock()
  }

  if (!timer) return <Message>{error || 'Connecting…'}</Message>

  const isCounting = open.isOpen ? open.running : timer.status === 'running'
  const toggle = () => (open.isOpen ? open.toggle() : state.send(isCounting ? 'pause' : 'start'))

  return (
    <div className="app">
      <header>
        <div className="tabs">
          <Segmented label="View" options={TABS} value={tab} onChange={setTab} />
          {tab === 'dashboard' && (open.isOpen || timer.status !== 'stopped') && (
            <button
              className={`mini-timer ${open.isOpen ? 'focus' : timer.phase}`}
              title={isCounting ? 'Pause' : 'Resume'}
              aria-label={`${isCounting ? 'Pause' : 'Resume'} ${open.isOpen ? 'open session' : PHASE_NAMES[timer.phase].toLowerCase()}`}
              onClick={toggle}
            >
              <Icon name={isCounting ? 'pause' : 'play'} size={12} />
              {open.isOpen ? openClock(open.elapsed) : clock(remaining)}
            </button>
          )}
        </div>
        <button className="settings-button" title="Settings" aria-label="Settings" onClick={() => setShowsSettings(true)}>
          <Icon name="sliders" size={17} />
        </button>
      </header>
      {error && !showsSettings && <p role="alert" className="banner danger">{error}</p>}
      {tab === 'timer' ? <TimerView state={state} timer={timer} open={open} covered={showsSettings} /> : <Dashboard state={state} />}
      {showsSettings && (
        <Settings
          state={state}
          timer={timer}
          preferences={preferences}
          onChange={changePreferences}
          onLock={lock}
          onClose={() => setShowsSettings(false)}
        />
      )}
    </div>
  )
}
