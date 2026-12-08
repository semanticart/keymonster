import SwiftUI
import AppKit

// Reusable building blocks for the Settings form: the shortcut recorder button,
// the conflict/Accessibility notices, and the standard single-shortcut row and
// section shapes built from them.

// MARK: - Recorder

struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut?
    @ObservedObject private var settings = AppSettings.shared
    @State private var recorderID = UUID()
    @State private var isRecording = false
    @State private var eventMonitor: Any?
    @State private var resignObserver: NSObjectProtocol?

    var body: some View {
        HStack(spacing: 6) {
            Button(action: toggleRecording) {
                Text(label)
                    .monospacedDigit()
                    .frame(minWidth: 110, alignment: .center)
            }
            .buttonStyle(RecorderButtonStyle(isRecording: isRecording))

            if shortcut != nil && !isRecording {
                Button {
                    stopRecording()
                    shortcut = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .onDisappear { stopRecording() }
        .onChange(of: settings.activeRecorderID) { _, activeID in
            if isRecording && activeID != recorderID {
                stopRecording(clearGlobal: false)
            }
        }
    }

    private var label: String {
        if isRecording { return "Type a shortcut…" }
        return shortcut?.displayString ?? "Record Shortcut"
    }

    private func toggleRecording() {
        if isRecording { stopRecording() } else { startRecording() }
    }

    private func startRecording() {
        isRecording = true
        // Suspend all global hotkeys while recording: AppSettings.shared.suspendHotkeys
        // makes AppDelegate.applyHotkeys register an empty binding list (it re-runs via
        // the objectWillChange subscription), so a combo captured here can't also fire
        // as a live shortcut mid-recording. Setting activeRecorderID cancels any other
        // active recorder on screen.
        settings.activeRecorderID = recorderID
        settings.suspendHotkeys = true
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Escape cancels
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard !flags.isEmpty else { return event }
            shortcut = Shortcut(keyCode: UInt32(event.keyCode), carbonModifiers: carbonModifiers(from: flags))
            stopRecording()
            return nil
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                stopRecording()
            }
        }
    }

    private func stopRecording(clearGlobal: Bool = true) {
        isRecording = false
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        if let observer = resignObserver {
            NotificationCenter.default.removeObserver(observer)
            resignObserver = nil
        }
        if clearGlobal, settings.activeRecorderID == recorderID || settings.activeRecorderID == nil {
            settings.cancelRecording()
        }
    }
}

private struct RecorderButtonStyle: ButtonStyle {
    let isRecording: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isRecording ? Color.accentColor.opacity(0.12) : Color(.controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(
                                isRecording ? Color.accentColor : Color(.separatorColor),
                                lineWidth: 1
                            )
                    )
            )
    }
}

// MARK: - Notices

struct ConflictWarning: View {
    var body: some View {
        Label("This shortcut is used more than once; only one binding will work.",
              systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
    }
}

struct RegistrationFailureWarning: View {
    var body: some View {
        Label("macOS or another app is already using this shortcut.",
              systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
    }
}

/// Shown wherever a feature needing Accessibility permission is enabled but the app isn't trusted yet.
struct AccessibilityNotice: View {
    var body: some View {
        HStack {
            Label("Accessibility access needed", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Spacer()
            Button("Open Settings…") { Paster.openAccessibilitySettings() }
        }
    }
}

// MARK: - Standard row/section shapes

/// A grouped-form-style section: optional header above, a rounded card of rows,
/// optional footer below. Hand-rolled instead of Form/.formStyle(.grouped)
/// because that is List-backed and never hugs its content height — with this,
/// each Settings tab reports its natural size and the window can auto-size.
struct SettingsSection<Content: View>: View {
    var header: String?
    var footer: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let header {
                Text(header)
                    .font(.subheadline.weight(.semibold))
            }
            VStack(alignment: .leading, spacing: 12) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(.controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color(.separatorColor), lineWidth: 1)
                    )
            )
            if let footer {
                // Without fixedSize a long footer reports a one-line ideal
                // height (its ideal width is the string unwrapped), so the
                // stack lays it out one line tall and it truncates mid-sentence
                // — this demands the wrapped height at the width it gets.
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// A switch pinned to the row's trailing edge, like grouped-form toggles.
struct SettingsToggleRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

/// A titled shortcut recorder plus its conflict/registration warning, shared by every single-shortcut settings row.
struct ShortcutSettingRow: View {
    let title: String
    @Binding var shortcut: Shortcut?
    let isConflicting: Bool
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            ShortcutRecorder(shortcut: $shortcut)
        }
        if isConflicting {
            ConflictWarning()
        } else if let shortcut, settings.failedHotkeys.contains(shortcut) {
            RegistrationFailureWarning()
        }
    }
}

/// A full settings section built around one `ShortcutSettingRow`, with an
/// optional Accessibility notice and header/footer text. Covers the Grid Click
/// and Text Jump sections, which are otherwise identical in shape.
struct ShortcutSettingSection: View {
    let title: String
    @Binding var shortcut: Shortcut?
    let isConflicting: Bool
    let showAccessibilityNotice: Bool
    let header: String
    let footer: String

    var body: some View {
        SettingsSection(header: header, footer: footer) {
            ShortcutSettingRow(title: title, shortcut: $shortcut, isConflicting: isConflicting)
            if showAccessibilityNotice {
                AccessibilityNotice()
            }
        }
    }
}
