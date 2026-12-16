import AppKit
import ApplicationServices

/// A handle on the running Slack desktop app.
final class SlackApp: @unchecked Sendable {
    static let bundleIdentifiers = ["com.tinyspeck.slackmacgap"]

    let runningApp: NSRunningApplication
    let pid: pid_t
    let element: AXUIElement

    static func find() -> SlackApp? {
        for id in bundleIdentifiers {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .first(where: { !$0.isTerminated }) {
                return SlackApp(app)
            }
        }
        return nil
    }

    private init(_ app: NSRunningApplication) {
        runningApp = app
        pid = app.processIdentifier
        element = AXUIElementCreateApplication(pid)
        // If Slack hangs, give up on a call quickly instead of stalling us.
        AXUIElementSetMessagingTimeout(element, 0.3)
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.3)
        enableWebAccessibility()
    }

    var isTerminated: Bool { runningApp.isTerminated }

    /// Electron/Chromium only builds the accessibility tree for web content when
    /// asked. This is the documented Electron switch for assistive apps.
    func enableWebAccessibility() {
        element.set("AXManualAccessibility", kCFBooleanTrue)
    }

    func focusedWindow() -> AXUIElement? {
        element.element(kAXFocusedWindowAttribute)
            ?? element.element(kAXMainWindowAttribute)
            ?? element.elements(kAXWindowsAttribute).first
    }

    /// The CoreGraphics window number of the on-screen Slack window whose
    /// bounds match `frame` (AX and CG share top-left global coordinates).
    /// nil means the window is not on the current Space or is hidden.
    func windowID(matching frame: CGRect) -> CGWindowID? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        var best: (id: CGWindowID, distance: CGFloat)?
        for info in list {
            guard let owner = info[kCGWindowOwnerPID as String] as? Int, owner == Int(pid),
                  let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let number = info[kCGWindowNumber as String] as? Int,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else { continue }
            let distance = abs(bounds.minX - frame.minX) + abs(bounds.minY - frame.minY)
                + abs(bounds.width - frame.width) + abs(bounds.height - frame.height)
            if best == nil || distance < best!.distance {
                best = (CGWindowID(number), distance)
            }
        }
        guard let best, best.distance < 8 else { return nil }
        return best.id
    }

    /// Slack's message box: an editable text area. Prefers the focused element,
    /// otherwise the lowest visible text area in the window.
    func composerElement(in window: AXUIElement) -> AXUIElement? {
        if let focused = element.element(kAXFocusedUIElementAttribute), focused.role == kAXTextAreaRole {
            return focused
        }
        var best: (element: AXUIElement, maxY: CGFloat)?
        var budget = 8000
        var stack: [AXUIElement] = [window]
        while let node = stack.popLast(), budget > 0 {
            budget -= 1
            guard let info = AX.info(node) else { continue }
            if info.role == kAXTextAreaRole, let f = info.frame, f.width > 50 {
                if best == nil || f.maxY > best!.maxY { best = (node, f.maxY) }
                continue
            }
            stack.append(contentsOf: info.children)
        }
        return best?.element
    }
}
