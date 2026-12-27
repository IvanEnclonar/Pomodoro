import { useEffect, useRef } from 'react'
import { clock, describe, openClock } from '@/lib/format'
import type { useOpenSession } from '@/lib/useOpenSession'
import { phaseSeconds, type Phase, type Timer, type TimerState } from '@/lib/useTimer'
import { IconButton, Toast } from './ui'

export const PHASE_NAMES: Record<Phase, string> = {
  focus: 'Focus',
  shortBreak: 'Short break',
  longBreak: 'Long break',
}

function sessionDetail(timer: Timer) {
  const inCycle = timer.session_count % 4
  if (timer.phase === 'focus') return `Session ${inCycle + 1} of 4`
  if (timer.phase === 'shortBreak') return `After session ${inCycle}`
  return 'Cycle complete'
}

const SIZE = 300
const LINE = 4
const RADIUS = (SIZE - LINE) / 2
/** Space left on each side of an arc, as a fraction of the circle. */
const GAP = 5 / 360

function Arc({ from, to, className }: { from: number; to: number; className: string }) {
  return (
    <circle
      className={className}
      cx={SIZE / 2}
      cy={SIZE / 2}
      r={RADIUS}
      pathLength={1}
      strokeDasharray={`${to - from} 1`}
      strokeDashoffset={-from}
    />
  )
}

/** One arc per session in the round: finished ones are solid, the current one fills. */
function CycleRing({ timer, remaining }: { timer: Timer; remaining: number }) {
  const completed = timer.phase === 'longBreak' ? 4 : timer.session_count % 4
  const progress = Math.min(Math.max(1 - remaining / phaseSeconds(timer), 0), 1)
  return (
    <svg className="ring" viewBox={`0 0 ${SIZE} ${SIZE}`} role="img" aria-label={`${PHASE_NAMES[timer.phase]}, ${sessionDetail(timer)}`}>
      {[0, 1, 2, 3].map((i) => {
        const start = i / 4 + GAP
        const end = (i + 1) / 4 - GAP
        const fraction = i < completed ? 1 : timer.phase === 'focus' && i === completed ? progress : 0
        return (
          <g key={i}>
            <Arc className="ring-track" from={start} to={end} />
            {fraction > 0 && <Arc className="ring-fill" from={start} to={start + (end - start) * fraction} />}
          </g>
        )
      })}
    </svg>
  )
}

interface Props {
  state: TimerState
  timer: Timer
  open: ReturnType<typeof useOpenSession>
  /** Whether a dialog is in front, so keys shouldn't reach the timer. */
  covered: boolean
}

export default function TimerView({ state, timer, open, covered }: Props) {
  const isRunning = timer.status === 'running'
  const toggleTimer = () => state.send(isRunning ? 'pause' : 'start')

  // Space starts and pauses; Return logs an open session.
  const onKey = useRef<(e: KeyboardEvent) => void>()
  onKey.current = (e) => {
    if (covered || e.repeat || e.metaKey || e.ctrlKey || e.altKey) return
    // A focused button handles its own keys, except after a mouse click has left focus on it.
    if (e.target instanceof HTMLElement && e.target.matches(':focus-visible')) return
    if (e.key === ' ') {
      e.preventDefault()
      if (open.isOpen) open.toggle()
      else toggleTimer()
    } else if (e.key === 'Enter' && open.isOpen && open.elapsed > 0) {
      e.preventDefault()
      open.log()
    }
  }
  useEffect(() => {
    const listener = (e: KeyboardEvent) => onKey.current?.(e)
    window.addEventListener('keydown', listener)
    return () => window.removeEventListener('keydown', listener)
  }, [])

  return (
    <main className="timer">
      {open.isOpen ? (
        <>
          <div className="dial">
            {/* One unbroken ring: an open session has no place in the cycle. */}
            <svg className="ring" viewBox={`0 0 ${SIZE} ${SIZE}`} role="img" aria-label="Open session">
              <circle className="ring-track" cx={SIZE / 2} cy={SIZE / 2} r={RADIUS} />
            </svg>
            <div className={`clock ${open.elapsed >= 3600 ? 'long' : ''}`} role="timer">{openClock(open.elapsed)}</div>
          </div>
          <div className="controls">
            <IconButton icon={open.running ? 'pause' : 'play'} label={open.running ? 'Pause' : 'Resume'} onClick={open.toggle} />
            <IconButton primary icon="check" label={`Log ${describe(open.elapsed)}`} disabled={open.elapsed === 0} onClick={open.log} />
            <IconButton icon="close" label="Discard" onClick={open.discard} />
          </div>
        </>
      ) : (
        <>
          <div className="dial">
            <CycleRing timer={timer} remaining={state.remaining} />
            {timer.phase !== 'focus' && (
              <div className={`phase ${timer.phase}`} aria-hidden="true">{PHASE_NAMES[timer.phase]}</div>
            )}
            <div className={`clock ${state.remaining >= 6000 ? 'long' : ''}`} role="timer">{clock(state.remaining)}</div>
          </div>
          <div className="controls">
            <IconButton icon="stopwatch" label="Track without a timer" onClick={open.start} />
            <IconButton
              primary
              icon={isRunning ? 'pause' : 'play'}
              label={isRunning ? 'Pause' : timer.status === 'paused' ? 'Resume' : 'Start'}
              onClick={toggleTimer}
            />
            <IconButton icon="skip" label="Skip" onClick={() => state.send('skip')} />
          </div>
        </>
      )}
      {open.toast && (
        <Toast key={open.toast.message} message={open.toast.message} onUndo={open.undo} onDone={open.clearToast} />
      )}
    </main>
  )
}
