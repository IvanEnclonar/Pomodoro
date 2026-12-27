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
    <main className="unlock">
      <div>
        <div>
          <h1>Pomodoro</h1>
          <p className="muted">Enter your PIN. This device will remember it.</p>
        </div>
        <form onSubmit={handleSubmit}>
          <label htmlFor="pin">PIN</label>
          <input
            id="pin"
            type="password"
            inputMode="numeric"
            maxLength={12}
            value={pin}
            onChange={(e) => setPin(e.target.value.replace(/\D/g, ''))}
            autoFocus
            autoComplete="off"
          />
          {error && <p role="alert" className="danger">{error}</p>}
          <button type="submit" disabled={loading || pin.length < 4} className="button primary">
            {loading ? 'Checking…' : 'Unlock'}
          </button>
        </form>
      </div>
    </main>
  )
}
