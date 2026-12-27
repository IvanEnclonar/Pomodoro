import { useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'

interface Props {
  supabase: SupabaseClient
  onUnlock: (token: string) => void
}

function waitText(seconds: number) {
  if (seconds < 90) return 'a minute'
  if (seconds < 5400) return `${Math.ceil(seconds / 60)} minutes`
  return `${Math.ceil(seconds / 3600)} hours`
}

export default function Unlock({ supabase, onUnlock }: Props) {
  const [pin, setPin] = useState('')
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(false)

  async function handleSubmit(e: React.FormEvent) {
    e.preventDefault()
    setLoading(true)
    setError('')
    const { data, error } = await supabase.rpc('timer_unlock', { p_pin: pin })
    if (data?.token) return onUnlock(data.token)
    setLoading(false)
    setPin('')
    if (error) setError('Can’t reach the timer. Check your connection.')
    else if (data.error === 'locked') setError(`Too many wrong tries. Try again in ${waitText(data.retry_after)}.`)
    else if (data.error === 'no_pin') setError('No PIN has been set up yet.')
    else setError('Wrong PIN')
  }

  return (
    <main style={styles.container}>
      <div style={styles.card}>
        <div style={styles.heading}>
          <h1 style={styles.title}>Pomodoro</h1>
          <p style={styles.subtitle}>Enter your PIN. This device will remember it.</p>
        </div>
        <form onSubmit={handleSubmit} style={styles.form}>
          <label htmlFor="pin" style={styles.label}>PIN</label>
          <input
            id="pin"
            type="password"
            inputMode="numeric"
            maxLength={12}
            value={pin}
            onChange={(e) => setPin(e.target.value.replace(/\D/g, ''))}
            style={styles.input}
            autoFocus
            autoComplete="off"
          />
          {error && <p role="alert" style={styles.error}>{error}</p>}
          <button type="submit" disabled={loading || pin.length < 4} style={styles.button}>
            {loading ? 'Checking…' : 'Unlock'}
          </button>
        </form>
      </div>
    </main>
  )
}

const styles: Record<string, React.CSSProperties> = {
  container: {
    display: 'flex',
    alignItems: 'center',
    justifyContent: 'center',
    minHeight: '100dvh',
    padding: 24,
  },
  card: {
    display: 'flex',
    flexDirection: 'column',
    gap: 28,
    width: '100%',
    maxWidth: 340,
  },
  heading: {
    display: 'flex',
    flexDirection: 'column',
    gap: 8,
  },
  title: {
    margin: 0,
    fontFamily: 'var(--serif)',
    fontSize: 32,
    fontWeight: 400,
    lineHeight: 1.2,
  },
  subtitle: {
    margin: 0,
    fontSize: 15,
    lineHeight: 1.5,
    color: 'var(--muted)',
  },
  form: {
    display: 'flex',
    flexDirection: 'column',
    gap: 8,
    width: '100%',
  },
  label: {
    fontSize: 13,
    fontWeight: 500,
    color: 'var(--text-2)',
  },
  input: {
    height: 48,
    padding: '0 14px',
    borderRadius: 12,
    border: '1px solid var(--border)',
    background: 'var(--surface)',
    color: 'var(--text)',
    fontSize: 16,
    width: '100%',
  },
  button: {
    height: 52,
    marginTop: 8,
    borderRadius: 14,
    border: 'none',
    background: 'var(--primary)',
    color: 'var(--on-primary)',
    fontSize: 16,
    fontWeight: 500,
  },
  error: {
    margin: 0,
    color: 'var(--danger)',
    fontSize: 14,
  },
}
