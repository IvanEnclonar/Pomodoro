// The same wording and rounding as the Mac app.

const pad = (n: number) => n.toString().padStart(2, '0')

/** "25:00" */
export function clock(seconds: number) {
  return `${pad(Math.floor(seconds / 60))}:${pad(seconds % 60)}`
}

/** Count-up clock: "12:47", or "1:02:05" past an hour. */
export function openClock(seconds: number) {
  const h = Math.floor(seconds / 3600)
  return h > 0 ? `${h}:${pad(Math.floor((seconds % 3600) / 60))}:${pad(seconds % 60)}` : clock(seconds)
}

/** "1h 40m", or "25m" under an hour. */
export function duration(seconds: number) {
  const h = Math.floor(seconds / 3600)
  const m = Math.floor((seconds % 3600) / 60)
  return h > 0 ? `${h}h ${m}m` : `${m}m`
}

/** "45 sec", "12 min", "1h 5m" */
export function describe(seconds: number) {
  if (seconds < 60) return `${seconds} sec`
  const minutes = Math.round(seconds / 60)
  return minutes < 60 ? `${minutes} min` : `${Math.floor(minutes / 60)}h ${minutes % 60}m`
}

/** yyyy-MM-dd in this device's time zone. */
export function dayKey(date: Date) {
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`
}

/** The date `n` days before today, at noon so clock changes can't shift the day. */
export function daysAgo(n: number) {
  const now = new Date()
  return new Date(now.getFullYear(), now.getMonth(), now.getDate() - n, 12)
}

/** "Today", "Yesterday", or "Fri, Dec 18" */
export function dayName(date: Date) {
  const key = dayKey(date)
  if (key === dayKey(daysAgo(0))) return 'Today'
  if (key === dayKey(daysAgo(1))) return 'Yesterday'
  return shortDate(date)
}

export function shortDate(date: Date) {
  return date.toLocaleDateString(undefined, { weekday: 'short', month: 'short', day: 'numeric' })
}
