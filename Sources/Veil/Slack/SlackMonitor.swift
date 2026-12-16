import AppKit
import ApplicationServices
import VeilCore

enum CardContent: Equatable {
    case plaintext(String)
    case missingKey(String)
    case failed
}

/// What the overlay should draw for one encrypted message.
struct CardModel: Equatable {
    let id: String
    /// Where the ciphertext is, in global AX coordinates.
    var frame: CGRect
    /// The region the card may draw in (scroll container ∩ window).
    var clip: CGRect
    var content: CardContent
    /// True when a Slack popup (emoji picker, menu, hover card) is on top of
    /// this message, so the card should step aside.
    var occluded: Bool
}

struct SlackSnapshot: Equatable {
    var slackRunning = false
    var windowFrame: CGRect?
    /// nil when the window is not on screen (other Space, hidden).
    var windowID: CGWindowID?
    var isFrontmost = false
    var location: SlackLocation?
    var cards: [CardModel] = []
}

/// Watches the Slack app and keeps an up-to-date list of encrypted messages on
/// screen. Two loops run off the main thread:
///
/// - scan (~3 Hz): full walk of the window's accessibility tree to find tokens.
///   Expensive, so it runs rarely.
/// - refresh (~30 Hz): re-reads only the frames of messages already found, so
///   cards follow scrolling smoothly, plus a cheap popup-occlusion hit test.
///
/// Snapshots are delivered on the main thread.
final class SlackMonitor: @unchecked Sendable {
    private let keyring: Keyring
    private let publish: @MainActor (SlackSnapshot) -> Void
    private let scanner = MessageScanner()

    private let scanQueue = DispatchQueue(label: "veil.monitor.scan", qos: .userInitiated)
    private let refreshQueue = DispatchQueue(label: "veil.monitor.refresh", qos: .userInteractive)
    private var scanTimer: DispatchSourceTimer?
    private var refreshTimer: DispatchSourceTimer?

    private struct Tracked {
        let id: String
        let elements: [AXUIElement]
        let ancestors: [AXUIElement]
        let content: CardContent
        /// Clip relative to the window origin, so it follows window moves.
        let clipInWindow: CGRect
        var frame: CGRect
        var occluded: Bool
    }

    // Shared between the two loops. Guarded by `lock`.
    private let lock = NSLock()
    private var slack: SlackApp?
    private var window: AXUIElement?
    private var windowFrame: CGRect?
    private var tracked: [Tracked] = []
    private var generation = 0
    private var running = false

    // Only touched on refreshQueue.
    private var tick = 0
    private var lastSlackLookup = Date.distantPast
    private var cachedWindowID: CGWindowID?
    private var cachedWindowIDFrame: CGRect?
    private var lastTitle: String?
    private var lastLocation: SlackLocation?
    private var lastPublished: SlackSnapshot?

    init(keyring: Keyring, publish: @escaping @MainActor (SlackSnapshot) -> Void) {
        self.keyring = keyring
        self.publish = publish
    }

