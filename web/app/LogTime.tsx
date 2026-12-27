import { useState } from 'react'
import { dayKey, dayName, daysAgo, duration } from '@/lib/format'
import type { TimerState } from '@/lib/useTimer'
import { Dialog, Toast } from './ui'

/** A change made to a day by hand, kept so it can be undone. Negative when removed. */
export interface LoggedTime {
  day: string
  name: string
  seconds: number
}

/** The 30 days the dashboard shows, newest first. */
const recentDays = () => Array.from({ length: 30 }, (_, i) => daysAgo(i))

export const daysWithTime = (days: Record<string, number>) => recentDays().filter((d) => (days[dayKey(d)] ?? 0) > 0)

interface Props {
  state: TimerState
  mode: 'add' | 'remove'
  onSave: (entry: LoggedTime) => void
  onClose: () => void
}

export default function LogTime({ state, mode, onSave, onClose }: Props) {
  // Fixed while open, so the list doesn't change under the pointer.
  const [options] = useState(() => (mode === 'add' ? recentDays() : daysWithTime(state.days)))
  const [index, setIndex] = useState(0)
  const [hours, setHours] = useState('')
  const [minutes, setMinutes] = useState('')
  const [wholeDay, setWholeDay] = useState(false)
  const [saving, setSaving] = useState(false)

  const date = options[index] ?? daysAgo(0)
  const logged = state.days[dayKey(date)] ?? 0
  const typed = (Number(hours) * 60 + Number(minutes)) * 60
  // Totals are shown in whole minutes, so typing the shown total clears the leftover seconds too.
  const clearsDay = wholeDay || (typed > 0 && typed === Math.floor(logged / 60) * 60)
  const change = mode === 'add' ? typed : clearsDay ? -logged : -typed
  const outOfRange = logged + change < 0 || logged + change > 86_400

  const summary = outOfRange
    ? mode === 'add'
      ? 'That’s more than 24 hours in one day'
      : `Only ${duration(logged)} was logged that day`
    : change === 0
      ? `Day total: ${duration(logged)}`
      : `Day total: ${duration(logged)} → ${duration(logged + change)}`

  async function save(e: React.FormEvent) {
    e.preventDefault()
    if (change === 0 || outOfRange || saving) return
    setSaving(true)
    const saved = await state.addFocus(dayKey(date), change)
    setSaving(false)
    if (!saved) return
    onSave({ day: dayKey(date), name: dayName(date), seconds: change })
    onClose()
  }

  const digits = (value: string, max: number) => value.replace(/\D/g, '').slice(0, max)

  return (
    <Dialog label={mode === 'add' ? 'Log time' : 'Remove time'} className="log-time" onClose={onClose}>
      <form onSubmit={save}>
        <div>
          <h2>{mode === 'add' ? 'Log time' : 'Remove time'}</h2>
          <p className="small muted">{mode === 'add' ? 'Add focus time you forgot to track' : 'Take focus time off a day'}</p>
        </div>
        <label className="form-row">
          <span>Day</span>
          <select value={index} onChange={(e) => setIndex(Number(e.target.value))}>
            {options.map((d, i) => (
              <option key={i} value={i}>{dayName(d)}</option>
            ))}
          </select>
        </label>
        <div className="form-row">
          <span>Time</span>
          <span className="time-fields">
            <input aria-label="Hours" inputMode="numeric" placeholder="0" autoFocus disabled={wholeDay} value={hours} onChange={(e) => setHours(digits(e.target.value, 2))} />
            h
            <input aria-label="Minutes" inputMode="numeric" placeholder="0" disabled={wholeDay} value={minutes} onChange={(e) => setMinutes(digits(e.target.value, 3))} />
            m
          </span>
        </div>
        {mode === 'remove' && (
          <label className="check">
            <input type="checkbox" checked={wholeDay} onChange={(e) => setWholeDay(e.target.checked)} />
            Remove the whole day
          </label>
        )}
        <p className="small muted">{summary}</p>
        {state.error && <p role="alert" className="small danger">{state.error}</p>}
        <div className="form-buttons">
          <button type="button" className="button secondary" onClick={onClose}>Cancel</button>
          <button type="submit" className="button primary" disabled={change === 0 || outOfRange || saving}>
            {mode === 'add' ? 'Add' : 'Remove'}
          </button>
        </div>
      </form>
    </Dialog>
  )
}

/** "Added 1h 30m to yesterday · Undo" */
export function LoggedToast({ entry, state, onDone }: { entry: LoggedTime; state: TimerState; onDone: () => void }) {
  const name = ['Today', 'Yesterday'].includes(entry.name) ? entry.name.toLowerCase() : entry.name
  const amount = duration(Math.abs(entry.seconds))
  return (
    <Toast
      message={entry.seconds < 0 ? `Removed ${amount} from ${name}` : `Added ${amount} to ${name}`}
      onUndo={async () => {
        if (await state.addFocus(entry.day, -entry.seconds)) onDone()
      }}
      onDone={onDone}
    />
  )
}
