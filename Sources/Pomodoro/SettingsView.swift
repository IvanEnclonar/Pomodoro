import SwiftUI
import AppKit

struct SettingsView: View {
    @ObservedObject var timerManager: TimerManager
    @AppStorage(PaperTheme.accentKey) private var accent: PaperAccent = .clay
    @AppStorage(PaperTheme.fontKey) private var displayFont: PaperFont = .serif
    @AppStorage(PaperTheme.appearanceKey) private var appearance: PaperAppearance = .system
    @Environment(\.paperTheme) private var theme
    @ObservedObject private var sync = SupabaseSync.shared
    @State private var email = SupabaseSync.shared.email
    @State private var password = ""
    @State private var isRemovingTime = false
    /// The last time removed by hand, while its undo toast is showing.
    @State private var removedTime: LoggedTime?
    /// Starts at the limit so the window is placed with room for it, then shrinks to fit.
    @State private var contentHeight: CGFloat = .infinity

    /// As tall as its content, up to what fits on screen below the title bar; then it scrolls.
    private var windowHeight: CGFloat {
        min(contentHeight, (NSScreen.main?.visibleFrame.height ?? 800) - 60)
    }

    var body: some View {
        ScrollView {
            settings
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 520, height: windowHeight)
        // The toolbar has no background, so stop the content at its edge as the dashboard does.
        .clipped()
        .loggedTimeToast($removedTime, timerManager: timerManager)
        .foregroundStyle(Paper.text)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .containerBackground(Paper.background, for: .window)
        .onChange(of: timerManager.focusDurationMinutes) { _, _ in
            timerManager.updateTimeForCurrentSettings()
        }
        .onChange(of: timerManager.shortBreakDurationMinutes) { _, _ in
            timerManager.updateTimeForCurrentSettings()
        }
        .onChange(of: timerManager.longBreakDurationMinutes) { _, _ in
            timerManager.updateTimeForCurrentSettings()
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 20) {
            section("Appearance") {
                SettingsRow(title: "Theme", detail: "Light, dark, or match macOS") {
                    PaperSegmented(selection: $appearance, options: PaperAppearance.allCases, segmentPadding: 11) { option in
                        Text(option.title)
                            .font(.system(size: 13, weight: .medium))
                    }
                }
                Hairline()
                SettingsRow(title: "Accent color", detail: "Focus sessions, charts and switches") {
                    AccentSwatches(selection: $accent)
                }
                Hairline()
                SettingsRow(title: "Display font", detail: "Timer and headings") {
                    PaperSegmented(selection: $displayFont, options: PaperFont.allCases, segmentPadding: 11) { font in
                        Text(font.title)
                            .font(.system(size: 13, weight: .medium, design: font.design))
                    }
                }
            }

            section("Durations") {
                SettingsRow(title: "Focus session", detail: "How long each block of work runs") {
                    PaperStepper(value: $timerManager.focusDurationMinutes, range: 5...120, step: 5, name: "Focus session")
                }
                Hairline()
                SettingsRow(title: "Short break", detail: "Between focus sessions") {
                    PaperStepper(value: $timerManager.shortBreakDurationMinutes, range: 1...30, step: 1, name: "Short break")
                }
                Hairline()
                SettingsRow(title: "Long break", detail: "After every fourth session") {
                    PaperStepper(value: $timerManager.longBreakDurationMinutes, range: 5...60, step: 5, name: "Long break")
                }
            }

            section("Behavior") {
                SettingsRow(title: "Auto-start breaks", detail: "Begin the break as soon as focus ends") {
                    paperSwitch("Auto-start breaks", isOn: $timerManager.autoStartBreaks)
                }
                Hairline()
                SettingsRow(title: "Streak minimum", detail: "Focus a day needs to keep your streak") {
                    PaperStepper(value: $timerManager.streakMinMinutes, range: 1...120, step: 5, name: "Streak minimum")
                }
                Hairline()
                SettingsRow(title: "Completion sound") {
                    HStack(spacing: 6) {
                        Picker("Completion sound", selection: $timerManager.completionSound) {
                            ForEach(TimerManager.availableSounds, id: \.self) { sound in
                                Text(sound).tag(sound)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()

                        Button {
                            NSSound(named: NSSound.Name(timerManager.completionSound))?.play()
                        } label: {
                            Image(systemName: "speaker.wave.2")
                                .font(.system(size: 12, weight: .medium))
                                .frame(width: 32, height: 32)
                                .foregroundStyle(Paper.textSecondary)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Paper.surface))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Paper.border))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Preview sound")
                        .accessibilityLabel("Preview sound")
                    }
                }
            }

            section("Focus history") {
                SettingsRow(title: "Remove time", detail: "Correct a day in the last 30 that has too much") {
                    Button("Remove…") { isRemovingTime = true }
                        .buttonStyle(PaperButtonStyle(prominence: .secondary, height: 32, fontSize: 13, cornerRadius: 8))
                        .disabled(LogTimeView.daysWithTime(timerManager).isEmpty)
                        .popover(isPresented: $isRemovingTime, arrowEdge: .bottom) {
                            LogTimeView(timerManager: timerManager, mode: .remove) { removedTime = $0 }
                        }
                }
            }

            section("Sync") {
                SettingsRow(title: "Sync across devices", detail: "Use one timer on your Mac, phone and the web") {
                    paperSwitch("Sync across devices", isOn: $timerManager.remoteControlEnabled)
                }
                if timerManager.remoteControlEnabled {
                    Hairline()
                    if sync.isSignedIn {
                        SettingsRow(title: sync.email, detail: sync.message) {
                            Button("Sign out") { Task { await sync.signOut() } }
                                .buttonStyle(PaperButtonStyle(prominence: .secondary, height: 32, fontSize: 13, cornerRadius: 8))
                        }
                    } else {
                        signInForm
                    }
                }
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 8)
        .padding(.bottom, 28)
    }

