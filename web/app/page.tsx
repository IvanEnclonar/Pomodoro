'use client'

import { useEffect, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import Unlock from './Unlock'
import { supabase } from '@/lib/supabase'
import { playChime, unlockChime } from '@/lib/chime'
import { useTimer, type Action, type Phase, type Timer } from '@/lib/useTimer'

const LABELS: Record<Phase, string> = {
  focus: 'Focus',
  shortBreak: 'Short break',
  longBreak: 'Long break',
}

const COLORS: Record<Phase, string> = {
  focus: 'var(--clay)',
  shortBreak: 'var(--olive)',
  longBreak: 'var(--sky)',
}

// Same limits and steps as the Mac app's settings.
const LENGTHS: Record<Phase, { min: number; max: number; step: number }> = {
  focus: { min: 5, max: 120, step: 5 },
  shortBreak: { min: 1, max: 30, step: 1 },
  longBreak: { min: 5, max: 60, step: 5 },
}

function formatTime(seconds: number) {
  const m = Math.floor(seconds / 60).toString().padStart(2, '0')
  const s = (seconds % 60).toString().padStart(2, '0')
  return `${m}:${s}`
}

function sessionDetail(timer: Timer) {
  const inCycle = timer.session_count % 4
  if (timer.phase === 'focus') return `Session ${inCycle + 1} of 4`
  if (timer.phase === 'shortBreak') return `After session ${inCycle}`
  return 'Cycle complete'
}

function upNext(timer: Timer) {
  if (timer.phase !== 'focus') return 'Focus'
  return (timer.session_count + 1) % 4 === 0 ? 'Long break' : 'Short break'
}

function phaseMinutes(timer: Timer) {
  if (timer.phase === 'focus') return timer.focus_minutes
  if (timer.phase === 'shortBreak') return timer.short_break_minutes
  return timer.long_break_minutes
}

const TOKEN_KEY = 'pomodoro-token'

export default function Page() {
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
    return (
      <Message>
        Set NEXT_PUBLIC_SUPABASE_URL and NEXT_PUBLIC_SUPABASE_ANON_KEY, then build the page again.
      </Message>
    )
  }
  if (token === undefined) return <Message>Connecting…</Message>
  if (token === null) return <Unlock supabase={supabase} onUnlock={unlock} />
  return <TimerScreen supabase={supabase} token={token} onLock={forget} />
}

function Message({ children }: { children: React.ReactNode }) {
  return (
    <main style={styles.message}>
      <h1 style={styles.brand}>Pomodoro</h1>
      <p style={styles.muted}>{children}</p>
    </main>
  )
}

interface TimerScreenProps {
  supabase: SupabaseClient
  token: string
  onLock: () => void
}

function TimerScreen({ supabase, token, onLock }: TimerScreenProps) {
  const { timer, remaining, pending, error, send } = useTimer(supabase, token, playChime, onLock)

  const title = timer && timer.status !== 'stopped' ? `${formatTime(remaining)} · ${LABELS[timer.phase]}` : 'Pomodoro'
  useEffect(() => {
    document.title = title
    return () => {
      document.title = 'Pomodoro'
    }
  }, [title])

  async function lock() {
    await supabase.rpc('timer_lock', { p_token: token })
    onLock()
  }

  if (!timer) {
    return (
      <Message>
        {error || 'Connecting…'}
        {error && (
          <>
            {' '}
            <button onClick={lock} style={styles.link}>Lock</button>
          </>
        )}
      </Message>
    )
  }

  const isRunning = timer.status === 'running'
  const isPaused = timer.status === 'paused'
  const isStopped = timer.status === 'stopped'
  const minutes = phaseMinutes(timer)
  const length = LENGTHS[timer.phase]

  function press(action: Action, minutes?: number) {
    unlockChime()
    send(action, minutes)
  }

  return (
    <main style={styles.screen}>
      <header style={styles.header}>
        <h1 style={styles.brand}>Pomodoro</h1>
        <button onClick={lock} style={styles.link}>Lock</button>
      </header>

      <section style={styles.center}>
        <div style={styles.sessionRow}>
          <span style={{ ...styles.dot, width: 8, height: 8, background: COLORS[timer.phase] }} />
          <span style={{ fontWeight: 500, color: 'var(--text-2)' }}>{LABELS[timer.phase]}</span>
          <span style={styles.muted} aria-hidden="true">·</span>
          <span style={styles.muted}>{sessionDetail(timer)}</span>
        </div>
        <div style={styles.timer} role="timer">{formatTime(remaining)}</div>
        {isStopped ? (
          <div style={styles.minutes}>
            <button
              style={styles.step}
              aria-label="Shorter"
              disabled={pending || minutes <= length.min}
              onClick={() => press('set_minutes', Math.max(length.min, minutes - length.step))}
            >
              −
            </button>
            <span>{minutes} min</span>
            <button
              style={styles.step}
              aria-label="Longer"
              disabled={pending || minutes >= length.max}
              onClick={() => press('set_minutes', Math.min(length.max, minutes + length.step))}
            >
              +
            </button>
          </div>
        ) : (
          <p style={styles.muted}>Up next: {upNext(timer)}</p>
        )}
      </section>

      <footer style={styles.controls}>
        {error && <p role="alert" style={styles.error}>{error}</p>}
        <button style={styles.primary} disabled={pending} onClick={() => press(isRunning ? 'pause' : 'start')}>
          {isRunning ? <PauseIcon /> : <PlayIcon />}
          {isRunning ? 'Pause' : isPaused ? 'Resume' : 'Start'}
        </button>

        <div style={styles.row}>
          <button style={styles.secondary} disabled={pending} onClick={() => press('skip')}>
            <SkipIcon />
            Skip
          </button>
          <button style={styles.secondary} disabled={pending || isStopped} onClick={() => press('stop')}>
            <StopIcon />
            Stop
          </button>
        </div>
      </footer>
    </main>
  )
}

