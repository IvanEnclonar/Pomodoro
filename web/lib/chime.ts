let audio: AudioContext | null = null

/** Browsers only allow sound after a tap, so call this from a button press. */
export function unlockChime() {
  audio ??= new AudioContext()
  if (audio.state === 'suspended') audio.resume()
}

export function playChime() {
  if (!audio) return
  for (const [i, frequency] of [659, 880].entries()) {
    const start = audio.currentTime + i * 0.25
    const tone = audio.createOscillator()
    const volume = audio.createGain()
    tone.frequency.value = frequency
    volume.gain.setValueAtTime(0.3, start)
    volume.gain.exponentialRampToValueAtTime(0.001, start + 1.2)
    tone.connect(volume).connect(audio.destination)
    tone.start(start)
    tone.stop(start + 1.2)
  }
}
