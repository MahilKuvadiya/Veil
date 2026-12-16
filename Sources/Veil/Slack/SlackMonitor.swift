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
/// - refresh: re-reads the window and the positions of messages already found.
///   A position read costs about 0.03 ms, so while anything is moving this runs
///   at display rate (120 Hz) and cards follow scrolling without lag. It slows
///   down when Slack is idle.
/// - scan: a full walk of Slack's accessibility tree to find tokens (about
///   50 ms). It runs as soon as something happens (scroll, click, channel or
///   window change, Slack UI notification) and back-to-back while activity
///   continues, otherwise every 400 ms as a safety net.
///
/// Snapshots are delivered on the main thread.
final class SlackMonitor: @unchecked Sendable {
    private let keyring: Keyring
    private let publish: @MainActor (SlackSnapshot) -> Void
    private let scanner = MessageScanner()

    private let scanQueue = DispatchQueue(label: "veil.monitor.scan", qos: .userInitiated)
    private let refreshQueue = DispatchQueue(label: "veil.monitor.refresh", qos: .userInteractive)
    private var refreshTimer: DispatchSourceTimer?
    private var safetyScanTimer: DispatchSourceTimer?
    private let observer = SlackObserver()

    private enum Pace: Equatable {
        case hot, warm, idle
        var interval: DispatchTimeInterval {
            switch self {
            case .hot: .milliseconds(8)     // ~120 Hz, matches ProMotion
            case .warm: .milliseconds(33)
            case .idle: .milliseconds(200)
            }
        }
    }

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

    // Shared between the loops. Guarded by `lock`.
    private let lock = NSLock()
    private var slack: SlackApp?
    private var window: AXUIElement?
    private var windowFrame: CGRect?
    private var tracked: [Tracked] = []
    private var generation = 0
    private var running = false
    private var hotUntil = Date.distantPast
    private var scanRunning = false
    private var scanAgain = false

    // Only touched on refreshQueue.
    private var pace: Pace = .idle
    private var lastSlackLookup = Date.distantPast
    private var cachedWindowID: CGWindowID?
    private var cachedWindowIDFrame: CGRect?
    private var lastWindowIDCheck = Date.distantPast
    private var lastHitTest = Date.distantPast
    private var lastTitle: String?
    private var lastLocation: SlackLocation?
    private var lastPublished: SlackSnapshot?

    init(keyring: Keyring, publish: @escaping @MainActor (SlackSnapshot) -> Void) {
        self.keyring = keyring
        self.publish = publish
        observer.onEvent = { [weak self] in self?.kick() }
    }

