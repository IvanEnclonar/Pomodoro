let audio: AudioContext | null = null

/** Browsers only allow sound after a tap, so call this from a button press. */
export function unlockSound() {
  audio ??= new AudioContext()
  if (audio.state === 'suspended') audio.resume()
}

/** Notes as [frequency, seconds after the start], and how long each rings. */
const SOUNDS = {
  Ping: { notes: [[1320, 0]], ring: 1 },
  Chime: { notes: [[659, 0], [880, 0.25]], ring: 1.2 },
  Bell: { notes: [[523, 0], [1046, 0], [1568, 0]], ring: 2.4 },
  Rise: { notes: [[523, 0], [659, 0.14], [784, 0.28], [1046, 0.42]], ring: 0.7 },
  None: { notes: [], ring: 0 },
} satisfies Record<string, { notes: number[][]; ring: number }>

export type SoundName = keyof typeof SOUNDS
export const SOUND_NAMES = Object.keys(SOUNDS) as SoundName[]

export function playSound(name: SoundName) {
  if (!audio) return
  const { notes, ring } = SOUNDS[name]
  for (const [frequency, delay] of notes) {
    const start = audio.currentTime + delay
    const tone = audio.createOscillator()
    const volume = audio.createGain()
    tone.frequency.value = frequency
    volume.gain.setValueAtTime(0.5 / notes.length, start)
    volume.gain.exponentialRampToValueAtTime(0.0005, start + ring)
    tone.connect(volume).connect(audio.destination)
    tone.start(start)
    tone.stop(start + ring)
  }
}
