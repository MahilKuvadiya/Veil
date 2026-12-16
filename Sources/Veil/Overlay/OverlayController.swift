import AppKit

/// A transparent, click-through window laid exactly over the Slack window. It
/// holds one CardView per encrypted message.
///
/// Layering rules (the point is that decrypted text never sits on top of
/// another app, even for a frame):
///
/// - Slack is the active app: the panel floats, so clicks inside Slack (which
///   raise Slack's window) never cover the cards.
/// - As soon as anything suggests leaving Slack (a click outside its window,
///   ⌘ held for ⌘-Tab, another app activating, a Space switch), the panel drops
///   to normal level, directly above Slack's window. Whatever comes forward
///   then covers it, handled by the window server with no delay.
/// - Coming back to Slack: the panel goes back on top straight away, before or
///   as Slack's window rises.
@MainActor
final class OverlayController {
    private let panel: NSPanel
    private let root = FlippedView()
    private var cards: [String: (clip: NSView, card: CardView)] = [:]
    private var snapshot = SlackSnapshot()
    private var lastOrderedFloating: Bool?
    private var lastOrderedWindowID: CGWindowID?
    private var lastReorder = Date.distantPast

    // Scroll prediction. Slack reports new positions 40-90 ms after the page
    // has scrolled, so cards would trail the text. Instead, each scroll event
    // moves the cards by its delta at once (`pendingScroll`), and the offset is
    // drained as Slack's positions catch up.
    private var pendingScroll: CGFloat = 0
    private var lastScrollEvent = Date.distantPast
    private var lastAXMove = Date.distantPast
    private var scrollPointerX: CGFloat = 0
    private var lastCardY: [String: CGFloat] = [:]
    private var settleScheduled = false

    /// Set while something suggests the user is leaving Slack (⌘ held, a click
    /// outside Slack). Keeps the panel at normal level.
    private var leaving = false

    var isPaused = false {
        didSet { if isPaused { hide() } }
    }

