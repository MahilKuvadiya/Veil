import AppKit
import ApplicationServices
import Carbon

/// Puts a ciphertext into Slack's message box and sends it, by pasting
/// through the clipboard and pressing Return. Only ciphertext ever touches
/// Slack's message box, so Slack's server-synced drafts never see plaintext.
@MainActor
enum SlackSender {
    enum SendError: LocalizedError {
        case slackNotRunning
        case couldNotActivate
        case composerNotEmpty
        case pasteDidNotLand

        var errorDescription: String? {
            switch self {
            case .slackNotRunning: "Slack isn't running."
            case .couldNotActivate: "Couldn't bring Slack to the front."
            case .composerNotEmpty: "Slack's message box already has text in it. Clear it, then try again."
            case .pasteDidNotLand: "The encrypted text didn't reach Slack's message box. Click into Slack's message box and try again."
            }
        }
    }

    static func send(_ ciphertext: String, slack: SlackApp, window: AXUIElement?) async throws {
        guard !slack.isTerminated else { throw SendError.slackNotRunning }

        _ = slack.runningApp.activate(options: [])
        guard await waitUntil(timeout: 1.5, { NSWorkspace.shared.frontmostApplication?.processIdentifier == slack.pid }) else {
            throw SendError.couldNotActivate
        }

        // Put the cursor in Slack's message box.
        // The tree walk can take a moment, so keep it off the main thread.
        let composer = await Task.detached { window.flatMap { slack.composerElement(in: $0) } }.value
        if let composer {
            composer.set(kAXFocusedAttribute, kCFBooleanTrue)
            if let existing = composer.string(kAXValueAttribute),
               !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw SendError.composerNotEmpty
            }
        }
        try await Task.sleep(for: .milliseconds(120))

        let saved = ClipboardSnapshot.take()
        defer {
            // Give Slack time to read the clipboard before restoring it.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                saved.restore()
            }
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(ciphertext, forType: .string)
        // Ask clipboard managers not to record it.
        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))

        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == slack.pid else {
            throw SendError.couldNotActivate
        }
        postKey(CGKeyCode(kVK_ANSI_V), flags: .maskCommand)

        // Confirm the paste landed before pressing Return, when Slack lets us read the box.
        if let composer {
            let landed = await waitUntil(timeout: 1.0) {
                composer.string(kAXValueAttribute)?.contains("⟦SV1|") == true
            }
            if !landed, composer.string(kAXValueAttribute) != nil { throw SendError.pasteDidNotLand }
        } else {
            try await Task.sleep(for: .milliseconds(250))
        }

        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == slack.pid else {
            throw SendError.couldNotActivate
        }
        postKey(CGKeyCode(kVK_Return), flags: [])

        // Some people set Slack to send with ⌘Return instead of Return. If the
        // message is still sitting in the box, try that.
        if let composer {
            let sent = await waitUntil(timeout: 0.8) {
                composer.string(kAXValueAttribute)?.contains("⟦SV1|") != true
            }
            if !sent, NSWorkspace.shared.frontmostApplication?.processIdentifier == slack.pid {
                postKey(CGKeyCode(kVK_Return), flags: .maskCommand)
            }
        }
    }

    private static func postKey(_ key: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    private static func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return condition()
    }
}

/// A copy of everything on the general pasteboard, so it can be put back.
struct ClipboardSnapshot {
    private let items: [[NSPasteboard.PasteboardType: Data]]

    @MainActor
    static func take() -> ClipboardSnapshot {
        let items = (NSPasteboard.general.pasteboardItems ?? []).map { item in
            var copy: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { copy[type] = data }
            }
            return copy
        }
        return ClipboardSnapshot(items: items)
    }

    @MainActor
    func restore() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored = items.map { copy -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in copy { item.setData(data, forType: type) }
            return item
        }
        pasteboard.writeObjects(restored)
    }
}
