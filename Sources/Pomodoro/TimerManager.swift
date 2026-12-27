import SwiftUI
import Combine
import AppKit

enum SessionState: Equatable {
    case focus
    case shortBreak
    case longBreak
}

enum TimerState {
    case stopped
    case running
    case paused
}

class TimerManager: ObservableObject {
    @Published var timeRemaining: Int
    @Published var sessionState: SessionState = .focus
    @Published var timerState: TimerState = .stopped
    @Published var sessionCount: Int = 0
    
    // Configurable duration in minutes (not seconds) to make UI bindings easier
    @AppStorage("focusDurationMinutes") var focusDurationMinutes: Int = 25
    @AppStorage("shortBreakDurationMinutes") var shortBreakDurationMinutes: Int = 5
    @AppStorage("longBreakDurationMinutes") var longBreakDurationMinutes: Int = 15
    
    // Completion sound
    @AppStorage("completionSound") var completionSound: String = "Ping"
    @AppStorage("autoStartBreaks") var autoStartBreaks: Bool = false
    @AppStorage("streakMinMinutes") var streakMinMinutes: Int = 25

    // Sync across devices
    @AppStorage("supabaseUrl") var supabaseUrl: String = ""
    @AppStorage("supabaseKey") var supabaseKey: String = ""
    @AppStorage("remoteControlEnabled") var remoteControlEnabled: Bool = false
    static let availableSounds = ["Ping", "Glass", "Basso", "Blow", "Bottle", "Frog", "Funk", "Hero", "Morse", "Pop", "Purr", "Sosumi", "Submarine", "Tink"]
    
    // Data Persistence using UserDefaults
    @AppStorage("focusTimeToday") var focusTimeToday: Int = 0
    @AppStorage("sessionsCompletedToday") var sessionsCompletedToday: Int = 0
    @AppStorage("lastActiveDate") var lastActiveDate: Double = Date().timeIntervalSince1970
    
    // Focus History: [DateString (yyyy-MM-dd): TotalSeconds]
    @AppStorage("weeklyFocusHistoryData") private var weeklyFocusHistoryData: Data = Data()
    
    @Published var weeklyHistory: [String: Int] = [:]

    // Open session: counts up with no target while the timer is set aside
    @Published private(set) var isOpenSession = false
    @Published private(set) var openSessionRunning = false
    @Published private(set) var openElapsed: Int = 0
    @Published private(set) var openSessionStart: Date?
    @Published var openSessionToast: OpenSessionToast?
    private var openTimer: AnyCancellable?
    private var setAside: (state: TimerState, session: SessionState, remaining: Int)?
    
    // Streak: consecutive days meeting the minimum focus threshold
    var currentStreak: Int {
        let calendar = Calendar.current
        let fmt = dateFormatter()
        let threshold = streakMinMinutes * 60
        var streak = 0
        let today = Date()
        
        // Check today first
        let todayStr = fmt.string(from: today)
        if (weeklyHistory[todayStr] ?? 0) >= threshold {
            streak = 1
        } else {
            return 0
        }
        
        // Walk backwards from yesterday
        var dayOffset = 1
        while dayOffset < 365 {
            guard let date = calendar.date(byAdding: .day, value: -dayOffset, to: today) else { break }
            let dateStr = fmt.string(from: date)
            if (weeklyHistory[dateStr] ?? 0) >= threshold {
                streak += 1
                dayOffset += 1
            } else {
                break
            }
        }
        return streak
    }
    
    private var timer: AnyCancellable?
    private var tickCounter: Int = 0

    /// Called after the timer changes here, so sync can pass it on.
    var onLocalChange: (() -> Void)?
    /// When the running session ends. Only set while syncing: every device has to agree on
    /// the end, so time asleep counts. Without sync the timer counts ticks instead.
    private var endsAt: Date?
    var followsClock = false {
        didSet {
            guard followsClock != oldValue else { return }
            if followsClock { collectUnsyncedFocus() }
            guard timerState == .running else { return }
            endsAt = followsClock ? Date().addingTimeInterval(Double(timeRemaining)) : nil
            // Time up to now is already in the history.
            focusStartedAt = followsClock && sessionState == .focus ? Date() : nil
        }
    }

