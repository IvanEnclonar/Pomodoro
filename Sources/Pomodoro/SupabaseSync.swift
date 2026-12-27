import Foundation
import Security

/// Keeps this Mac's timer and the one in Supabase the same.
///
/// The timer here always responds at once and keeps working offline. Whenever it differs
/// from the last state both sides agreed on, it's sent up; otherwise we check for changes
/// from other devices. If both changed, the server's version wins.
@MainActor
final class SupabaseSync: ObservableObject {
    static let shared = SupabaseSync()

    @Published private(set) var isUnlocked = false
    @Published private(set) var isUnlocking = false
    @Published private(set) var message = ""

    private weak var timerManager: TimerManager?
    private var session: Session?
    private var loop: Task<Void, Never>?
    private var nap: Task<Void, Never>?

    /// The last state both sides agreed on, and the server's number for it.
    private var agreed: (timer: SharedTimer, revision: Int)?

    /// The server's number for the newest focus history, and the one shown here.
    private var newestHistory = 0
    private var shownHistory: (revision: Int, day: String)?
    /// Whether we've checked which history this project holds since connecting.
    private var isLinked = false
    /// Whether this is the first time this Mac syncs with this project.
    private var isFirstLink = false

    /// `token` is what the server gave this Mac in return for the PIN.
    private struct Session {
        let project: Project
        let token: String
    }

    // MARK: - Turning On and Off

    func start(timerManager: TimerManager) {
        self.timerManager = timerManager
        guard loop == nil else { return }
        guard let project = try? Project(timerManager),
              let token = TokenStore.load(for: project) else {
            message = "Enter your PIN to start syncing"
            return
        }
        run(Session(project: project, token: token))
    }

    /// Stops syncing but stays unlocked for next time.
    func stop() {
        loop?.cancel()
        nap?.cancel()
        loop = nil
        session = nil
        agreed = nil
        shownHistory = nil
        isLinked = false
        isFirstLink = false
        isUnlocked = false
        timerManager?.onLocalChange = nil
        timerManager?.followsClock = false
    }

    func unlock(pin: String) async -> Bool {
        guard let timerManager, !isUnlocking else { return false }
        isUnlocking = true
        message = ""
        defer { isUnlocking = false }
        do {
            let project = try Project(timerManager)
            let data = try await send(project, "timer_unlock", body: ["p_pin": pin])
            let reply = try JSONDecoder().decode(UnlockReply.self, from: data)
            guard let token = reply.token else {
                message = reply.explanation
                return false
            }
            // Sync may have been switched off while we waited.
            guard timerManager.remoteControlEnabled else { return false }
            stop()
            TokenStore.save(token, for: project)
            run(Session(project: project, token: token))
            return true
        } catch {
            message = Self.describe(error)
            return false
        }
    }

    func lock() async {
        guard let session else { return }
        stop()
        TokenStore.delete(for: session.project)
        message = "Enter your PIN to start syncing"
        // Best effort: also forget this Mac on the server.
        _ = try? await send(session.project, "timer_lock", body: ["p_token": session.token])
    }

    // MARK: - Sync Loop

