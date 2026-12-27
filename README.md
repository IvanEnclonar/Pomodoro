# 🍅 Pomodoro

A minimal, native macOS Pomodoro Timer that lives in your menu bar. Built with SwiftUI — no Xcode required.

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-blue) ![Swift](https://img.shields.io/badge/Swift-6.0-orange) ![License](https://img.shields.io/badge/license-MIT-green)

## Features

- **⏱ Pomodoro Timer** — Focus / Short Break / Long Break cycle with 4-session rounds
- **📊 Dashboard** — Today's focus time, session count, streak tracker, weekly bar chart, and 30-day heatmap
- **✍️ Log Forgotten Time** — Add focus time you forgot to track to any of the last 30 days, or remove time from a day in Settings, with undo
- **🔥 Streak Tracking** — Configurable daily minimum (default: 25 min) to count toward your streak
- **🔔 Completion Sound** — Choose from 14 macOS system sounds (Ping, Glass, Hero, etc.)
- **⚙️ Customizable** — Adjustable focus/break durations, auto-start breaks toggle
- **🎨 Appearance** — Pick an accent color (Clay, Fig, Kraft, Aqua, Violet, Graphite) and a display font (Serif, Sans, Rounded, Mono); changes apply instantly
- **🖥 Menu Bar App** — Lives in the menu bar with a live countdown and a mark showing where you are in the four-session round; click it for controls and today's stats. No Dock icon
- **💾 Persistent Stats** — 365 days of focus history saved via UserDefaults
- **📱 Sync Across Devices** — Use the same timer on your Mac, phone and any browser, even while the Mac is off

## Build & Run

No Xcode project needed — just a shell script:

```bash
git clone https://github.com/ivanenclonar/Pomodoro.git
cd Pomodoro
bash build.sh
open Pomodoro.app
```

### Requirements

- macOS 15 (Sequoia) or later
- Apple Silicon (arm64)
- Xcode Command Line Tools (`xcode-select --install`)

## Usage

1. **Start/Pause** — Click play/pause in the window or use the menu bar dropdown
2. **Show Window** — Click the menu bar item → "Open Pomodoro" (⌘O)
3. **Dashboard** — Switch to the Dashboard tab (⌘2) to see your stats, streak, and heatmap; click **Log time** to add hours you forgot to track
4. **Settings** — ⌘, to configure durations, sounds, and streak minimum
5. **Quit** — Menu bar → "Quit Pomodoro" (⌘Q)

## Sync Across Devices

Optional. [Supabase](https://supabase.com) holds the timer and your sign-in, and [Vercel](https://vercel.com) serves the web page. Both have free plans that cover personal use.

A running timer is stored as the time it ends, so it carries on with every device off. Focus history stays on the Mac: sessions that run while the Mac app is closed or asleep don't count toward your stats.

### 1. Set up Supabase

1. Create a project at [supabase.com](https://supabase.com).
2. Open the **SQL Editor**, paste in all of [`supabase/migrations/20261227000000_timers.sql`](supabase/migrations/20261227000000_timers.sql), and run it once.
3. Under **Authentication → Users**, add a user with your email and a strong password, already confirmed.
4. In the **Authentication** sign-in settings, turn off new sign-ups so nobody else can create an account.
5. From the project's API settings, copy the **project URL** and the **publishable key** (called the **anon key** in older projects). Never use the secret or `service_role` key.

If you set up the earlier remote control version, its table can be changed by anyone who has your key. Once you've switched over, remove it with `drop table public.timer_state;`.

### 2. Connect the Mac app

Rebuild the app, then open Settings (⌘,) → **Sync**, turn on **Sync across devices**, enter the URL and key, and sign in.

### 3. Deploy the web page

Try it locally first:

```bash
cd web
cp .env.local.example .env.local   # then fill in the URL and key
npm install
npm run dev                        # open http://localhost:3000
```

Then on Vercel:

1. Import the GitHub repository as a new project.
2. Set **Root Directory** to `web`.
3. Add `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_ANON_KEY` as environment variables.
4. Deploy. Vercel deploys again on every push to `main`.

`npm run build` writes plain files to `web/out`, so any static host works too.

### Good to know

- The page chimes when a session ends while it's open. It can't ring while your phone is locked.
- Supabase pauses free projects after a week without use. Resume it from the Supabase dashboard.

## Project Structure

```
Sources/Pomodoro/
├── PomodoroApp.swift      # App entry, WindowGroup, MenuBarExtra
├── TimerManager.swift     # Timer logic, persistence, streak calculation
├── ContentView.swift      # Main window: Timer / Dashboard switcher and timer screen
├── StatsView.swift        # Dashboard: stats, weekly chart, heatmap
├── LogTimeView.swift      # Popover for adding or removing a day's focus time by hand
├── SettingsView.swift     # Preferences: durations, sound, streak min, remove time, sync
├── MenuBarView.swift      # Menu bar label (live cycle mark + countdown) and popover
├── Paper.swift            # Warm "Paper" palette, type, and shared components
├── SupabaseSync.swift     # Sign-in and two-way timer sync with Supabase via URLSession
└── GlassEffect.swift      # macOS 26 glass / material view modifiers

scripts/make_icon.swift    # Renders AppIcon.icns and the web icon (swift scripts/make_icon.swift)

supabase/migrations/       # Timer table, access rules and the functions that change it

web/                       # Web timer (static Next.js page)
├── app/
│   ├── page.tsx           # Timer screen
│   └── Login.tsx          # Email and password sign-in
└── lib/
    ├── supabase.ts        # Supabase client
    ├── useTimer.ts        # Live timer state and commands
    └── chime.ts           # End-of-session sound
```

## License

MIT
