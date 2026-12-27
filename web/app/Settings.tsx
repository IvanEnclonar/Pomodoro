import { useState, type ReactNode } from 'react'
import { playSound, SOUND_NAMES, unlockSound, type SoundName } from '@/lib/sounds'
import type { Options, Timer, TimerState } from '@/lib/useTimer'
import { ACCENTS, APPEARANCES, FONTS, type Preferences } from '@/lib/usePreferences'
import LogTime, { daysWithTime, LoggedToast, type LoggedTime } from './LogTime'
import { Dialog, Icon, Segmented } from './ui'

function Section({ title, children }: { title: string; children: ReactNode }) {
  return (
    <section>
      <h2>{title}</h2>
      <div className="card">{children}</div>
    </section>
  )
}

function Row({ title, detail, children }: { title: string; detail?: string; children: ReactNode }) {
  return (
    <div className="setting">
      <div>
        <div>{title}</div>
        {detail && <div className="small muted">{detail}</div>}
      </div>
      {children}
    </div>
  )
}

interface StepperProps {
  name: string
  value: number
  min: number
  max: number
  step: number
  onChange: (value: number) => void
}

function Stepper({ name, value, min, max, step, onChange }: StepperProps) {
  return (
    <div className="stepper" role="group" aria-label={name}>
      <button aria-label={`Less, ${name}`} disabled={value <= min} onClick={() => onChange(Math.max(min, value - step))}>
        <Icon name="minus" size={12} />
      </button>
      <span aria-live="polite">{value} min</span>
      <button aria-label={`More, ${name}`} disabled={value >= max} onClick={() => onChange(Math.min(max, value + step))}>
        <Icon name="plus" size={12} />
      </button>
    </div>
  )
}

interface Props {
  state: TimerState
  timer: Timer
  preferences: Preferences
  onChange: (changes: Partial<Preferences>) => void
  onLock: () => void
  onClose: () => void
}

export default function Settings({ state, timer, preferences, onChange, onLock, onClose }: Props) {
  const [isRemoving, setIsRemoving] = useState(false)
  const [removed, setRemoved] = useState<LoggedTime | null>(null)
  // Shown at once, before the server confirms.
  const [draft, setDraft] = useState<Partial<Options>>({})
  const options: Options = { ...timer, ...draft }

  async function setOption(change: Partial<Options>) {
    setDraft((old) => ({ ...old, ...change }))
    await state.setOptions(change)
    // Drop it unless it was changed again while we waited.
    setDraft((old) => {
      const next = { ...old }
      for (const key of Object.keys(change) as (keyof Options)[]) if (next[key] === change[key]) delete next[key]
      return next
    })
  }

  return (
    <Dialog label="Settings" className="settings" onClose={onClose}>
      <button className="settings-close" aria-label="Close settings" title="Close" onClick={onClose}>
        <Icon name="close" size={14} />
      </button>
      {state.error && <p role="alert" className="danger">{state.error}</p>}

      <Section title="Appearance">
        <Row title="Theme" detail="Light, dark, or match this device">
          <Segmented label="Theme" options={APPEARANCES} value={preferences.appearance} onChange={(appearance) => onChange({ appearance })} />
        </Row>
        <Row title="Accent color" detail="Focus sessions, charts and switches">
          <div className="swatches">
            {ACCENTS.map((accent) => (
              <button
                key={accent}
                data-accent={accent}
                title={accent[0].toUpperCase() + accent.slice(1)}
                aria-label={accent}
                aria-pressed={accent === preferences.accent}
                onClick={() => onChange({ accent })}
              />
            ))}
          </div>
        </Row>
        <Row title="Display font" detail="Timer and headings">
          <Segmented label="Display font" options={FONTS} value={preferences.font} className={(f) => `font-${f}`} onChange={(font) => onChange({ font })} />
        </Row>
      </Section>

      <Section title="Durations">
        <Row title="Focus session" detail="How long each block of work runs">
          <Stepper name="Focus session" value={options.focus_minutes} min={5} max={120} step={5} onChange={(focus_minutes) => setOption({ focus_minutes })} />
        </Row>
        <Row title="Short break" detail="Between focus sessions">
          <Stepper name="Short break" value={options.short_break_minutes} min={1} max={30} step={1} onChange={(short_break_minutes) => setOption({ short_break_minutes })} />
        </Row>
        <Row title="Long break" detail="After every fourth session">
          <Stepper name="Long break" value={options.long_break_minutes} min={5} max={60} step={5} onChange={(long_break_minutes) => setOption({ long_break_minutes })} />
        </Row>
      </Section>

      <Section title="Behavior">
        <Row title="Auto-start breaks" detail="Begin the break as soon as focus ends">
          <input
            type="checkbox"
            role="switch"
            className="switch"
            aria-label="Auto-start breaks"
            checked={options.auto_start_breaks}
            onChange={(e) => setOption({ auto_start_breaks: e.target.checked })}
          />
        </Row>
        <Row title="Streak minimum" detail="Focus a day needs to keep your streak">
          <Stepper name="Streak minimum" value={options.streak_minutes} min={1} max={120} step={5} onChange={(streak_minutes) => setOption({ streak_minutes })} />
        </Row>
        <Row title="Completion sound">
          <div className="sound">
            <select aria-label="Completion sound" value={preferences.sound} onChange={(e) => onChange({ sound: e.target.value as SoundName })}>
              {SOUND_NAMES.map((name) => <option key={name}>{name}</option>)}
            </select>
            <button
              className="button secondary square"
              title="Preview sound"
              aria-label="Preview sound"
              onClick={() => {
                unlockSound()
                playSound(preferences.sound)
              }}
            >
              <Icon name="speaker" size={14} />
            </button>
          </div>
        </Row>
      </Section>

      <Section title="Focus history">
        <Row title="Remove time" detail="Correct a day in the last 30 that has too much">
          <button className="button secondary" disabled={daysWithTime(state.days).length === 0} onClick={() => setIsRemoving(true)}>
            Remove…
          </button>
        </Row>
      </Section>

      <Section title="Sync">
        <Row title="This device is connected" detail="Shares one timer and history with your Mac">
          <button className="button secondary" onClick={onLock}>Lock</button>
        </Row>
      </Section>

      {isRemoving && <LogTime state={state} mode="remove" onSave={setRemoved} onClose={() => setIsRemoving(false)} />}
      {removed && <LoggedToast key={removed.day + removed.seconds} entry={removed} state={state} onDone={() => setRemoved(null)} />}
    </Dialog>
  )
}