    func start() {
        guard refreshTimer == nil else { return }
        lock.lock(); running = true; lock.unlock()
        let refresh = DispatchSource.makeTimerSource(queue: refreshQueue)
        refresh.schedule(deadline: .now(), repeating: .milliseconds(33), leeway: .milliseconds(5))
        refresh.setEventHandler { [weak self] in self?.refreshTick() }
        refresh.resume()
        refreshTimer = refresh

        let scan = DispatchSource.makeTimerSource(queue: scanQueue)
        scan.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(350), leeway: .milliseconds(50))
        scan.setEventHandler { [weak self] in self?.scanTick() }
        scan.resume()
        scanTimer = scan
    }

    func stop() {
        refreshTimer?.cancel(); refreshTimer = nil
        scanTimer?.cancel(); scanTimer = nil
        lock.lock(); tracked = []; generation += 1; running = false; lock.unlock()
        refreshQueue.async { [weak self] in self?.lastPublished = nil }
        deliver(SlackSnapshot(), force: true)
    }

    /// Ask for a scan now, e.g. after a key was added.
    func rescanSoon() {
        scanQueue.async { [weak self] in self?.scanTick() }
    }

    /// The Slack app and its focused window, for the composer.
    func currentSlack() -> (app: SlackApp, window: AXUIElement?)? {
        lock.lock(); defer { lock.unlock() }
        guard let slack, !slack.isTerminated else { return nil }
        return (slack, window)
    }

    // MARK: - Refresh loop (fast)

    private func refreshTick() {
        tick += 1

        guard let app = lookUpSlack() else {
            setWindow(nil, frame: nil)
            publishIfChanged(SlackSnapshot())
            return
        }
        guard let win = app.focusedWindow(), let wf = win.frame, wf.width > 0,
              win.bool(kAXMinimizedAttribute) != true else {
            setWindow(nil, frame: nil)
            publishIfChanged(SlackSnapshot(slackRunning: true))
            return
        }
        let windowChanged = setWindow(win, frame: wf)
        if windowChanged { rescanSoon() }

        let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == app.pid

        if cachedWindowIDFrame != wf || tick % 15 == 0 {
            cachedWindowID = app.windowID(matching: wf)
            cachedWindowIDFrame = wf
        }

        if lastTitle == nil || tick % 6 == 0 {
            let title = win.title ?? ""
            if title != lastTitle {
                lastTitle = title
                lastLocation = SlackLocation.parse(windowTitle: title)
            }
        }

        lock.lock()
        var items = tracked
        let gen = generation
        lock.unlock()

        let hitTest = tick % 3 == 0
        var alive: [Tracked] = []
        alive.reserveCapacity(items.count)
        for i in items.indices {
            let frames = items[i].elements.compactMap { $0.frame }.filter { $0.width > 0 && $0.height > 0 }
            guard let first = frames.first else { continue } // scrolled away / destroyed
            items[i].frame = frames.dropFirst().reduce(first) { $0.union($1) }
            if hitTest {
                let clip = items[i].clipInWindow.offsetBy(dx: wf.minX, dy: wf.minY)
                items[i].occluded = isOccluded(items[i], visible: items[i].frame.intersection(clip), app: app)
            }
            alive.append(items[i])
        }

        lock.lock()
        if generation == gen { tracked = alive }
        lock.unlock()

        let cards = alive.map { item in
            CardModel(id: item.id,
                      frame: item.frame,
                      clip: item.clipInWindow.offsetBy(dx: wf.minX, dy: wf.minY).intersection(wf),
                      content: item.content,
                      occluded: item.occluded)
        }
        publishIfChanged(SlackSnapshot(slackRunning: true, windowFrame: wf, windowID: cachedWindowID,
                                       isFrontmost: isFront, location: lastLocation, cards: cards))
    }

    private func lookUpSlack() -> SlackApp? {
        lock.lock()
        let current = slack
        lock.unlock()
        if let current, !current.isTerminated { return current }
        guard Date().timeIntervalSince(lastSlackLookup) > 2 else { return nil }
        lastSlackLookup = Date()
        let found = SlackApp.find()
        lock.lock(); slack = found; lock.unlock()
        return found
    }

    /// Returns true when the window is different from the previous one.
    @discardableResult
    private func setWindow(_ newWindow: AXUIElement?, frame: CGRect?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let changed: Bool
        switch (window, newWindow) {
        case (nil, nil): changed = false
        case let (old?, new?): changed = !old.isSame(as: new)
        default: changed = true
        }
        if changed {
            tracked = []
            generation += 1
        }
        window = newWindow
        windowFrame = frame
        return changed && newWindow != nil
    }

    /// Something else of Slack's (a menu, emoji picker, hover card) is on top
    /// of this message if the element under the card is neither one of the
    /// message's text nodes nor one of their ancestors.
    private func isOccluded(_ item: Tracked, visible: CGRect, app: SlackApp) -> Bool {
        guard !visible.isNull, visible.width > 4, visible.height > 4 else { return false }
        let points = [
            CGPoint(x: visible.midX, y: visible.midY),
            CGPoint(x: visible.minX + 6, y: visible.minY + min(8, visible.height / 2)),
        ]
        for point in points {
            guard let hit = AX.element(in: app.element, at: point) else { continue }
            let ours = item.elements.contains { $0.isSame(as: hit) }
                || item.ancestors.contains { $0.isSame(as: hit) }
            if !ours { return true }
        }
        return false
    }

    // MARK: - Scan loop (slow)

    private func scanTick() {
        lock.lock()
        let win = window
        let wf = windowFrame
        let gen = generation
        let previous = Dictionary(tracked.map { ($0.id, $0.occluded) }, uniquingKeysWith: { a, _ in a })
        lock.unlock()
        guard let win, let wf else { return }

        let found = scanner.scan(window: win, bounds: wf)

        var seen: [String: Int] = [:]
        let items: [Tracked] = found.map { secret in
            let base = secret.token.fingerprint
            let n = seen[base, default: 0]
            seen[base] = n + 1
            let id = "\(base)-\(n)"
            let content: CardContent
            switch keyring.decrypt(secret.token) {
            case .plaintext(let text): content = .plaintext(text)
            case .missingKey(let keyID): content = .missingKey(keyID)
            case .failed: content = .failed
            }
            return Tracked(id: id,
                           elements: secret.elements,
                           ancestors: secret.ancestors,
                           content: content,
                           clipInWindow: secret.clip.offsetBy(dx: -wf.minX, dy: -wf.minY),
                           frame: secret.frame,
                           occluded: previous[id] ?? false)
        }

        lock.lock()
        if generation == gen {
            tracked = items
            generation += 1
        }
        lock.unlock()
    }

    // MARK: - Delivery

    private func publishIfChanged(_ snapshot: SlackSnapshot) {
        guard snapshot != lastPublished else { return }
        lastPublished = snapshot
        deliver(snapshot)
    }

    private func deliver(_ snapshot: SlackSnapshot, force: Bool = false) {
        // A tick already in flight when stop() ran must not publish afterwards.
        lock.lock(); let isRunning = running; lock.unlock()
        guard isRunning || force else { return }
        let publish = self.publish
        DispatchQueue.main.async {
            MainActor.assumeIsolated { publish(snapshot) }
        }
    }
}