    private var signInForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            field("Project URL") {
                TextField("Project URL", text: $timerManager.supabaseUrl, prompt: Text(verbatim: "https://your-project.supabase.co"))
            }
            field("Publishable key") {
                TextField("Publishable key", text: $timerManager.supabaseKey, prompt: Text("Paste the publishable (or anon) key"))
            }
            field("Email") {
                TextField("Email", text: $email)
                    .textContentType(.username)
            }
            field("Password") {
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .onSubmit(signIn)
            }
            HStack(spacing: 12) {
                Text(sync.message)
                    .font(.system(size: 12))
                    .foregroundStyle(Paper.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(sync.isSigningIn ? "Signing in…" : "Sign in", action: signIn)
                    .buttonStyle(PaperButtonStyle(prominence: .secondary, height: 32, fontSize: 13, cornerRadius: 8))
                    .disabled(!canSignIn)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var canSignIn: Bool {
        !sync.isSigningIn && !timerManager.supabaseUrl.isEmpty && !timerManager.supabaseKey.isEmpty
            && !email.isEmpty && !password.isEmpty
    }

    private func signIn() {
        guard canSignIn else { return }
        Task {
            if await sync.signIn(email: email, password: password) { password = "" }
        }
    }

    // MARK: - Building Blocks

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(theme.display(21))
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Paper.surface))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Paper.hairline))
        }
    }

    private func paperSwitch(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.small)
    }

    private func field<Field: View>(_ label: String, @ViewBuilder input: () -> Field) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Paper.textSecondary)
            input()
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Paper.background))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Paper.border))
        }
    }
}

// MARK: - Row

private struct SettingsRow<Control: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 14))
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Paper.textMuted)
                }
            }
            Spacer(minLength: 0)
            control
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 52)
    }
}

// MARK: - Accent Swatches

private struct AccentSwatches: View {
    @Binding var selection: PaperAccent

    var body: some View {
        HStack(spacing: 6) {
            ForEach(PaperAccent.allCases) { accent in
                let isSelected = selection == accent
                Button {
                    selection = accent
                } label: {
                    Circle()
                        .fill(accent.color)
                        .frame(width: 18, height: 18)
                        .padding(3)
                        .overlay(Circle().strokeBorder(isSelected ? Paper.text : Color.clear, lineWidth: 1.5))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(accent.title)
                .accessibilityLabel(accent.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

// MARK: - Stepper

/// "−  25 min  +" stepper.
private struct PaperStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    let name: String

    var body: some View {
        HStack(spacing: 0) {
            stepButton("minus", enabled: value > range.lowerBound) { decrement() }
            Text("\(value) min")
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .frame(minWidth: 60)
            stepButton("plus", enabled: value < range.upperBound) { increment() }
        }
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Paper.background))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Paper.border))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue("\(value) minutes")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: increment()
            case .decrement: decrement()
            @unknown default: break
            }
        }
    }

    private func increment() { value = min(range.upperBound, value + step) }
    private func decrement() { value = max(range.lowerBound, value - step) }

    private func stepButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Paper.textSecondary)
                .frame(width: 32, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }
}
