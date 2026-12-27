import { useCallback, useEffect, useState } from 'react'
import { SOUND_NAMES, type SoundName } from './sounds'

export const APPEARANCES = ['system', 'light', 'dark'] as const
export const ACCENTS = ['clay', 'fig', 'kraft', 'aqua', 'violet', 'graphite'] as const
export const FONTS = ['serif', 'sans', 'rounded', 'mono'] as const

/** Choices that belong to this device, as they do on the Mac. */
export interface Preferences {
  appearance: (typeof APPEARANCES)[number]
  accent: (typeof ACCENTS)[number]
  font: (typeof FONTS)[number]
  sound: SoundName
}

const KEY = 'pomodoro-preferences'
const DEFAULTS: Preferences = { appearance: 'system', accent: 'clay', font: 'serif', sound: 'Ping' }

function load(): Preferences {
  try {
    const saved = JSON.parse(localStorage.getItem(KEY) ?? '{}')
    const pick = <T,>(options: readonly T[], value: unknown, fallback: T) =>
      options.includes(value as T) ? (value as T) : fallback
    return {
      appearance: pick(APPEARANCES, saved.appearance, DEFAULTS.appearance),
      accent: pick(ACCENTS, saved.accent, DEFAULTS.accent),
      font: pick(FONTS, saved.font, DEFAULTS.font),
      sound: pick(SOUND_NAMES, saved.sound, DEFAULTS.sound),
    }
  } catch {
    return DEFAULTS
  }
}

export function usePreferences() {
  const [preferences, setPreferences] = useState(DEFAULTS)

  useEffect(() => setPreferences(load()), [])

  // The stylesheet does the rest.
  useEffect(() => {
    const { dataset } = document.documentElement
    dataset.appearance = preferences.appearance
    dataset.accent = preferences.accent
    dataset.font = preferences.font
  }, [preferences])

  const change = useCallback((changes: Partial<Preferences>) => {
    setPreferences((old) => {
      const next = { ...old, ...changes }
      localStorage.setItem(KEY, JSON.stringify(next))
      return next
    })
  }, [])

  return [preferences, change] as const
}
