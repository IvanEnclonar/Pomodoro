import SwiftUI

/// A change made to a day's focus time by hand, kept so it can be undone.
struct LoggedTime: Identifiable, Equatable {
    let id = UUID()
    let date: Date
    /// Negative when time was removed.
    let seconds: Int

    /// "Added 1h 30m to yesterday", "Removed 25m from today"
    var message: String {
        let isNamed = Calendar.current.isDateInToday(date) || Calendar.current.isDateInYesterday(date)
        let day = isNamed ? Self.dayName(date).lowercased() : Self.dayName(date)
        let amount = Paper.duration(seconds: abs(seconds))
        return seconds < 0 ? "Removed \(amount) from \(day)" : "Added \(amount) to \(day)"
    }

    /// "Today", "Yesterday", or "Fri, Dec 18"
    static func dayName(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
}

/// Popover for changing a day's focus time by hand: pick a day, type a length. The dashboard
/// uses it to add time that was never tracked, and Settings to remove time.
struct LogTimeView: View {
    enum Mode { case add, remove }

    @ObservedObject var timerManager: TimerManager
    let mode: Mode
    let onSave: (LoggedTime) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.paperTheme) private var theme
    @State private var date: Date
    /// The days on offer, newest first.
    @State private var days: [Date]
    @State private var hours = ""
    @State private var minutes = ""
    @State private var wholeDay = false
    @FocusState private var hoursFocused: Bool

    init(timerManager: TimerManager, mode: Mode, onSave: @escaping (LoggedTime) -> Void) {
        self.timerManager = timerManager
        self.mode = mode
        self.onSave = onSave
        let days = mode == .add ? Self.recentDays : Self.daysWithTime(timerManager)
        _days = State(initialValue: days)
        _date = State(initialValue: days.first ?? Date())
    }

    /// The 30 days the dashboard shows, so any change can be seen there.
    private static var recentDays: [Date] {
        let today = Date()
        return (0..<30).compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: today) }
    }

    /// The recent days that have focus time to remove.
    static func daysWithTime(_ timerManager: TimerManager) -> [Date] {
        recentDays.filter { timerManager.focusTime(on: $0) > 0 }
    }

    private var typed: Int { ((Int(hours) ?? 0) * 60 + (Int(minutes) ?? 0)) * 60 }
    private var logged: Int { timerManager.focusTime(on: date) }

    /// The change to make to the day, in seconds; negative when removing.
    private var change: Int {
        if mode == .add { return typed }
        // Totals are shown in whole minutes, so typing the shown total clears the leftover seconds too.
        let clearsDay = wholeDay || (typed > 0 && typed == logged / 60 * 60)
        return clearsDay ? -logged : -typed
    }

    private var isOutOfRange: Bool { !(0...TimerManager.secondsPerDay).contains(logged + change) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(mode == .add ? "Log time" : "Remove time")
                    .font(theme.display(21))
                Text(mode == .add ? "Add focus time you forgot to track" : "Take focus time off a day")
                    .font(.system(size: 12))
                    .foregroundStyle(Paper.textMuted)
            }

            row("Day") {
                Picker("Day", selection: $date) {
                    ForEach(days, id: \.self) { day in
                        Text(LoggedTime.dayName(day)).tag(day)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            row("Time") {
                HStack(spacing: 6) {
                    numberField("Hours", text: $hours, maxDigits: 2)
                        .focused($hoursFocused)
                    Text("h").foregroundStyle(Paper.textMuted).fixedSize()
                    numberField("Minutes", text: $minutes, maxDigits: 3)
                        .padding(.leading, 4)
                    Text("m").foregroundStyle(Paper.textMuted).fixedSize()
                }
                .disabled(wholeDay)
                .opacity(wholeDay ? 0.4 : 1)
            }

            if mode == .remove {
                Toggle("Remove the whole day", isOn: $wholeDay)
                    .toggleStyle(.checkbox)
            }

            Text(summary)
                .font(.system(size: 12))
                .foregroundStyle(Paper.textMuted)
                .monospacedDigit()

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(PaperButtonStyle(prominence: .secondary, height: 32, fontSize: 13, cornerRadius: 8))
                    .keyboardShortcut(.cancelAction)
                Button(mode == .add ? "Add" : "Remove", action: save)
                    .buttonStyle(PaperButtonStyle(prominence: .primary, height: 32, fontSize: 13, cornerRadius: 8))
                    .keyboardShortcut(.defaultAction)
                    .disabled(change == 0 || isOutOfRange)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Paper.text)
        .padding(20)
        .frame(width: 280)
        .background(Paper.background)
        .onAppear { hoursFocused = true }
    }

    private var summary: String {
        let current = Paper.duration(seconds: logged)
        if isOutOfRange {
            return mode == .add ? "That's more than 24 hours in one day" : "Only \(current) was logged that day"
        }
        return change == 0
            ? "Day total: \(current)"
            : "Day total: \(current) → \(Paper.duration(seconds: logged + change))"
    }

    private func save() {
        let entry = LoggedTime(date: date, seconds: change)
        guard entry.seconds != 0, !isOutOfRange else { return }
        timerManager.addFocusTime(entry.seconds, on: entry.date)
        onSave(entry)
        dismiss()
    }

    private func row<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(title).foregroundStyle(Paper.textSecondary)
            Spacer()
            control()
        }
    }

    private func numberField(_ name: String, text: Binding<String>, maxDigits: Int) -> some View {
        TextField(name, text: text, prompt: Text(verbatim: "0"))
            .labelsHidden()
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .padding(.horizontal, 8)
            .frame(width: 44, height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Paper.surface))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Paper.border))
            .accessibilityLabel(name)
            .onChange(of: text.wrappedValue) { _, newValue in
                let digits = String(newValue.filter { ("0"..."9").contains($0) }.prefix(maxDigits))
                if digits != newValue { text.wrappedValue = digits }
            }
    }
}

// MARK: - Undo

extension View {
    /// Shows "Added 1h 30m to yesterday · Undo" for a few seconds after a change made by hand.
    func loggedTimeToast(_ entry: Binding<LoggedTime?>, timerManager: TimerManager) -> some View {
        overlay(alignment: .bottom) {
            if let logged = entry.wrappedValue {
                UndoToastView(message: logged.message) {
                    timerManager.addFocusTime(-logged.seconds, on: logged.date)
                    entry.wrappedValue = nil
                }
                .padding(.bottom, 20)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: logged.id) {
                    try? await Task.sleep(for: .seconds(6))
                    if entry.wrappedValue?.id == logged.id { entry.wrappedValue = nil }
                }
            }
        }
        .animation(.snappy, value: entry.wrappedValue)
    }
}
