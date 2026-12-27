import { useCallback, useEffect, useRef, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'

export type Phase = 'focus' | 'shortBreak' | 'longBreak'
export type Action = 'start' | 'pause' | 'stop' | 'skip' | 'set_minutes'

export interface Timer {
  accepted: boolean
  revision: number
  status: 'stopped' | 'running' | 'paused'
  phase: Phase
  session_count: number
  remaining_seconds: number
  seconds_left: number | null
  focus_minutes: number
  short_break_minutes: number
  long_break_minutes: number
}

// Live updates normally arrive at once. This catches anything missed while offline or asleep.
const REFRESH_MS = 20_000

export function useTimer(supabase: SupabaseClient, userId: string, onFinish: () => void) {
  const [timer, setTimer] = useState<Timer | null>(null)
  const [remaining, setRemaining] = useState(0)
  const [pending, setPending] = useState(false)
  const [error, setError] = useState('')

  const latest = useRef<Timer | null>(null)
  // When the running session ends, on this device's monotonic clock.
  const endsAt = useRef<number | null>(null)
  const remeasure = useRef(false)
  const finish = useRef(onFinish)
  finish.current = onFinish

  const show = useCallback(() => {
    const t = latest.current
    if (!t) return
    setRemaining(
      endsAt.current === null
        ? t.remaining_seconds
        : Math.max(0, Math.ceil((endsAt.current - performance.now()) / 1000)),
    )
  }, [])

  const call = useCallback(
    async (fn: string, args?: Record<string, unknown>) => {
      const { data, error } = await supabase.rpc(fn, args)
      if (error) {
        setError(
          error.code === 'PGRST202'
            ? 'The timer isn’t set up in this Supabase project. Run the setup SQL.'
            : 'Can’t reach the timer. Check your connection.',
        )
        return
      }
      setError('')
      const next = data as Timer
      const prev = latest.current
      // Replies can arrive out of order.
      if (prev && next.revision < prev.revision) return
      const ended =
        prev?.status === 'running' &&
        prev.phase !== next.phase &&
        endsAt.current !== null &&
        endsAt.current - performance.now() < 1000
      if (!prev || next.revision !== prev.revision || remeasure.current) {
        remeasure.current = false
        endsAt.current = next.seconds_left === null ? null : performance.now() + next.seconds_left * 1000
      }
      latest.current = next
      setTimer(next)
      show()
      if (ended) finish.current()
    },
    [supabase, show],
  )

  const refresh = useCallback(() => call('timer_get'), [call])

  const send = useCallback(
    async (action: Action, minutes?: number) => {
      if (!latest.current) return
      setPending(true)
      await call('timer_command', {
        p_action: action,
        p_revision: latest.current.revision,
        p_minutes: minutes ?? null,
      })
      setPending(false)
    },
    [call],
  )

  useEffect(() => {
    refresh()
    const channel = supabase
      .channel('timer')
      .on(
        'postgres_changes',
        { event: '*', schema: 'public', table: 'timers', filter: `user_id=eq.${userId}` },
        refresh,
      )
      .subscribe()
    const poll = setInterval(refresh, REFRESH_MS)
    const onVisible = () => {
      if (document.visibilityState !== 'visible') return
      // Some browsers stop the monotonic clock during sleep, so measure the end afresh.
      remeasure.current = true
      refresh()
    }
    document.addEventListener('visibilitychange', onVisible)
    window.addEventListener('online', refresh)
    return () => {
      supabase.removeChannel(channel)
      clearInterval(poll)
      document.removeEventListener('visibilitychange', onVisible)
      window.removeEventListener('online', refresh)
    }
  }, [supabase, userId, refresh])

  // Count down, and ask the server to move on when the session is over.
  useEffect(() => {
    if (timer?.status !== 'running') return
    let lastAsked = 0
    const id = setInterval(() => {
      show()
      const now = performance.now()
      if (endsAt.current !== null && now >= endsAt.current && now - lastAsked > 2000) {
        lastAsked = now
        refresh()
      }
    }, 200)
    return () => clearInterval(id)
  }, [timer, show, refresh])

  return { timer, remaining, pending, error, send, refresh }
}
