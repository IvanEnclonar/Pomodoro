import { useEffect, useRef, type ReactNode } from 'react'

const ICONS = {
  play: <path d="M5 3.4v13.2a.9.9 0 0 0 1.37.77l10.6-6.6a.9.9 0 0 0 0-1.54L6.37 2.63A.9.9 0 0 0 5 3.4z" fill="currentColor" />,
  pause: (
    <g fill="currentColor">
      <rect x="4" y="3" width="4.2" height="14" rx="1.2" />
      <rect x="11.8" y="3" width="4.2" height="14" rx="1.2" />
    </g>
  ),
  skip: (
    <g fill="currentColor">
      <path d="M3 4.3v11.4a.8.8 0 0 0 1.24.67l8.6-5.7a.8.8 0 0 0 0-1.34l-8.6-5.7A.8.8 0 0 0 3 4.3z" />
      <rect x="14.6" y="3.4" width="2.6" height="13.2" rx="1" />
    </g>
  ),
  stopwatch: (
    <g fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round">
      <circle cx="10" cy="11.4" r="6.6" />
      <path d="M10 11.4V7.6M8 2h4M10 2v2.6M15.2 5.4l1.2 1.2" />
    </g>
  ),
  check: <path d="M4 10.8l4 4.2 8-10" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" />,
  close: <path d="M4.5 4.5l11 11M15.5 4.5l-11 11" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" />,
  plus: <path d="M10 4v12M4 10h12" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" />,
  minus: <path d="M4 10h12" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" />,
  sliders: (
    <g fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round">
      <path d="M2.5 5h8M14.5 5h3M2.5 10h2.5M9 10h8.5M2.5 15h8M14.5 15h3" />
      <circle cx="12.5" cy="5" r="1.9" />
      <circle cx="7" cy="10" r="1.9" />
      <circle cx="12.5" cy="15" r="1.9" />
    </g>
  ),
  speaker: (
    <g fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round">
      <path d="M3 7.8v4.4h2.8L9.6 15.4V4.6L5.8 7.8z" />
      <path d="M12.6 7.6a3.6 3.6 0 0 1 0 4.8M15 5.4a6.8 6.8 0 0 1 0 9.2" />
    </g>
  ),
}

export type IconName = keyof typeof ICONS

export function Icon({ name, size = 15 }: { name: IconName; size?: number }) {
  return (
    <svg width={size} height={size} viewBox="0 0 20 20" aria-hidden="true">
      {ICONS[name]}
    </svg>
  )
}

interface IconButtonProps {
  icon: IconName
  label: string
  primary?: boolean
  disabled?: boolean
  onClick: () => void
}

/** Round button holding just an icon. */
export function IconButton({ icon, label, primary, disabled, onClick }: IconButtonProps) {
  return (
    <button
      className={`round ${primary ? 'primary' : 'secondary'}`}
      title={label}
      aria-label={label}
      disabled={disabled}
      onClick={onClick}
    >
      <Icon name={icon} size={primary ? 20 : 15} />
    </button>
  )
}

interface SegmentedProps<T extends string> {
  label: string
  options: readonly T[]
  value: T
  onChange: (value: T) => void
  className?: (option: T) => string
}

const capitalized = (text: string) => text[0].toUpperCase() + text.slice(1)

export function Segmented<T extends string>({ label, options, value, onChange, className }: SegmentedProps<T>) {
  return (
    <div className="segmented" role="group" aria-label={label}>
      {options.map((option) => (
        <button
          key={option}
          className={className?.(option)}
          aria-pressed={option === value}
          onClick={() => onChange(option)}
        >
          {capitalized(option)}
        </button>
      ))}
    </div>
  )
}

/** "Added 12 min to today · Undo", for six seconds. Give it a new key for each message. */
export function Toast({ message, onUndo, onDone }: { message: string; onUndo: () => void; onDone: () => void }) {
  const done = useRef(onDone)
  done.current = onDone
  useEffect(() => {
    const id = setTimeout(() => done.current(), 6000)
    return () => clearTimeout(id)
  }, [])
  return (
    <div className="toast" role="status">
      <span>{message}</span>
      <button onClick={onUndo}>Undo</button>
    </div>
  )
}

interface DialogProps {
  label: string
  className: string
  onClose: () => void
  children: ReactNode
}

/** A modal that closes with Escape or a click outside it. */
export function Dialog({ label, className, onClose, children }: DialogProps) {
  const ref = useRef<HTMLDialogElement>(null)
  useEffect(() => {
    const dialog = ref.current
    if (dialog && !dialog.open) dialog.showModal()
  }, [])
  return (
    <dialog
      ref={ref}
      className={className}
      aria-label={label}
      onClose={(e) => e.target === ref.current && onClose()}
      onMouseDown={(e) => e.target === ref.current && ref.current?.close()}
    >
      <div className="dialog-body">{children}</div>
    </dialog>
  )
}
