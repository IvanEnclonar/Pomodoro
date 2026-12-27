import { useEffect, useRef, useState } from 'react'
import { dayKey, describe } from './format'
import type { TimerState } from './useTimer'

/** Counts up with no target while the timer is set aside. Belongs to this device. */
interface OpenSession {
  /** Seconds counted before the last pause. */
  counted: number
  /** Date.now() when it last started counting, or null while paused. */
  since: number | null
  startedAt: number | null
  /** Set if the timer was running: its revision after we paused it. */
  resume: number | null
}

interface OpenToast {
  message: string
  seconds: number
  logged: boolean
}

const KEY = 'pomodoro-open-session'

const elapsedIn = (session: OpenSession) =>
  Math.floor(session.counted + (session.since === null ? 0 : Math.max(0, Date.now() - session.since) / 1000))

export function useOpenSession({ timer, send, addFocus }: TimerState) {
  const [session, setSession] = useState<OpenSession | null>(null)
  const [toast, setToast] = useState<OpenToast | null>(null)
  const [, redraw] = useState(0)
  const busy = useRef(false)

  // Survives a reload, or a phone closing the page in the background.
  useEffect(() => {
    try {
      setSession(JSON.parse(localStorage.getItem(KEY) ?? 'null'))
    } catch {
      localStorage.removeItem(KEY)
    }
  }, [])

  function change(next: OpenSession | null) {
    setSession(next)
    if (next) localStorage.setItem(KEY, JSON.stringify(next))
    else localStorage.removeItem(KEY)
  }

  const running = session?.since != null
  useEffect(() => {
    if (!running) return
    const id = setInterval(() => redraw((n) => n + 1), 250)
    return () => clearInterval(id)
  }, [running])

  async function once(work: () => Promise<void>) {
    if (busy.current) return
    busy.current = true
    await work().finally(() => (busy.current = false))
  }

  /** Pauses the timer if it's running. Returns false if that didn't work. */
  async function setTimerAside(): Promise<number | null | false> {
    if (timer?.status !== 'running') return null
    const paused = await send('pause')
    return paused ? paused.revision : false
  }

  const start = () =>
    once(async () => {
      const resume = await setTimerAside()
      if (resume === false) return
      setToast(null)
      change({ counted: 0, since: Date.now(), startedAt: Date.now(), resume })
    })

  function toggle() {
    if (!session) return
    change(
      session.since === null
        ? { ...session, since: Date.now() }
        : { ...session, counted: elapsedIn(session), since: null },
    )
  }

  async function end(toast: OpenToast) {
    const resume = session?.resume
    change(null)
    setToast(toast)
    // Leave the timer alone if another device has used it since.
    if (resume != null && timer?.revision === resume) await send('start')
  }

  const log = () =>
    once(async () => {
      if (!session) return
      const seconds = elapsedIn(session)
      if (!(await addFocus(dayKey(new Date()), seconds))) return
      await end({ message: `Added ${describe(seconds)} to today`, seconds, logged: true })
    })

  const discard = () =>
    once(async () => {
      if (!session) return
      const seconds = elapsedIn(session)
      await end({ message: `Discarded ${describe(seconds)}`, seconds, logged: false })
    })

  /** Reopens the session the toast is about, paused, taking back any time it logged. */
  const undo = () =>
    once(async () => {
      if (!toast || session) return
      if (toast.logged && !(await addFocus(dayKey(new Date()), -toast.seconds))) return
      const resume = await setTimerAside()
      setToast(null)
      change({ counted: toast.seconds, since: null, startedAt: null, resume: resume || null })
    })

  return {
    isOpen: session !== null,
    running,
    elapsed: session ? elapsedIn(session) : 0,
    startedAt: session?.startedAt ?? null,
    toast,
    clearToast: () => setToast(null),
    start,
    toggle,
    log,
    discard,
    undo,
  }
}
