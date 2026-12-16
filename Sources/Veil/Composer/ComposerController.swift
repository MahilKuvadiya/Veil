import AppKit
import Carbon
import SwiftUI
import VeilCore

/// A borderless panel that can take keyboard focus without activating Veil,
/// so Slack stays the active app while you type.
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The "Secure message" box. Plaintext is typed here, never in Slack.
@MainActor
final class ComposerController: NSObject, NSWindowDelegate {
    private let store: ChannelStore
    private let monitor: SlackMonitor
    private let currentSnapshot: () -> SlackSnapshot
    private let openSettings: () -> Void
    private let model = ComposerModel()
    private var panel: KeyablePanel?
    private var secureInputEnabled = false

    init(store: ChannelStore, monitor: SlackMonitor,
         currentSnapshot: @escaping () -> SlackSnapshot, openSettings: @escaping () -> Void) {
        self.store = store
        self.monitor = monitor
        self.currentSnapshot = currentSnapshot
        self.openSettings = openSettings
    }

    var isVisible: Bool { panel?.isVisible == true }

    func toggle() {
        isVisible ? close() : show()
    }

    func show(keepError: Bool = false) {
        let snapshot = currentSnapshot()
        if let match = store.channel(matching: snapshot.location) {
            model.selectedChannelID = match.id
        } else if !store.channels.contains(where: { $0.id == model.selectedChannelID }) {
            model.selectedChannelID = store.channels.first?.id
        }
        model.slackLocation = snapshot.location
        if !keepError { model.error = nil }

        let panel = self.panel ?? makePanel()
        self.panel = panel
        position(panel, slackWindow: snapshot.windowFrame)
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.focusTextView() }
    }

    func close() {
        panel?.orderOut(nil)
        setSecureInput(false)
    }

    private func makePanel() -> KeyablePanel {
        let panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 200),
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.sharingType = .none
        panel.delegate = self
        let view = ComposerView(model: model, store: store,
                                onSend: { [weak self] in self?.send() },
                                onCancel: { [weak self] in self?.close() },
                                onOpenSettings: { [weak self] in self?.close(); self?.openSettings() })
        let hosting = NSHostingView(rootView: view)
        hosting.frame = panel.contentRect(forFrameRect: panel.frame)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        return panel
    }

    /// Bottom-right of the Slack window, just above Slack's own message box.
    private func position(_ panel: NSPanel, slackWindow: CGRect?) {
        let size = panel.frame.size
        guard let slackWindow else {
            panel.center()
            return
        }
        let ax = CGRect(x: max(slackWindow.minX + 20, slackWindow.maxX - size.width - 24),
                        y: slackWindow.maxY - size.height - 150,
                        width: size.width, height: size.height)
        panel.setFrame(Geometry.cocoaRect(fromAX: ax), display: false)
    }

    private func focusTextView() {
        guard let panel, let root = panel.contentView else { return }
        if let textView = Self.findTextView(in: root) {
            panel.makeFirstResponder(textView)
        }
    }

    private static func findTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        for subview in view.subviews {
            if let found = findTextView(in: subview) { return found }
        }
        return nil
    }

    private func send() {
        guard !model.isSending else { return }
        let text = model.text
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let channel = store.channels.first(where: { $0.id == model.selectedChannelID }),
              let key = store.keyring.key(for: channel.keyID) else {
            model.error = "Choose a protected channel first."
            return
        }
        let ciphertext: String
        do {
            ciphertext = try Envelope.seal(text, with: key)
        } catch VeilError.plaintextTooLong(let max) {
            model.error = "Too long: the limit is \(max) bytes. Split it into several messages."
            return
        } catch {
            model.error = "Couldn't encrypt: \(error.localizedDescription)"
            return
        }
        guard let slack = monitor.currentSlack() else {
            model.error = "Slack isn't running."
            return
        }

        model.isSending = true
        model.error = nil
        close()
        Task { @MainActor in
            do {
                try await SlackSender.send(ciphertext, slack: slack.app, window: slack.window)
                model.text = ""
                model.isSending = false
            } catch {
                model.isSending = false
                model.error = error.localizedDescription
                show(keepError: true)
            }
        }
    }

    // MARK: - Secure keyboard entry while typing

    /// While the box has focus, turn on Secure Event Input so other apps
    /// (including keyloggers) cannot observe the keystrokes.
    func windowDidBecomeKey(_ notification: Notification) { setSecureInput(true) }
    func windowDidResignKey(_ notification: Notification) { setSecureInput(false) }

    private func setSecureInput(_ on: Bool) {
        guard on != secureInputEnabled else { return }
        secureInputEnabled = on
        if on { EnableSecureEventInput() } else { DisableSecureEventInput() }
    }
}
