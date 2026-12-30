import { useState } from 'react'
import { dayKey, daysAgo, duration, shortDate } from '@/lib/format'
import type { TimerState } from '@/lib/useTimer'
import LogTime, { LoggedToast, type LoggedTime } from './LogTime'
import { Icon } from './ui'

/** 0 = none, then under 45m, under 1h 30m, under 2h, and 2h or more. */
function heatLevel(seconds: number) {
  const minutes = Math.floor(seconds / 60)
  if (seconds <= 0) return 0
  if (minutes < 45) return 1
  if (minutes < 90) return 2
  if (minutes < 120) return 3
  return 4
}

interface Day {
  date: Date
  key: string
  seconds: number
  isToday: boolean
}

function Readout({ day }: { day: Day }) {
  return (
    <span className="readout">
      <span className="muted">{shortDate(day.date)}</span> <b>{day.seconds > 0 ? duration(day.seconds) : 'No focus'}</b>
    </span>
  )
}

export default function Dashboard({ state }: { state: TimerState }) {
  const [hoveredBar, setHoveredBar] = useState<string | null>(null)
  const [hoveredCell, setHoveredCell] = useState<string | null>(null)
  const [isLogging, setIsLogging] = useState(false)
  const [logged, setLogged] = useState<LoggedTime | null>(null)

  const lastDays = (count: number): Day[] =>
    Array.from({ length: count }, (_, i) => {
      const date = daysAgo(count - 1 - i)
      const key = dayKey(date)
      return { date, key, seconds: state.days[key] ?? 0, isToday: i === count - 1 }
    })
  const week = lastDays(7)
  const month = lastDays(30)
  const peak = Math.max(1, ...week.map((d) => d.seconds))
  const total = week.reduce((sum, d) => sum + d.seconds, 0)
  const bar = week.find((d) => d.key === hoveredBar)
  const cell = month.find((d) => d.key === hoveredCell)

  return (
    <main className="dashboard">
      <section>
        <div className="today-header">
          <div>
            <p className="small muted">
              {new Date().toLocaleDateString(undefined, { weekday: 'long', month: 'long', day: 'numeric' })}
            </p>
            <h1>Today</h1>
          </div>
          <button className="button secondary" title="Add focus time you forgot to track" onClick={() => setIsLogging(true)}>
            <Icon name="plus" size={12} /> Log time
          </button>
        </div>
        <dl className="stats">
          <div><dd>{duration(state.days[dayKey(new Date())] ?? 0)}</dd><dt>Focused</dt></div>
          <div><dd>{state.sessionsToday}</dd><dt>Sessions</dt></div>
          <div><dd>{state.streak === 1 ? '1 day' : `${state.streak} days`}</dd><dt>Streak</dt></div>
        </dl>
      </section>

      <section>
        <div className="section-header">
          <h2>Last 7 days</h2>
          {bar ? <Readout day={bar} /> : <span className="readout muted">{duration(total)} total</span>}
        </div>
        <div className="week" onPointerLeave={() => setHoveredBar(null)}>
          {week.map((day) => {
            const isHovered = day.key === hoveredBar
            // Today's total shows by default; pointing at any day shows that day's instead.
            const showsLabel = isHovered || (!bar && day.isToday && day.seconds >= 60)
            return (
              <div
                key={day.key}
                className={`day ${day.isToday ? 'today' : ''} ${isHovered ? 'hovered' : ''}`}
                role="img"
                aria-label={`${shortDate(day.date)}: ${day.seconds > 0 ? duration(day.seconds) : 'No focus'}`}
                onPointerEnter={() => setHoveredBar(day.key)}
              >
                <div className="column">
                  {showsLabel && <span className="bar-label">{duration(day.seconds)}</span>}
                  <div className="bar" style={{ height: day.seconds > 0 ? `max(3px, var(--bar-height) * ${day.seconds / peak})` : 0 }} />
                </div>
                <span className="weekday">{day.date.toLocaleDateString(undefined, { weekday: 'narrow' })}</span>
              </div>
            )
          })}
        </div>
      </section>

      <section>
        <div className="section-header">
          <h2>Last 30 days</h2>
          {cell ? (
            <Readout day={cell} />
          ) : (
            <span className="legend muted">
              Less {[0, 1, 2, 3, 4].map((level) => <i key={level} className={`heat-${level}`} />)} More
            </span>
          )}
        </div>
        <div className="month" onPointerLeave={() => setHoveredCell(null)}>
          {['S', 'M', 'T', 'W', 'T', 'F', 'S'].map((name, i) => <span key={i} className="muted">{name}</span>)}
          {month.map((day, i) => (
            <div
              key={day.key}
              className={`cell heat-${heatLevel(day.seconds)} ${day.isToday ? 'today' : ''}`}
              style={i === 0 ? { gridColumnStart: day.date.getDay() + 1 } : undefined}
              role="img"
              aria-label={`${shortDate(day.date)}: ${day.seconds > 0 ? duration(day.seconds) : 'No focus'}`}
              onPointerEnter={() => setHoveredCell(day.key)}
            />
          ))}
        </div>
      </section>

      {isLogging && <LogTime state={state} mode="add" onSave={setLogged} onClose={() => setIsLogging(false)} />}
      {logged && <LoggedToast key={logged.day + logged.seconds} entry={logged} state={state} onDone={() => setLogged(null)} />}
    </main>
  )
}
