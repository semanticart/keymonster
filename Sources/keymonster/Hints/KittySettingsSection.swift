import AppKit
import SwiftUI

/// The Mouse tab's status for kitty link hints: runs `KittyHealth` and lists
/// each step with what to fix. Kitty needs setup (a socket and remote control),
/// and from the outside "nothing happens" is indistinguishable from "no links
/// on screen" — this is where the difference is spelled out.
struct KittySettingsSection: View {
    @ObservedObject var settings = AppSettings.shared
    @State private var report: KittyHealth?
    @State private var refreshTask: Task<Void, Never>?
    @State private var copiedInstructions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            healthSection
            providersSection
        }
        .onAppear { refresh() }
        .onDisappear {
            refreshTask?.cancel()
            refreshTask = nil
        }
    }

    private var healthSection: some View {
        SettingsSection(
            header: "Kitty Link Hints",
            footer: "Click hints also label URLs and hyperlinks in kitty (including inside tmux), "
                + "and picking one opens it through kitty. "
                + "`! command` suggestions in Claude Code are labeled too; picking one types it "
                + "into the input box for you to submit. Kitty needs `allow_remote_control yes` "
                + "and `listen_on unix:/tmp/kitty` in kitty.conf; restart it after changing them. "
                + "With a script set, file paths on screen (that exist; relative ones are "
                + "resolved against the window's directory) are hinted too, and picking one "
                + "runs the script with the absolute path as its argument. A `:line:column` "
                + "suffix arrives in $KEYMONSTER_LINE and $KEYMONSTER_COLUMN. "
                + "Hold Shift while typing a label to open target intents: `y` copies a URL "
                + "or file path to the clipboard (`l` includes `:line`, `p` copies as printed), "
                + "and for file paths `w` (`kitty-window`) or `s` (`tmux-session`) "
                + "arrives in $KEYMONSTER_INTENT alongside $KEYMONSTER_KITTY_SOCKET."
        ) {
            if let report {
                ForEach(Array(report.items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: Self.symbol(for: item.level))
                            .foregroundStyle(Self.color(for: item.level))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).fontWeight(.medium)
                            Text(item.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                    }
                }
            } else {
                Text("Checking…").foregroundStyle(.secondary)
            }
            HStack {
                Text("File Path Script")
                Spacer()
                TextField("none (file paths aren't hinted)", text: $settings.filePathScript)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .frame(width: 260)
            }
            HStack {
                Button("Check Again") { refresh() }
                Spacer()
            }
        }
    }

    private var providersSection: some View {
        SettingsSection(
            header: "Kitty Hint Providers",
            footer: "A provider is a JavaScript file whose matcher(screen) emits custom terminal "
                + "targets (such as UUIDs or ticket IDs) with actionKey, actionLabel, and actor. "
                + "Copy the instructions and paste them into an LLM agent to have it write one."
        ) {
            Text(TerminalHintProviderStore.defaultDirectory().path)
                .font(.body.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.secondary)

            HStack {
                Button("Open Providers Folder") {
                    openProvidersFolder()
                }
                Button(copiedInstructions ? "Copied" : "Copy Instructions for an LLM") {
                    copyInstructions()
                }
                Spacer()
            }
        }
    }

    private func openProvidersFolder() {
        let directory = TerminalHintProviderStore.defaultDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }

    private func copyInstructions() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(TerminalHintProviderInstructions.text(), forType: .string)
        copiedInstructions = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copiedInstructions = false
        }
    }

    private func refresh() {
        refreshTask?.cancel()
        report = nil
        let info = KittyHealth.runningKittyInfo()
        refreshTask = Task {
            let result = await Task.detached(priority: .userInitiated) {
                KittyHealth.live(pid: info.pid, bundleURL: info.bundleURL)
            }.value
            guard !Task.isCancelled else { return }
            report = result
        }
    }

    private static func symbol(for level: KittyHealth.Level) -> String {
        switch level {
        case .healthy: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .problem: return "xmark.octagon.fill"
        }
    }

    private static func color(for level: KittyHealth.Level) -> Color {
        switch level {
        case .healthy: return .green
        case .warning: return .orange
        case .problem: return .red
        }
    }
}
