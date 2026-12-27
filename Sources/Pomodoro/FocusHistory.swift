import Foundation

/// Focus time recorded on this Mac that the server hasn't confirmed yet. Kept on disk, so
/// nothing is lost if the app quits while offline. Sending any of it twice is harmless.
struct FocusLog: Codable {
    /// Time changed by hand, or recorded while sync was off.
    struct Entry: Codable {
        var id = UUID()
        let day: String
        let seconds: Int
        var sessions = 0
    }

    /// A stretch of focus on the timer.
    struct Span: Codable {
        let start: Date
        let end: Date
    }

    var entries: [Entry] = []
    var spans: [Span] = []
    /// When focus sessions ran to the end.
    var completed: [Date] = []

    var isEmpty: Bool { entries.isEmpty && spans.isEmpty && completed.isEmpty }

    /// Removes what was sent, keeping anything added since.
    mutating func removeSent(_ sent: FocusLog) {
        entries.removeFirst(sent.entries.count)
        spans.removeFirst(sent.spans.count)
        completed.removeFirst(sent.completed.count)
    }
}

/// How much of the local history the server already has, so time recorded while sync was off
/// can be told apart and sent later. The history itself is saved once a minute, but today's
/// numbers change every second, so they're kept separately.
struct SyncedFocus: Codable {
    var historyID: String?
    var days: [String: Int] = [:]
}

struct SyncedToday: Codable {
    var day = ""
    var seconds = 0
    var sessions = 0
    /// The focus span in progress, in case the app quits before it's closed.
    var span: FocusLog.Span?
}

/// Small Codable values in UserDefaults.
enum Stored {
    static func read<Value: Decodable>(_ key: String) -> Value? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    static func write(_ value: some Encodable, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
