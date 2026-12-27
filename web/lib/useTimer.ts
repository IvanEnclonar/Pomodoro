import { useCallback, useEffect, useRef, useState } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { dayKey, daysAgo } from './format'

export type Phase = 'focus' | 'shortBreak' | 'longBreak'
export type Action = 'start' | 'pause' | 'stop' | 'skip'

/** Settings every device shares. */
export interface Options {
  focus_minutes: number
  short_break_minutes: number
  long_break_minutes: number
  auto_start_breaks: boolean
  streak_minutes: number
}

export interface Timer extends Options {
  accepted: boolean
  channel: string
  revision: number
  focus_revision: number
  status: 'stopped' | 'running' | 'paused'
  phase: Phase
  session_count: number
  remaining_seconds: number
  seconds_left: number | null
  focus_elapsed: number | null
}

interface History {
  focus_revision: number
  today: string
  days: Record<string, number>
  sessions_today: number
}

// Live updates normally arrive at once. This catches anything missed while offline or asleep.
const REFRESH_MS = 10_000

const zone = () => Intl.DateTimeFormat().resolvedOptions().timeZone

export function phaseSeconds(timer: Timer) {
  if (timer.phase === 'focus') return timer.focus_minutes * 60
  if (timer.phase === 'shortBreak') return timer.short_break_minutes * 60
  return timer.long_break_minutes * 60
}

export type TimerState = ReturnType<typeof useTimer>

export function useTimer(supabase: SupabaseClient, token: string, onFinish: () => void, onLocked: () => void) {
  const [timer, setTimer] = useState<Timer | null>(null)
  const [history, setHistory] = useState<History | null>(null)
  const [error, setError] = useState('')
  // Counts up once a second while running, to redraw the clock.
  const [, redraw] = useState(0)

  const latest = useRef<Timer | null>(null)
  // On this device's monotonic clock: when the session ends, and when its focus began.
  const endsAt = useRef<number | null>(null)
  const focusFrom = useRef<number | null>(null)
  const remeasure = useRef(false)
  const busy = useRef(false)
  const finish = useRef(onFinish)
  finish.current = onFinish
  const locked = useRef(onLocked)
  locked.current = onLocked

  /** Calls a database function. Returns undefined if it failed, after showing why. */
  const rpc = useCallback(
    async (fn: string, args?: Record<string, unknown>): Promise<{ data: unknown } | undefined> => {
      const { data, error } = await supabase.rpc(fn, { p_token: token, ...args })
      if (!error) {
        setError('')
        return { data }
      }
      // The PIN was changed, or this device was locked.
      if (error.code === 'PT401') locked.current()
      else if (error.code === 'PGRST202') setError('This Supabase project needs the latest setup SQL.')
      else setError('Can’t reach the timer. Check your connection.')
    },
    [supabase, token],
  )

  const accept = useCallback((next: Timer) => {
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
      const now = performance.now()
      endsAt.current = next.seconds_left === null ? null : now + next.seconds_left * 1000
      focusFrom.current = next.focus_elapsed === null ? null : now - next.focus_elapsed * 1000
    }
    latest.current = next
    setTimer(next)
    if (ended) finish.current()
  }, [])

  const refresh = useCallback(async () => {
    const reply = await rpc('timer_get')
    if (reply) accept(reply.data as Timer)
  }, [rpc, accept])

  /** Returns the timer afterwards, or undefined if the press didn't take. */
  const send = useCallback(
    async (action: Action) => {
      if (!latest.current || busy.current) return
      busy.current = true
      const reply = await rpc('timer_command', { p_action: action, p_revision: latest.current.revision })
      busy.current = false
      if (!reply) return
      const next = reply.data as Timer
      accept(next)
      return next.accepted ? next : undefined
    },
    [rpc, accept],
  )

  const setOptions = useCallback(
    async (options: Partial<Options>) => {
      const reply = await rpc('timer_options', { p_options: options })
      if (reply) accept(reply.data as Timer)
    },
    [rpc, accept],
  )

  const refreshHistory = useCallback(async () => {
    const reply = await rpc('focus_get', { p_zone: zone() })
    if (!reply) return
    const next = reply.data as History
    setHistory((old) => (old && old.today === next.today && old.focus_revision > next.focus_revision ? old : next))
  }, [rpc])

  /** Adds focus time to a day; negative takes it away. Returns whether it was saved. */
  const addFocus = useCallback(
    async (day: string, seconds: number) => {
      const reply = await rpc('focus_log', { p_entries: [{ id: crypto.randomUUID(), day, seconds }] })
      if (!reply) return false
      await refreshHistory()
      return true
    },
    [rpc, refreshHistory],
  )

  useEffect(() => {
    refresh()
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
      clearInterval(poll)
      document.removeEventListener('visibilitychange', onVisible)
      window.removeEventListener('online', refresh)
    }
  }, [refresh])

  // Live updates: the message only says that something changed.
  const channelName = timer?.channel
  useEffect(() => {
    if (!channelName) return
    const channel = supabase.channel(channelName).on('broadcast', { event: 'changed' }, refresh).subscribe()
    return () => {
      supabase.removeChannel(channel)
    }
  }, [supabase, channelName, refresh])

  // Fetch the history again when it changes, and when a new day starts.
  const today = dayKey(new Date())
  const focusRevision = timer?.focus_revision
  useEffect(() => {
    if (focusRevision !== undefined) refreshHistory()
  }, [focusRevision, today, refreshHistory])

  // Count down, and ask the server to move on when the session is over.
  useEffect(() => {
    if (timer?.status !== 'running') return
    let lastAsked = 0
    let shown = -1
    const id = setInterval(() => {
      const now = performance.now()
      const left = Math.ceil(((endsAt.current ?? now) - now) / 1000)
      if (left !== shown) redraw((n) => n + 1)
      shown = left
      if (left <= 0 && now - lastAsked > 2000) {
        lastAsked = now
        refresh()
      }
    }, 100)
    return () => clearInterval(id)
  }, [timer, refresh])

  const remaining = !timer
    ? 0
    : endsAt.current === null
      ? timer.remaining_seconds
      : Math.max(0, Math.ceil((endsAt.current - performance.now()) / 1000))

  // Focus time by day, with the running session added on, split at midnight.
  const days: Record<string, number> = { ...history?.days }
  if (timer?.status === 'running' && focusFrom.current !== null) {
    const now = new Date()
    const sinceMidnight = (now.getTime() - new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime()) / 1000
    const elapsed = Math.max(0, (Math.min(performance.now(), endsAt.current ?? Infinity) - focusFrom.current) / 1000)
    days[today] = (days[today] ?? 0) + Math.floor(Math.min(elapsed, sinceMidnight))
    if (elapsed > sinceMidnight) {
      const yesterday = dayKey(daysAgo(1))
      days[yesterday] = (days[yesterday] ?? 0) + Math.floor(elapsed - sinceMidnight)
    }
  }

  // Days in a row, ending today, that met the minimum.
  let streak = 0
  if (timer) while (streak < 365 && (days[dayKey(daysAgo(streak))] ?? 0) >= timer.streak_minutes * 60) streak++

  return {
    timer,
    remaining,
    days,
    streak,
    sessionsToday: history?.today === today ? history.sessions_today : 0,
    error,
    send,
    setOptions,
    addFocus,
  }
}