    private func run(_ session: Session) {
        self.session = session
        isUnlocked = true
        message = "Connecting…"
        timerManager?.followsClock = true
        timerManager?.onLocalChange = { [weak self] in
            MainActor.assumeIsolated { self?.nap?.cancel() }
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = await self?.step() else { return }
                await self?.rest(for: delay)
            }
        }
    }

    private func rest(for delay: Duration) async {
        guard delay > .zero, !Task.isCancelled else { return }
        let nap = Task { _ = try? await Task.sleep(for: delay) }
        self.nap = nap
        await nap.value
    }

    /// One exchange with the server. Returns how long to wait before the next, or nil to stop.
    private func step() async -> Duration? {
        guard let timerManager else { return nil }
        do {
            if !isLinked {
                let history = try await history()
                guard !Task.isCancelled else { return nil }
                isFirstLink = timerManager.link(historyID: history.history_id)
                isLinked = true
            }
            if let agreed, timerManager.shared != agreed.timer {
                try await push(timerManager, from: agreed.revision)
            } else {
                try await pull(timerManager)
            }
            guard !Task.isCancelled else { return nil }
            try await syncHistory(timerManager)
            guard !Task.isCancelled else { return nil }
            setMessage("Synced")
            if !timerManager.pendingFocus.isEmpty { return .zero }
            // Something changed while we were waiting for the reply: send it straight away.
            // Not during an open session, when the timer is set aside and may stay different.
            if let agreed, timerManager.shared != agreed.timer, !timerManager.isOpenSession { return .zero }
            return .seconds(3)
        } catch {
            guard !Task.isCancelled else { return nil }
            if case SyncError.http(401, _) = error {
                if let session { TokenStore.delete(for: session.project) }
                stop()
                message = "Enter your PIN again to keep syncing"
                return nil
            }
            setMessage(Self.describe(error))
            return .seconds(5)
        }
    }

    private func pull(_ timerManager: TimerManager) async throws {
        let before = timerManager.shared
        let reply = try await call("timer_get", body: [:])
        guard !Task.isCancelled, !timerManager.isOpenSession else { return }

        guard let agreed else {
            // First contact. Keep this Mac's timer if it's the only one in use.
            let timer = try reply.timer()
            if reply.revision == 0 || (timerManager.timerState != .stopped && timer.state == .stopped) {
                self.agreed = (timer, reply.revision)
            } else {
                let mine = timerManager.shared
                try adopt(reply, timerManager, keepSpan: false)
                // The Mac is where the settings were chosen, so keep them the first time.
                if isFirstLink { timerManager.keepSettings(from: mine) }
            }
            return
        }
        // If the user did something meanwhile, leave it: the next step sends it.
        guard reply.revision != agreed.revision, timerManager.shared == before else { return }
        try adopt(reply, timerManager, keepSpan: false)
    }

    private func push(_ timerManager: TimerManager, from revision: Int) async throws {
        let sent = timerManager.shared
        let reply = try await call("timer_put", body: ["p_state": Self.encode(sent, focusStart: timerManager.focusStartedAt), "p_revision": revision])
        guard !Task.isCancelled else { return }

        let result = try reply.timer()
        if reply.accepted, result.state == sent.state, result.session == sent.session {
            agreed = (sent, reply.revision)
        } else if !timerManager.isOpenSession {
            // Another device got there first, or the session ended on the way.
            try adopt(reply, timerManager, keepSpan: true)
        }
    }

    private func adopt(_ reply: TimerReply, _ timerManager: TimerManager, keepSpan: Bool) throws {
        let timer = try reply.timer()
        timerManager.adopt(timer, focusStart: reply.focusStart, keepSpan: keepSpan)
        agreed = (timer, reply.revision)
        // The running session may have moved into the history, so count again.
        shownHistory = nil
    }

    /// Sends focus time recorded here, then shows the shared history if it changed.
    private func syncHistory(_ timerManager: TimerManager) async throws {
        let pending = timerManager.pendingFocus
        if !pending.isEmpty {
            _ = try await request("focus_log", body: [
                "p_entries": pending.entries.map {
                    ["id": $0.id.uuidString, "day": $0.day, "seconds": $0.seconds, "sessions": $0.sessions]
                },
                "p_spans": pending.spans.map {
                    ["started_ago": -$0.start.timeIntervalSinceNow, "ended_ago": -$0.end.timeIntervalSinceNow]
                },
                "p_completed": pending.completed.map { -$0.timeIntervalSinceNow },
            ])
            timerManager.confirmSent(pending)
        } else if let shownHistory, shownHistory == (newestHistory, timerManager.todayKey) {
            return
        }
        let history = try await history()
        guard !Task.isCancelled, timerManager.pendingFocus.isEmpty else { return }
        timerManager.applyHistory(history.days, sessionsToday: history.sessions_today)
        newestHistory = history.focus_revision
        shownHistory = (history.focus_revision, timerManager.todayKey)
    }

    private func history() async throws -> HistoryReply {
        let data = try await request("focus_get", body: ["p_zone": TimeZone.current.identifier])
        return try JSONDecoder().decode(HistoryReply.self, from: data)
    }

    private func setMessage(_ text: String) {
        if message != text { message = text }
    }

    // MARK: - Requests

    private func call(_ function: String, body: [String: Any]) async throws -> TimerReply {
        let reply = try JSONDecoder().decode(TimerReply.self, from: await request(function, body: body))
        newestHistory = reply.focus_revision
        return reply
    }

    private func request(_ function: String, body: [String: Any]) async throws -> Data {
        guard let session else { throw CancellationError() }
        return try await send(session.project, function, body: body.merging(["p_token": session.token]) { $1 })
    }

    private func send(_ project: Project, _ function: String, body: [String: Any]) async throws -> Data {
        guard let url = URL(string: "\(project.url)/rest/v1/rpc/\(function)") else { throw SyncError.badURL }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(project.key, forHTTPHeaderField: "apikey")

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw SyncError.http(status, (try? JSONDecoder().decode(ErrorReply.self, from: data))?.message)
        }
        return data
    }

    private static func encode(_ timer: SharedTimer, focusStart: Date?) -> [String: Any] {
        let status: String
        switch timer.state {
        case .running: status = "running"
        case .paused:  status = "paused"
        case .stopped: status = "stopped"
        }
        var fields: [String: Any] = [
            "status": status,
            "phase": timer.session.syncName,
            "session_count": timer.sessionCount,
            "remaining_seconds": timer.remaining,
            "focus_minutes": timer.focusMinutes,
            "short_break_minutes": timer.shortBreakMinutes,
            "long_break_minutes": timer.longBreakMinutes,
            "auto_start_breaks": timer.autoStartBreaks,
            "streak_minutes": timer.streakMinutes,
        ]
        if let focusStart { fields["focus_elapsed"] = max(0, -focusStart.timeIntervalSinceNow) }
        if let endsAt = timer.endsAt { fields["seconds_left"] = endsAt.timeIntervalSinceNow }
        return fields
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case SyncError.badURL:
            return "Enter the project URL, starting with https://"
        case SyncError.http(404, _):
            return "This project needs the latest setup SQL"
        case SyncError.http(let status, let details):
            return details ?? "Supabase returned an error (\(status))"
        case is URLError:
            return "Can't reach Supabase. The timer still works on this Mac."
        default:
            return "Unexpected reply from Supabase"
        }
    }
}