    func start() {
        guard refreshTimer == nil else { return }
        lock.lock(); running = true; lock.unlock()

        let refresh = DispatchSource.makeTimerSource(flags: .strict, queue: refreshQueue)
        refresh.schedule(deadline: .now(), repeating: pace.interval, leeway: .milliseconds(1))
        refresh.setEventHandler { [weak self] in self?.refreshTick() }
        refresh.resume()
        refreshTimer = refresh

        let safety = DispatchSource.makeTimerSource(queue: scanQueue)
        safety.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(400), leeway: .milliseconds(50))
        safety.setEventHandler { [weak self] in self?.requestScan() }
        safety.resume()
        safetyScanTimer = safety
        kick()
    }

    func stop() {
        refreshTimer?.cancel(); refreshTimer = nil
        safetyScanTimer?.cancel(); safetyScanTimer = nil
        observer.detach()
        lock.lock(); tracked = []; generation += 1; running = false; lock.unlock()
        refreshQueue.async { [weak self] in self?.lastPublished = nil }
        deliver(SlackSnapshot(), force: true)
    }

    /// Something happened (scroll, click, app switch, Slack UI change): run at
    /// full speed for a moment, refresh right away and scan as soon as possible.
    func kick() {
        guard heatUp() else { return }
        refreshQueue.async { [weak self] in self?.refreshTick() }
    }

    /// Stay at full speed for a moment and scan soon. Returns false when stopped.
    @discardableResult
    private func heatUp() -> Bool {
        lock.lock()
        hotUntil = Date().addingTimeInterval(0.8)
        let isRunning = running
        lock.unlock()
        if isRunning { requestScan() }
        return isRunning
    }

    /// Ask for a scan now, e.g. after a key was added.
    func rescanSoon() { kick() }

    /// The Slack app and its focused window, for the composer.
    func currentSlack() -> (app: SlackApp, window: AXUIElement?)? {
        lock.lock(); defer { lock.unlock() }
        guard let slack, !slack.isTerminated else { return nil }
        return (slack, window)
    }

    // MARK: - Refresh loop (fast)

    private func refreshTick() {
        lock.lock()
        let isRunning = running
        let hot = Date() < hotUntil
        lock.unlock()
        guard isRunning else { return }

        guard let app = lookUpSlack() else {
            setWindow(nil, frame: nil)
            setPace(.idle)
            publishIfChanged(SlackSnapshot())
            return
        }
        guard let win = app.focusedWindow(), let wf = win.frame, wf.width > 0,
              win.bool(kAXMinimizedAttribute) != true, !app.runningApp.isHidden else {
            setWindow(nil, frame: nil)
            setPace(.idle)
            publishIfChanged(SlackSnapshot(slackRunning: true))
            return
        }
        let windowChanged = setWindow(win, frame: wf)

        // A new channel: drop the old channel's cards at once, then scan.
        let title = win.title ?? ""
        var channelChanged = false
        if title != lastTitle {
            channelChanged = lastTitle != nil
            lastTitle = title
            lastLocation = SlackLocation.parse(windowTitle: title)
        }
        if channelChanged {
            clearTracked()
        }
        if windowChanged || channelChanged { heatUp() }

        let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == app.pid
        let now = Date()
        if cachedWindowIDFrame != wf || now.timeIntervalSince(lastWindowIDCheck) > 0.25 {
            cachedWindowID = app.windowID(matching: wf)
            cachedWindowIDFrame = wf
            lastWindowIDCheck = now
        }

        lock.lock()
        var items = tracked
        let gen = generation
        lock.unlock()

        // Hit-testing for popups costs more than a position read; do it ~10x/s.
        let hitTest = now.timeIntervalSince(lastHitTest) > 0.1
        if hitTest { lastHitTest = now }
        var moved = false
        var alive: [Tracked] = []
        alive.reserveCapacity(items.count)
        for i in items.indices {
            let frames = items[i].elements.compactMap { $0.frame }.filter { $0.width > 0 && $0.height > 0 }
            guard let first = frames.first else { moved = true; continue } // scrolled away / destroyed
            let frame = frames.dropFirst().reduce(first) { $0.union($1) }
            if frame != items[i].frame { moved = true }
            items[i].frame = frame
            if hitTest {
                let clip = items[i].clipInWindow.offsetBy(dx: wf.minX, dy: wf.minY)
                items[i].occluded = isOccluded(items[i], visible: items[i].frame.intersection(clip), app: app)
            }
            alive.append(items[i])
        }

        lock.lock()
        if generation == gen { tracked = alive }
        lock.unlock()

        // Movement (scrolling, a new message pushing others up) means new
        // messages may be coming into view: stay fast and scan again.
        if moved { heatUp() }
        setPace(hot || moved ? .hot : (isFront ? .warm : .idle))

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

    private func setPace(_ newPace: Pace) {
        guard newPace != pace, let timer = refreshTimer else { return }
        pace = newPace
        timer.schedule(deadline: .now() + newPace.interval, repeating: newPace.interval, leeway: .milliseconds(1))
    }

    private func lookUpSlack() -> SlackApp? {
        lock.lock()
        let current = slack
        lock.unlock()
        if let current, !current.isTerminated { return current }
        guard Date().timeIntervalSince(lastSlackLookup) > 1 else { return nil }
        lastSlackLookup = Date()
        let found = SlackApp.find()
        lock.lock(); slack = found; lock.unlock()
        if let found { observer.attach(to: found) } else { observer.detach() }
        return found
    }

    private func clearTracked() {
        lock.lock()
        tracked = []
        generation += 1
        lock.unlock()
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

    // MARK: - Scan loop

    /// Coalesces scan requests: at most one scan runs at a time, and a request
    /// made during a scan causes exactly one more.
    private func requestScan() {
        lock.lock()
        guard running else { lock.unlock(); return }
        if scanRunning {
            scanAgain = true
            lock.unlock()
            return
        }
        scanRunning = true
        lock.unlock()
        scanQueue.async { [weak self] in self?.scanLoop() }
    }

    private func scanLoop() {
        while true {
            let started = Date()
            scanTick()
            let took = Date().timeIntervalSince(started)

            lock.lock()
            let again = scanAgain && running
            scanAgain = false
            if !again { scanRunning = false }
            lock.unlock()
            guard again else { return }
            // Every AX query runs on Slack's main thread. Leave it at least as
            // much time as the scan took, so Slack itself stays smooth.
            Thread.sleep(forTimeInterval: min(max(took, 0.01), 0.05))
        }
    }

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

        var changed = false
        lock.lock()
        if generation == gen {
            changed = items.map(\.id) != tracked.map(\.id)
            tracked = items
            generation += 1
        }
        lock.unlock()
        // Show new cards now instead of waiting for the next refresh tick.
        if changed { refreshQueue.async { [weak self] in self?.refreshTick() } }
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
