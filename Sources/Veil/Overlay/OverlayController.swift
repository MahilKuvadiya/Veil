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

    // Hide while scrolling. Chromium reports positions to accessibility
    // clients 50-500 ms after the page has scrolled, so cards cannot follow
    // the text. Instead they vanish on the first scroll event and come back
    // once Slack's reported positions have caught up with the scroll.
    private var scrollHiding = false
    /// Card positions when the scroll began (only full-height ones: Chromium
    /// squashes cut-off text to 1 pt, which says nothing about movement).
    private var scrollStartY: [String: CGFloat] = [:]
    /// Sum of trackpad deltas since the scroll began: how far the content
    /// should have moved. nil for a mouse wheel, which Slack animates itself.
    private var expectedMove: CGFloat? = 0
    private var lastScrollEvent = Date.distantPast
    private var lastAXMove = Date.distantPast
    private var lastSeenY: [String: CGFloat] = [:]
    private var showCheckScheduled = false

    /// Set while something suggests the user is leaving Slack (⌘ held, a click
    /// outside Slack). Keeps the panel at normal level.
    private var leaving = false

    var isPaused = false {
        didSet { if isPaused { hide() } }
    }

    /// "Show original": while true, cards are invisible so the encrypted text
    /// Slack really has is on screen.
    var isPeeking = false {
        didSet { if isPeeking != oldValue { updateAlpha(animated: false) } }
    }

    /// Cards are invisible while peeking or scrolling, visible otherwise.
    private func updateAlpha(animated: Bool) {
        let target: CGFloat = (isPeeking || scrollHiding) ? 0 : 1
        guard panel.alphaValue != target else { return }
        if animated && target == 1 {
            let panel = self.panel
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.08
                panel.animator().alphaValue = 1
            }
        } else {
            // Through the animator, so it also cancels a fade-in in progress.
            let panel = self.panel
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                panel.animator().alphaValue = target
            }
        }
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

        noteAXPositions(snapshot.cards)
        relayout()
        if ScrollTrace.enabled {
            for (i, card) in snapshot.cards.enumerated() {
                ScrollTrace.log(["A", ScrollTrace.now, i, card.frame.minY, card.frame.height, scrollHiding ? 1 : 0])
            }
        }
        if scrollHiding { evaluateScrollEnd() }
        order(windowID: windowID, force: false)
    }

    private func relayout() {
        guard let windowFrame = snapshot.windowFrame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutCards(snapshot.cards, windowOrigin: windowFrame.origin)
        CATransaction.commit()
    }

    // MARK: - Hide while scrolling

    /// A scroll event anywhere on screen (global monitor), in AX coordinates.
    func scrolled(deltaY: CGFloat, precise: Bool, phase: UInt, momentumPhase: UInt, atAX point: CGPoint) {
        ScrollTrace.log(["S", ScrollTrace.now, deltaY, precise ? 1 : 0, phase, momentumPhase,
                         Int(point.x), Int(point.y)])
        // Resting fingers on the trackpad sends zero deltas: not a scroll yet.
        guard deltaY != 0, !isPaused,
              let window = snapshot.windowFrame, window.contains(point) else { return }

        if !scrollHiding {
            // Scroll events go to the window under the pointer; only react
            // when that is Slack.
            guard topmostWindowOwner(at: point) == .slack else { return }
            scrollHiding = true
            expectedMove = 0
            scrollStartY = Dictionary(snapshot.cards.filter { $0.frame.height >= 8 }.map { ($0.id, $0.frame.minY) },
                                      uniquingKeysWith: { a, _ in a })
            updateAlpha(animated: false)
        }
        // scrollingDeltaY already includes natural scrolling: positive moves
        // the content down, 1:1 in points for a trackpad.
        if precise, let expected = expectedMove {
            expectedMove = expected + deltaY
        } else {
            expectedMove = nil
        }
        lastScrollEvent = Date()
        scheduleShowCheck()
    }

    private func noteAXPositions(_ models: [CardModel]) {
        let moved = models.contains { model in
            lastSeenY[model.id].map { abs($0 - model.frame.minY) > 0.25 } ?? false
        }
        if moved { lastAXMove = Date() }
        lastSeenY = Dictionary(models.map { ($0.id, $0.frame.minY) }, uniquingKeysWith: { a, _ in a })
    }

    /// How far Slack's reported positions have moved since the scroll began,
    /// from cards that were and still are fully visible.
    private func reportedMove() -> CGFloat? {
        let moves = snapshot.cards.compactMap { model -> CGFloat? in
            guard model.frame.height >= 8, let start = scrollStartY[model.id] else { return nil }
            return model.frame.minY - start
        }
        guard !moves.isEmpty else { return nil }
        return moves.sorted()[moves.count / 2]
    }

    /// Show the cards again once the scroll is over and Slack's positions are
    /// where the text is:
    /// - caught up: the reported move equals the sum of trackpad deltas, then
    ///   a short quiet period in case another update is in flight;
    /// - otherwise (end of the list, mouse wheel, message scrolled out of
    ///   view): positions quiet for a while after the last scroll event;
    /// - never hidden for more than 1.5 s after the last scroll event.
    private func evaluateScrollEnd() {
        guard scrollHiding else { return }
        let now = Date()
        let sinceEvent = now.timeIntervalSince(lastScrollEvent)
        let sinceAXMove = now.timeIntervalSince(lastAXMove)
        guard sinceEvent >= 0.08 else { scheduleShowCheck(); return }

        var done = false
        if let expected = expectedMove, let moved = reportedMove(), abs(moved - expected) <= 2, sinceAXMove >= 0.04 {
            done = true
        } else if sinceEvent >= 0.6, sinceAXMove >= 0.15 {
            done = true
        } else if sinceEvent >= 1.5 {
            done = true
        }
        guard done else { scheduleShowCheck(); return }
        scrollHiding = false
        scrollStartY = [:]
        updateAlpha(animated: true)
    }

    private func scheduleShowCheck() {
        guard !showCheckScheduled else { return }
        showCheckScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.showCheckScheduled = false
                self.evaluateScrollEnd()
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
        // Scroll hiding (alphaValue 0) is left as it is: if every card was
        // scrolled out of view, cards coming back mid-scroll stay hidden until
        // the scroll settles.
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