function PlayIcon() {
  return (
    <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true">
      <path d="M4.5 2.9v10.2a.7.7 0 0 0 1.05.6l8.2-5.1a.7.7 0 0 0 0-1.2l-8.2-5.1a.7.7 0 0 0-1.05.6z" fill="currentColor" />
    </svg>
  )
}

function PauseIcon() {
  return (
    <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true">
      <rect x="3.5" y="2.5" width="3" height="11" rx="1" fill="currentColor" />
      <rect x="9.5" y="2.5" width="3" height="11" rx="1" fill="currentColor" />
    </svg>
  )
}

function SkipIcon() {
  return (
    <svg width="14" height="14" viewBox="0 0 16 16" aria-hidden="true">
      <path d="M3 3.2v9.6l7.2-4.8z" fill="currentColor" />
      <rect x="11.2" y="3" width="1.8" height="10" rx="0.9" fill="currentColor" />
    </svg>
  )
}

function StopIcon() {
  return (
    <svg width="12" height="12" viewBox="0 0 16 16" aria-hidden="true">
      <rect x="2.5" y="2.5" width="11" height="11" rx="2" fill="currentColor" />
    </svg>
  )
}

const styles: Record<string, React.CSSProperties> = {
  message: {
    display: 'flex',
    flexDirection: 'column',
    alignItems: 'center',
    justifyContent: 'center',
    gap: 12,
    minHeight: '100dvh',
    padding: 24,
    textAlign: 'center',
  },
  screen: {
    display: 'flex',
    flexDirection: 'column',
    minHeight: '100dvh',
    maxWidth: 480,
    margin: '0 auto',
    padding: 'max(24px, env(safe-area-inset-top)) 24px max(28px, env(safe-area-inset-bottom))',
  },
  header: {
    display: 'flex',
    justifyContent: 'space-between',
    alignItems: 'center',
  },
  brand: {
    margin: 0,
    fontFamily: 'var(--serif)',
    fontSize: 24,
    fontWeight: 400,
    lineHeight: 1.2,
  },
  dot: {
    display: 'block',
    width: 7,
    height: 7,
    borderRadius: '50%',
  },
  center: {
    flex: 1,
    display: 'flex',
    flexDirection: 'column',
    alignItems: 'center',
    justifyContent: 'center',
    gap: 28,
    padding: '32px 0',
  },
  sessionRow: {
    display: 'flex',
    alignItems: 'center',
    gap: 8,
    fontSize: 15,
  },
  timer: {
    fontFamily: 'var(--serif)',
    fontSize: 'clamp(80px, 28vw, 120px)',
    fontWeight: 300,
    lineHeight: 0.9,
    fontVariantNumeric: 'tabular-nums lining-nums',
  },
  muted: {
    color: 'var(--muted)',
    fontSize: 14,
    margin: 0,
  },
  minutes: {
    display: 'flex',
    alignItems: 'center',
    gap: 14,
    fontSize: 15,
    fontVariantNumeric: 'tabular-nums',
  },
  step: {
    width: 44,
    height: 44,
    border: '1px solid var(--border)',
    borderRadius: 12,
    background: 'var(--surface)',
    color: 'var(--text-2)',
    fontSize: 20,
    lineHeight: 1,
  },
  error: {
    margin: 0,
    textAlign: 'center',
    color: 'var(--danger)',
    fontSize: 14,
  },
  controls: {
    display: 'flex',
    flexDirection: 'column',
    gap: 10,
  },
  primary: {
    height: 56,
    border: 'none',
    borderRadius: 14,
    background: 'var(--primary)',
    color: 'var(--on-primary)',
    fontSize: 17,
    fontWeight: 500,
    display: 'flex',
    alignItems: 'center',
    justifyContent: 'center',
    gap: 10,
  },
  row: {
    display: 'grid',
    gridTemplateColumns: 'repeat(2, minmax(0, 1fr))',
    gap: 10,
  },
  secondary: {
    height: 52,
    border: '1px solid var(--border)',
    borderRadius: 14,
    background: 'var(--surface)',
    color: 'var(--text-2)',
    fontSize: 16,
    fontWeight: 500,
    display: 'flex',
    alignItems: 'center',
    justifyContent: 'center',
    gap: 8,
  },
  footnote: {
    margin: 0,
    paddingTop: 10,
    textAlign: 'center',
    fontSize: 13,
    color: 'var(--muted)',
  },
  link: {
    background: 'none',
    border: 'none',
    padding: 0,
    color: 'var(--muted)',
    textDecoration: 'underline',
    textUnderlineOffset: 3,
    fontSize: 13,
  },
}