// MARK: - Supporting Types

private struct Project {
    let url: String
    let key: String

    init(_ timerManager: TimerManager) throws {
        var url = timerManager.supabaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        while url.hasSuffix("/") { url.removeLast() }
        // The PIN goes to this address, so insist on encryption except on this Mac.
        guard let parts = URLComponents(string: url), let host = parts.host, !host.isEmpty,
              parts.scheme == "https" || (parts.scheme == "http" && ["localhost", "127.0.0.1"].contains(host))
        else { throw SyncError.badURL }
        self.url = url
        self.key = timerManager.supabaseKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private enum SyncError: Error {
    case badURL
    case http(Int, String?)
}

private struct ErrorReply: Decodable {
    let message: String?
}

private struct UnlockReply: Decodable {
    let token: String?
    let error: String?
    let retry_after: Double?

    var explanation: String {
        switch error {
        case "no_pin": return "No PIN has been set in this project yet"
        case "locked":
            let minutes = Int(((retry_after ?? 60) / 60).rounded(.up))
            return "Too many wrong tries. Try again in \(minutes) min."
        default: return "Wrong PIN"
        }
    }
}

/// What the database functions return.
private struct TimerReply: Decodable {
    let accepted: Bool
    let revision: Int
    let status: String
    let phase: String
    let session_count: Int
    let remaining_seconds: Int
    let seconds_left: Double?
    let focus_minutes: Int
    let short_break_minutes: Int
    let long_break_minutes: Int
    let auto_start_breaks: Bool
    let streak_minutes: Int
    let focus_revision: Int
    let focus_elapsed: Double?
    /// `seconds_left` counts from when the reply arrived.
    private let received = Date()

    private enum CodingKeys: String, CodingKey {
        case accepted, revision, status, phase, session_count, remaining_seconds, seconds_left
        case focus_minutes, short_break_minutes, long_break_minutes, auto_start_breaks
        case streak_minutes, focus_revision, focus_elapsed
    }

    var focusStart: Date? { focus_elapsed.map { received.addingTimeInterval(-$0) } }

    func timer() throws -> SharedTimer {
        let state: TimerState
        switch status {
        case "running": state = .running
        case "paused":  state = .paused
        case "stopped": state = .stopped
        default: throw URLError(.cannotParseResponse)
        }
        guard let session = SessionState(syncName: phase), (state == .running) == (seconds_left != nil) else {
            throw URLError(.cannotParseResponse)
        }
        return SharedTimer(
            state: state,
            session: session,
            sessionCount: session_count,
            remaining: state == .running ? 0 : remaining_seconds,
            endsAt: seconds_left.map { received.addingTimeInterval($0) },
            focusMinutes: focus_minutes,
            shortBreakMinutes: short_break_minutes,
            longBreakMinutes: long_break_minutes,
            autoStartBreaks: auto_start_breaks,
            streakMinutes: streak_minutes
        )
    }
}

private struct HistoryReply: Decodable {
    let history_id: String
    let focus_revision: Int
    let days: [String: Int]
    let sessions_today: Int
}

/// Keeps this Mac's token in the Keychain, one per project.
private enum TokenStore {
    private static func query(_ project: Project) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Pomodoro Supabase",
            kSecAttrAccount as String: project.url,
        ]
    }

    static func load(for project: Project) -> String? {
        var query = query(project)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String, for project: Project) {
        let value = [kSecValueData as String: Data(token.utf8)]
        if SecItemUpdate(query(project) as CFDictionary, value as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query(project).merging(value) { $1 } as CFDictionary, nil)
        }
    }

    static func delete(for project: Project) {
        SecItemDelete(query(project) as CFDictionary)
    }
}
