import AppKit

/// A transparent, click-through window laid exactly over the Slack window. It
/// holds one CardView per encrypted message.
@MainActor
final class OverlayController {
    private let panel: NSPanel
    private let root = FlippedView()
    private var cards: [String: (clip: NSView, card: CardView)] = [:]
    private var lastOrdering: (front: Bool, windowID: CGWindowID)?
    private var applyCount = 0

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
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        // Keep decrypted text out of screenshots, screen recordings and screen
        // sharing: capture sees only the ciphertext underneath. Best effort:
        // some newer capture paths in macOS may not honour it.
        panel.sharingType = .none
        root.wantsLayer = true
        panel.contentView = root
    }

    func apply(_ snapshot: SlackSnapshot) {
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

        layoutCards(snapshot.cards, windowOrigin: windowFrame.origin)
        order(front: snapshot.isFrontmost, windowID: windowID)
    }

    private func layoutCards(_ models: [CardModel], windowOrigin: CGPoint) {
        var keep = Set<String>()
        for model in models {
            keep.insert(model.id)
            let entry: (clip: NSView, card: CardView)
            if let existing = cards[model.id] {
                entry = existing
            } else {
                let clip = FlippedView()
                clip.clipsToBounds = true
                let card = CardView()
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

    /// When Slack is in front, float above it. When another app is in front,
    /// sit directly above Slack's window so other apps' windows still cover us.
    private func order(front: Bool, windowID: CGWindowID) {
        applyCount += 1
        let changed = lastOrdering == nil || lastOrdering!.front != front || lastOrdering!.windowID != windowID
        guard changed || !panel.isVisible || applyCount % 30 == 0 else { return }
        lastOrdering = (front, windowID)
        if front {
            panel.level = .floating
            panel.orderFrontRegardless()
        } else {
            panel.level = .normal
            panel.order(.above, relativeTo: Int(windowID))
        }
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
        lastOrdering = nil
    }
}