    /// When the running focus session started or resumed. Only set while syncing.
    private(set) var focusStartedAt: Date?
    /// Focus time the server doesn't have yet. Only added to while syncing.
    private(set) var pendingFocus: FocusLog = Stored.read("pendingFocus") ?? FocusLog() {
        didSet { Stored.write(pendingFocus, "pendingFocus") }
    }
    
    var progress: Double {
        let total = totalDuration(for: sessionState)
        return Double(total - timeRemaining) / Double(total)
    }
    
    var timeString: String {
        let minutes = timeRemaining / 60
        let seconds = timeRemaining % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
    
    init() {
        // Initialize timeRemaining with default 0, will be correctly set below
        self.timeRemaining = 0
        self.timeRemaining = totalDuration(for: .focus)
        
        loadWeeklyHistory()
        checkAndUpdateDailyReset()
    }
    
    // Update the display time immediately if settings change while stopped
    func updateTimeForCurrentSettings() {
        if timerState == .stopped {
            timeRemaining = totalDuration(for: sessionState)
        }
        onLocalChange?()
    }
    
    func start() {
        checkAndUpdateDailyReset()
        if timerState == .stopped {
            timeRemaining = totalDuration(for: sessionState)
        }
        timerState = .running
        endsAt = followsClock ? Date().addingTimeInterval(Double(timeRemaining)) : nil
        focusStartedAt = followsClock && sessionState == .focus ? Date() : nil
        startTicking()
        onLocalChange?()
    }

    private func startTicking() {
        let ticks = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
        guard let endsAt else {
            timer = ticks.sink { [weak self] _ in self?.tick() }
            return
        }
        // Line the ticks up with the end, so the countdown never skips or repeats a second.
        let left = max(0, endsAt.timeIntervalSinceNow)
        timer = Just(Date())
            .delay(for: .seconds(left.truncatingRemainder(dividingBy: 1)), scheduler: RunLoop.main, options: nil)
            .flatMap { ticks.prepend($0) }
            .sink { [weak self] _ in self?.tick() }
    }
    
    func pause() {
        closeFocusSpan()
        timerState = .paused
        endsAt = nil
        timer?.cancel()
        onLocalChange?()
    }
    
    func stop() {
        closeFocusSpan()
        timerState = .stopped
        endsAt = nil
        timer?.cancel()
        tickCounter = 0
        saveWeeklyHistory()
        timeRemaining = totalDuration(for: sessionState)
        onLocalChange?()
    }
    
    func skip() {
        nextSession()
    }
    
    private func tick() {
        checkAndUpdateDailyReset()
        
        if sessionState == .focus {
            focusTimeToday += 1
            // Also update today's live history so the chart is real-time
            updateTodayHistoryLive()
            if followsClock { markTodaySynced() }
        }
        
        if let endsAt {
            timeRemaining = max(0, Int(endsAt.timeIntervalSinceNow.rounded()))
            if timeRemaining == 0 {
                if sessionState == .focus { pendingFocus.completed.append(endsAt) }
                announceCompletion()
                nextSession()
            }
        } else if timeRemaining > 0 {
            timeRemaining -= 1
        } else {
            announceCompletion()
            nextSession()
        }
    }

    /// Counts the session that just ended and gets the user's attention.
    private func announceCompletion() {
        if sessionState == .focus {
            sessionsCompletedToday += 1
        }
        // Play ding sound
        NSSound(named: NSSound.Name(completionSound))?.play()
        // Show the window
        Task { @MainActor in WindowDelegate.shared.showWindow() }
    }
    
    private func nextSession() {
        stop()
        
        switch sessionState {
        case .focus:
            sessionCount += 1
            if sessionCount % 4 == 0 {
                sessionState = .longBreak
            } else {
                sessionState = .shortBreak
            }
        case .shortBreak, .longBreak:
            sessionState = .focus
        }
        
        timeRemaining = totalDuration(for: sessionState)
        
        // Auto-start breaks if enabled
        if autoStartBreaks && (sessionState == .shortBreak || sessionState == .longBreak) {
            start()
        }
    }
    
    private func totalDuration(for state: SessionState) -> Int {
        switch state {
        case .focus: return focusDurationMinutes * 60
        case .shortBreak: return shortBreakDurationMinutes * 60
        case .longBreak: return longBreakDurationMinutes * 60
        }
    }
    
    private func checkAndUpdateDailyReset() {
        let lastDate = Date(timeIntervalSince1970: lastActiveDate)
        if !Calendar.current.isDateInToday(lastDate) {
            // It's a new day, ensure the *previous* day's final time was stored
            saveDailyRecord(date: lastDate, seconds: focusTimeToday)
            
            // Reset today's stats
            focusTimeToday = 0
            sessionsCompletedToday = 0
            
            // Re-initialize today's record in the dictionary so the live chart starts at 0
            updateTodayHistoryLive() 
        } else {
            // Already today, just ensure today is in the dictionary explicitly
            updateTodayHistoryLive()
        }
        lastActiveDate = Date().timeIntervalSince1970
    }
    
    // MARK: - Focus History Logic
    
    private func dateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
    
    private func loadWeeklyHistory() {
        if let decoded = try? JSONDecoder().decode([String: Int].self, from: weeklyFocusHistoryData) {
            weeklyHistory = decoded
        }
    }
    
    private func saveWeeklyHistory() {
        pruneOldHistory()
        if let encoded = try? JSONEncoder().encode(weeklyHistory) {
            weeklyFocusHistoryData = encoded
        }
        if followsClock {
            var synced: SyncedFocus = Stored.read("syncedFocus") ?? SyncedFocus()
            synced.days = weeklyHistory
            Stored.write(synced, "syncedFocus")
            markTodaySynced()
        }
    }
    
    private func pruneOldHistory() {
        let calendar = Calendar.current
        let fmt = dateFormatter()
        let cutoff = calendar.date(byAdding: .day, value: -365, to: Date()) ?? Date()
        weeklyHistory = weeklyHistory.filter { key, _ in
            if let date = fmt.date(from: key) {
                return date >= cutoff
            }
            return false
        }
    }
    
    private func saveDailyRecord(date: Date, seconds: Int) {
        let dateString = dateFormatter().string(from: date)
        weeklyHistory[dateString] = seconds
        saveWeeklyHistory()
    }
    
    private func updateTodayHistoryLive() {
        let dateString = dateFormatter().string(from: Date())
        weeklyHistory[dateString] = focusTimeToday
        // Only persist to disk every 60 seconds
        tickCounter += 1
        if tickCounter >= 60 {
            tickCounter = 0
            saveWeeklyHistory()
        }
    }
}

// MARK: - Open Session

struct OpenSessionToast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let seconds: Int
    let logged: Bool
}