    /// Light, dark, or follow the system. Slack follows the system by default.
    var appearance: NSAppearance? {
        get { panel.appearance }
        set { panel.appearance = newValue; cards.values.forEach { $0.card.needsDisplay = true } }
    }

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        // Not .canJoinAllSpaces: the panel must stay on Slack's Space and never
        // follow the user to another one.
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
        // Keep decrypted text out of screenshots, screen recordings and screen
        // sharing: capture sees only the ciphertext underneath. Best effort:
        // some newer capture paths in macOS may not honour it.
        panel.sharingType = .none
        // Developer aid: `defaults write app.veil.mac debugAllowCapture -bool YES`
        // lets screenshots include the cards, to check alignment. Off by default.
        if UserDefaults.standard.bool(forKey: "debugAllowCapture") {
            panel.sharingType = .readOnly
        }
        root.wantsLayer = true
        panel.contentView = root
    }

    func apply(_ snapshot: SlackSnapshot) {
        self.snapshot = snapshot
        guard !isPaused,
              let windowFrame = snapshot.windowFrame,
              let windowID = snapshot.windowID,
              !snapshot.cards.isEmpty
        else {
            hide()
            return
        }

        let target = Geometry.cocoaRect(fromAX: windowFrame)
        if panel.frame != target { panel.setFrame(target, display: false) }

        drainScrollPrediction(with: snapshot.cards)
        relayout()
        if ScrollTrace.enabled {
            let shown = predicted(snapshot.cards)
            for (i, card) in snapshot.cards.enumerated() {
                ScrollTrace.log(["A", ScrollTrace.now, i, card.frame.minY, card.frame.height, shown[i].frame.minY])
            }
        }
        order(windowID: windowID, force: false)
    }

    private func relayout() {
        guard let windowFrame = snapshot.windowFrame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutCards(predicted(snapshot.cards), windowOrigin: windowFrame.origin)
        CATransaction.commit()
    }

    // MARK: - Scroll prediction

    /// A scroll event anywhere on screen (global monitor), in AX coordinates.
    /// `deltaY` is NSEvent.scrollingDeltaY: positive moves content down.
    /// Off by default until it is tuned against real trackpad traces.
    private let predictionEnabled = UserDefaults.standard.bool(forKey: "scrollPrediction")

    func scrolled(deltaY: CGFloat, precise: Bool, phase: UInt, momentumPhase: UInt, atAX point: CGPoint) {
        ScrollTrace.log(["S", ScrollTrace.now, deltaY, precise ? 1 : 0, phase, momentumPhase,
                         Int(point.x), Int(point.y)])
        guard predictionEnabled else { return }
        // Mouse wheels scroll by lines with an animation of Slack's own, which
        // can't be predicted from the event; those fall back to positions.
        guard precise, deltaY != 0, !snapshot.cards.isEmpty, !isPaused,
              let window = snapshot.windowFrame, window.contains(point) else { return }
        pendingScroll = max(-window.height, min(window.height, pendingScroll + deltaY))
        lastScrollEvent = Date()
        scrollPointerX = point.x
        relayout()
        scheduleSettleCheck()
    }

    /// Cards under the pointer's column get the predicted offset; a scroll in
    /// the thread pane does not move cards in the channel pane, and vice versa.
    private func predicted(_ models: [CardModel]) -> [CardModel] {
        guard pendingScroll != 0 else { return models }
        return models.map { model in
            guard scrollPointerX >= model.frame.minX - 80, scrollPointerX <= model.frame.maxX + 40 else { return model }
            var moved = model
            moved.frame = model.frame.offsetBy(dx: 0, dy: pendingScroll)
            return moved
        }
    }

    /// Slack's positions moved by `d`: that much of the predicted offset is
    /// now real, so take it off the prediction.
    private func drainScrollPrediction(with models: [CardModel]) {
        var deltas: [CGFloat] = []
        for model in models {
            if let old = lastCardY[model.id] {
                let d = model.frame.minY - old
                if abs(d) > 0.25 { deltas.append(d) }
            }
        }
        lastCardY = Dictionary(models.map { ($0.id, $0.frame.minY) }, uniquingKeysWith: { a, _ in a })
        guard !deltas.isEmpty else { return }
        lastAXMove = Date()
        let d = deltas.sorted()[deltas.count / 2]
        guard pendingScroll != 0 else { return }
        if (d > 0) == (pendingScroll > 0) {
            let remaining = pendingScroll - d
            pendingScroll = (remaining > 0) == (pendingScroll > 0) ? remaining : 0
        } else {
            // Slack moved the other way (a jump, a new message): trust Slack.
            pendingScroll = 0
        }
    }

    /// Once scrolling has stopped and Slack's positions have settled, drop any
    /// leftover prediction (e.g. a scroll past the end of the list).
    private func scheduleSettleCheck() {
        guard !settleScheduled else { return }
        settleScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.settleScheduled = false
                guard self.pendingScroll != 0 else { return }
                let now = Date()
                if now.timeIntervalSince(self.lastScrollEvent) > 0.25, now.timeIntervalSince(self.lastAXMove) > 0.1 {
                    self.pendingScroll = 0
                    self.relayout()
                } else {
                    self.scheduleSettleCheck()
                }
            }
        }
    }

    // MARK: - Events (called synchronously from AppDelegate's event monitors)

    /// Slack became the active app.
    func slackActivated() {
        leaving = false
        reorderNow()
    }

    /// Another app became active.
    func otherAppActivated() {
        reorderNow()
    }

    /// The user switched Space: hide now; the next snapshot shows the panel
    /// again if Slack's window is on the new Space.
    func spaceChanged() {
        hide()
    }

    /// A mouse-down anywhere on screen (global monitor), in AX coordinates.
    /// A click outside Slack's window means the user may be leaving Slack.
    func mouseDown(atAX point: CGPoint) {
        guard let frame = snapshot.windowFrame else { return }
        let insideSlack = frame.contains(point) && topmostWindowOwner(at: point) == .slack
        if insideSlack {
            leaving = false
        } else {
            leaving = true
        }
        reorderNow()
    }

    /// ⌘ pressed or released anywhere (global monitor). ⌘ is how ⌘-Tab, ⌘-H
    /// and ⌘-` start, so drop to normal level while it is held.
    func commandKey(isDown: Bool) {
        let wasLeaving = leaving
        leaving = isDown
        if leaving != wasLeaving { reorderNow() }
    }

    // MARK: - Layout

    private func layoutCards(_ models: [CardModel], windowOrigin: CGPoint) {
        var keep = Set<String>()
        for model in models {
            keep.insert(model.id)
            let entry: (clip: NSView, card: CardView)
            if let existing = cards[model.id] {
                entry = existing
            } else {
                let clip = FlippedView()
                clip.wantsLayer = true
                clip.clipsToBounds = true
                let card = CardView()
                card.wantsLayer = true
                clip.addSubview(card)
                root.addSubview(clip)
                entry = (clip, card)
                cards[model.id] = entry
            }

            // Everything in window-local, top-left coordinates.
            let frame = model.frame.offsetBy(dx: -windowOrigin.x, dy: -windowOrigin.y).insetBy(dx: -3, dy: -2)
            let clipRect = model.clip.offsetBy(dx: -windowOrigin.x, dy: -windowOrigin.y)
            let visible = frame.intersection(clipRect)

            if model.occluded || visible.isNull || visible.width < 2 || visible.height < 2 {
                entry.clip.isHidden = true
                continue
            }
            entry.clip.isHidden = false
            if entry.clip.frame != visible { entry.clip.frame = visible }
            let inner = CGRect(x: frame.minX - visible.minX, y: frame.minY - visible.minY,
                               width: frame.width, height: frame.height)
            if entry.card.frame != inner { entry.card.frame = inner }
            entry.card.content = model.content
        }
        for (id, entry) in cards where !keep.contains(id) {
            entry.clip.removeFromSuperview()
            cards[id] = nil
        }
    }

    // MARK: - Ordering

    private var shouldFloat: Bool {
        guard !leaving, let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return false }
        return SlackApp.bundleIdentifiers.contains(front)
    }

    private func reorderNow() {
        guard let windowID = snapshot.windowID, !snapshot.cards.isEmpty, !isPaused else { return }
        order(windowID: windowID, force: true)
    }

    private func order(windowID: CGWindowID, force: Bool) {
        let floating = shouldFloat
        let changed = floating != lastOrderedFloating || windowID != lastOrderedWindowID
        // A periodic re-assert covers anything we did not see happen.
        let stale = Date().timeIntervalSince(lastReorder) > 0.25
        guard force || changed || stale || !panel.isVisible else { return }
        lastOrderedFloating = floating
        lastOrderedWindowID = windowID
        lastReorder = Date()
        if floating {
            panel.level = .floating
            panel.orderFrontRegardless()
        } else {
            panel.level = .normal
            panel.order(.above, relativeTo: Int(windowID))
        }
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
        lastOrderedFloating = nil
        lastOrderedWindowID = nil
    }

    // MARK: - Hit testing on screen

    private enum Owner { case slack, other }

    /// Whose window is topmost at a point (AX coordinates), ignoring Veil's own.
    private func topmostWindowOwner(at point: CGPoint) -> Owner {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return .other }
        let me = Int(ProcessInfo.processInfo.processIdentifier)
        let slackPID = NSRunningApplication.runningApplications(withBundleIdentifier: SlackApp.bundleIdentifiers[0])
            .first.map { Int($0.processIdentifier) }
        for info in list {
            guard let owner = info[kCGWindowOwnerPID as String] as? Int, owner != me,
                  let alpha = info[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.contains(point)
            else { continue }
            // The menu bar and its extras are not "leaving Slack".
            if let layer = info[kCGWindowLayer as String] as? Int, layer >= 24 { continue }
            return owner == slackPID ? .slack : .other
        }
        return .other
    }
}
