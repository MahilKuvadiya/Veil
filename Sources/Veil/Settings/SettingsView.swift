import AppKit
import SwiftUI
import VeilCore

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: ChannelStore
    var actions: SettingsActions

    var body: some View {
        TabView(selection: $model.settingsTab) {
            ChannelsTab(model: model, store: store)
                .tabItem { Label("Channels", systemImage: "lock.shield") }
                .tag(SettingsTab.channels)
            GeneralTab(model: model, actions: actions)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
        }
        .padding(20)
        .frame(width: 600, height: 460)
    }
}

struct SettingsActions {
    var openAccessibilitySettings: () -> Void
    var recheckPermission: () -> Void
    var saveDiagnostics: () -> Void
}

// MARK: - Channels

private struct ChannelsTab: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: ChannelStore
    @State private var showingAdd = false
    @State private var pendingRemoval: ChannelConfig?
    @State private var copiedID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Messages you send to these channels with Veil are encrypted. Only people with Veil and the channel's key can read them.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if store.channels.isEmpty {
                ContentUnavailableView("No protected channels",
                                       systemImage: "lock.shield",
                                       description: Text("Add a channel to create a key, or join one with an invite code from a teammate."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(store.channels) { channel in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("#\(channel.channel)").font(.body.weight(.medium))
                            Text("\(channel.workspace.isEmpty ? "Any workspace" : channel.workspace) · key \(channel.keyID)")
                                .font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(copiedID == channel.id ? "Copied" : "Copy invite code") {
                            if let code = store.inviteCode(for: channel) {
                                copyToClipboard(code)
                                copiedID = channel.id
                            }
                        }
                        .help("Gives the channel key to a teammate. Share it privately, never in Slack.")
                        Button(role: .destructive) { pendingRemoval = channel } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 4)
                }
            }

            HStack {
                Button("Add Channel…") { showingAdd = true }
                Spacer()
                Text("Invite codes contain the key. Share them in person or through a password manager, never in Slack.")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .sheet(isPresented: $showingAdd) {
            AddChannelSheet(model: model, store: store)
        }
        .alert("Remove #\(pendingRemoval?.channel ?? "")?",
               isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
               presenting: pendingRemoval) { channel in
            Button("Remove", role: .destructive) { store.remove(channel) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This deletes the key from this Mac. You won't be able to read this channel's encrypted messages until you join again with an invite code.")
        }
    }
}

private struct AddChannelSheet: View {
    enum Mode: String, CaseIterable, Identifiable {
        case create = "Create a new key"
        case join = "Join with invite code"
        var id: String { rawValue }
    }

    @ObservedObject var model: AppModel
    @ObservedObject var store: ChannelStore
    @Environment(\.dismiss) private var dismiss

    @State private var mode: Mode = .create
    @State private var workspace = ""
    @State private var channel = ""
    @State private var inviteCode = ""
    @State private var error: String?
    @State private var createdInvite: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Protected Channel").font(.title2.weight(.semibold))

            if let createdInvite {
                createdView(createdInvite)
            } else {
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if mode == .join {
                    TextField("Invite code (veil1.…)", text: $inviteCode, axis: .vertical)
                        .lineLimit(2...4)
                        .font(.body.monospaced())
                        .onChange(of: inviteCode) { _, code in
                            if let invite = try? Invite(code: code) {
                                workspace = invite.workspace
                                channel = invite.channel
                                error = nil
                            }
                        }
                }

                Form {
                    TextField("Workspace", text: $workspace, prompt: Text("Acme"))
                    TextField("Channel", text: $channel, prompt: Text("finance-core"))
                }
                .formStyle(.columns)

                if let location = model.slackLocation {
                    Button("Use the channel open in Slack: \(location.channel)") {
                        channel = location.channel
                        workspace = location.workspace ?? workspace
                    }
                    .buttonStyle(.link)
                }

                Text("The workspace and channel names must match what Slack shows in its window title. Veil uses them to pick the right key when you write.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let error {
                    Text(error).foregroundStyle(.red).font(.callout)
                }

                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(mode == .create ? "Create Key" : "Join") { add() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(channel.trimmingCharacters(in: .whitespaces).isEmpty
                                  || (mode == .join && inviteCode.isEmpty))
                }
            }
        }
        .padding(24)
        .frame(width: 480, height: 400)
    }

    @ViewBuilder
    private func createdView(_ code: String) -> some View {
        Label("#\(SlackLocation.normalizeChannel(channel)) is protected.", systemImage: "checkmark.seal.fill")
            .foregroundStyle(.green)
        Text("Give this invite code to each teammate who should read the channel. Anyone with this code can read it, so share it privately (in person, a password manager or an end-to-end encrypted messenger), never in Slack.")
            .fixedSize(horizontal: false, vertical: true)
        Text(code)
            .font(.body.monospaced())
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
        Spacer(minLength: 0)
        HStack {
            Button("Copy Invite Code") { copyToClipboard(code) }
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }

    private func add() {
        do {
            switch mode {
            case .create:
                let key = ChannelKey.generate()
                try store.add(workspace: workspace, channel: channel, key: key)
                createdInvite = Invite(key: key, workspace: workspace, channel: SlackLocation.normalizeChannel(channel)).code
            case .join:
                let invite = try Invite(code: inviteCode)
                try store.add(workspace: workspace, channel: channel, key: invite.key)
                dismiss()
            }
        } catch VeilError.invalidInvite {
            error = "That invite code isn't valid. Check that it was copied completely."
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - General

private struct GeneralTab: View {
    @ObservedObject var model: AppModel
    var actions: SettingsActions

    private var openChannelText: String {
        guard let location = model.slackLocation else { return "–" }
        guard let workspace = location.workspace else { return location.channel }
        return "\(location.channel) · \(workspace)"
    }

    var body: some View {
        Form {
            Section("Permission") {
                if model.accessibilityGranted {
                    Label("Accessibility access is on", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Veil needs Accessibility access", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("Veil reads the encrypted text in Slack's window and types encrypted messages into Slack. macOS calls this Accessibility access. Turn on Veil in System Settings › Privacy & Security › Accessibility.")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button("Open System Settings", action: actions.openAccessibilitySettings)
                            Button("Check Again", action: actions.recheckPermission)
                        }
                    }
                }
            }

            Section("Status") {
                LabeledContent("Slack", value: model.slackRunning ? "Running" : "Not running")
                LabeledContent("Open channel", value: openChannelText)
                LabeledContent("Encrypted messages on screen", value: "\(model.visibleMessages)")
            }

            Section("Overlay") {
                Picker("Card colours", selection: $model.overlayTheme) {
                    ForEach(OverlayTheme.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Pause overlay", isOn: $model.paused)
                Text("Decrypted text is left out of screenshots and screen sharing where macOS allows it.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Shortcuts") {
                LabeledContent("Write a secure message", value: "⌥⌘E")
                LabeledContent("Pause or resume overlay", value: "⌥⌘P")
            }

            Section("Diagnostics") {
                Button("Save Slack Structure Report…", action: actions.saveDiagnostics)
                Text("Saves the layout of Slack's window (no message text) to help fix Veil after a Slack update.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private func copyToClipboard(_ string: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(string, forType: .string)
    pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
}