extension TimerManager {
    /// "45 sec", "12 min", "1h 5m"
    static func describe(seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) sec" }
        let minutes = Int((Double(seconds) / 60).rounded())
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60)h \(minutes % 60)m"
    }

    /// Starts counting up with no target. The timer is paused if it was running and
    /// put back exactly as it was when the open session is logged or discarded.
    func startOpenSession() {
        guard !isOpenSession else { return }
        setTimerAside()
        openSessionToast = nil
        openElapsed = 0
        openSessionStart = Date()
        isOpenSession = true
        resumeOpenSession()
    }

    func toggleOpenSession() {
        openSessionRunning ? pauseOpenSession() : resumeOpenSession()
    }

    /// Adds the open session to today's focus time, then restores the timer.
    func logOpenSession() {
        let seconds = openElapsed
        endOpenSession()
        addFocusTime(seconds)
        openSessionToast = OpenSessionToast(message: "Added \(Self.describe(seconds: seconds)) to today", seconds: seconds, logged: true)
    }

    func discardOpenSession() {
        let seconds = openElapsed
        endOpenSession()
        openSessionToast = OpenSessionToast(message: "Discarded \(Self.describe(seconds: seconds))", seconds: seconds, logged: false)
    }

    /// Reopens the session the toast refers to, paused, taking back any time it logged.
    func undoOpenSessionEnd() {
        guard let toast = openSessionToast, !isOpenSession else { return }
        openSessionToast = nil
        if toast.logged { addFocusTime(-toast.seconds) }
        setTimerAside()
        openElapsed = toast.seconds
        isOpenSession = true
    }

    private func setTimerAside() {
        setAside = (timerState, sessionState, timeRemaining)
        if timerState == .running { pause() }
    }

    private func resumeOpenSession() {
        openSessionRunning = true
        openTimer = Timer.publish(every: 1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.openElapsed += 1 }
    }

    private func pauseOpenSession() {
        openSessionRunning = false
        openTimer?.cancel()
    }

    private func endOpenSession() {
        pauseOpenSession()
        isOpenSession = false
        guard let saved = setAside else { return }
        setAside = nil
        sessionState = saved.session
        timeRemaining = saved.remaining
        if saved.state == .running {
            start()
        } else {
            timerState = saved.state
            onLocalChange?()
        }
    }

    static let secondsPerDay = 86_400

    /// Focus time recorded on the given day, in seconds.
    func focusTime(on date: Date) -> Int {
        weeklyHistory[dateFormatter().string(from: date)] ?? 0
    }

    /// Adds focus time to a day, today by default. Pass a negative amount to take it back.
    func addFocusTime(_ seconds: Int, on date: Date = Date()) {
        checkAndUpdateDailyReset()
        let before = focusTime(on: date)
        let total = max(0, before + seconds)
        // Today's total is kept separately and copied into the history on every tick.
        if Calendar.current.isDateInToday(date) { focusTimeToday = total }
        let day = dateFormatter().string(from: date)
        weeklyHistory[day] = total
        if followsClock { pendingFocus.entries.append(.init(day: day, seconds: total - before)) }
        saveWeeklyHistory()
        onLocalChange?()
    }
}

// MARK: - Sync

extension SessionState {
    /// The name used in the database.
    var syncName: String {
        switch self {
        case .focus:      return "focus"
        case .shortBreak: return "shortBreak"
        case .longBreak:  return "longBreak"
        }
    }

    init?(syncName: String) {
        switch syncName {
        case "focus":      self = .focus
        case "shortBreak": self = .shortBreak
        case "longBreak":  self = .longBreak
        default:           return nil
        }
    }
}

/// Everything about the timer that all devices share.
struct SharedTimer: Equatable {
    var state: TimerState
    var session: SessionState
    var sessionCount: Int
    /// Time left while stopped or paused; 0 while running, when `endsAt` says it instead.
    var remaining: Int
    var endsAt: Date?
    var focusMinutes: Int
    var shortBreakMinutes: Int
    var longBreakMinutes: Int
    var autoStartBreaks: Bool
    var streakMinutes: Int
}

extension TimerManager {
    var shared: SharedTimer {
        SharedTimer(
            state: timerState,
            session: sessionState,
            sessionCount: sessionCount,
            remaining: timerState == .running ? 0 : timeRemaining,
            endsAt: timerState == .running ? endsAt : nil,
            focusMinutes: focusDurationMinutes,
            shortBreakMinutes: shortBreakDurationMinutes,
            longBreakMinutes: longBreakDurationMinutes,
            autoStartBreaks: autoStartBreaks,
            streakMinutes: streakMinMinutes
        )
    }

    /// Switches to the state another device left the timer in. `focusStart` is when its
    /// focus session started. Pass `keepSpan` when the server may not know about the
    /// session that was running here.
    func adopt(_ new: SharedTimer, focusStart: Date?, keepSpan: Bool) {
        checkAndUpdateDailyReset()
        // Another device can report the end of a session just before our own tick does.
        let justEnded = timerState == .running && new.session != sessionState
            && (endsAt.map { $0.timeIntervalSinceNow < 1 } ?? false)
        if justEnded { announceCompletion() }

        if focusDurationMinutes != new.focusMinutes { focusDurationMinutes = new.focusMinutes }
        if shortBreakDurationMinutes != new.shortBreakMinutes { shortBreakDurationMinutes = new.shortBreakMinutes }
        if longBreakDurationMinutes != new.longBreakMinutes { longBreakDurationMinutes = new.longBreakMinutes }
        if autoStartBreaks != new.autoStartBreaks { autoStartBreaks = new.autoStartBreaks }
        if streakMinMinutes != new.streakMinutes { streakMinMinutes = new.streakMinutes }

        if !keepSpan { focusStartedAt = nil }
        closeFocusSpan()
        focusStartedAt = focusStart

        timer?.cancel()
        sessionState = new.session
        sessionCount = new.sessionCount
        timerState = new.state
        endsAt = new.endsAt
        if let endsAt {
            timeRemaining = max(0, Int(endsAt.timeIntervalSinceNow.rounded()))
            startTicking()
        } else {
            timeRemaining = new.remaining
            saveWeeklyHistory()
        }
    }
}

extension TimerManager {
    /// Puts back this Mac's durations and other shared settings, so they get sent.
    func keepSettings(from old: SharedTimer) {
        focusDurationMinutes = old.focusMinutes
        shortBreakDurationMinutes = old.shortBreakMinutes
        longBreakDurationMinutes = old.longBreakMinutes
        autoStartBreaks = old.autoStartBreaks
        streakMinMinutes = old.streakMinutes
        updateTimeForCurrentSettings()
    }
}

// MARK: - Shared Focus History

extension TimerManager {
    var todayKey: String { dateFormatter().string(from: Date()) }

    /// Records the focus time since the session started or resumed.
    private func closeFocusSpan() {
        guard let start = focusStartedAt else { return }
        focusStartedAt = nil
        let end = min(Date(), endsAt ?? .distantFuture)
        if end > start { pendingFocus.spans.append(.init(start: start, end: end)) }
        markTodaySynced()
    }

    private func markTodaySynced() {
        let span = focusStartedAt.map { FocusLog.Span(start: $0, end: Date()) }
        Stored.write(SyncedToday(day: todayKey, seconds: focusTimeToday, sessions: sessionsCompletedToday, span: span), "syncedToday")
    }

    /// Queues whatever was recorded while sync was off. The first time, that's everything.
    private func collectUnsyncedFocus() {
        let synced: SyncedFocus = Stored.read("syncedFocus") ?? SyncedFocus()
        let today: SyncedToday = Stored.read("syncedToday") ?? SyncedToday()
        var known = synced.days
        if !today.day.isEmpty { known[today.day] = today.seconds }
        if let span = today.span, span.end > span.start { pendingFocus.spans.append(span) }
        queueHistory(besides: known, sessions: today.day == todayKey ? today.sessions : 0)
        saveWeeklyHistory()
    }

    private func queueHistory(besides known: [String: Int], sessions: Int) {
        for (day, seconds) in weeklyHistory {
            let new = seconds - (known[day] ?? 0)
            let newSessions = day == todayKey ? max(0, sessionsCompletedToday - sessions) : 0
            if new != 0 || newSessions > 0 {
                pendingFocus.entries.append(.init(day: day, seconds: new, sessions: newSessions))
            }
        }
    }

    /// Call with the server's history ID before exchanging focus time. Returns whether this
    /// Mac hasn't synced with that history before.
    func link(historyID: String) -> Bool {
        var synced: SyncedFocus = Stored.read("syncedFocus") ?? SyncedFocus()
        guard synced.historyID != historyID else { return false }
        if synced.historyID != nil {
            // A different project, so it has none of this Mac's history.
            pendingFocus = FocusLog()
            queueHistory(besides: [:], sessions: 0)
            if focusStartedAt != nil { focusStartedAt = Date() }
        }
        synced.historyID = historyID
        Stored.write(synced, "syncedFocus")
        return true
    }

    func confirmSent(_ sent: FocusLog) {
        pendingFocus.removeSent(sent)
    }

    /// Replaces the history with the server's, plus the session running now.
    func applyHistory(_ days: [String: Int], sessionsToday: Int) {
        // Anything still waiting would vanish until the next exchange.
        guard pendingFocus.isEmpty else { return }
        var history = days
        if let start = focusStartedAt {
            let now = Date()
            let midnight = Calendar.current.startOfDay(for: now)
            history[todayKey, default: 0] += Int(now.timeIntervalSince(max(start, midnight)))
            if start < midnight {
                history[dateFormatter().string(from: start), default: 0] += Int(midnight.timeIntervalSince(start))
            }
        }
        focusTimeToday = history[todayKey] ?? 0
        history[todayKey] = focusTimeToday
        sessionsCompletedToday = sessionsToday
        lastActiveDate = Date().timeIntervalSince1970
        weeklyHistory = history
        saveWeeklyHistory()
    }
}
