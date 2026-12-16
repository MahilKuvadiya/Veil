import ApplicationServices
import Foundation

/// Subscribes to Slack's accessibility notifications (window moved or resized,
/// channel title changed, content changed, focus moved) so Veil reacts the
/// moment Slack changes instead of waiting for its next poll.
///
/// AXObserver delivers on a run loop, so it gets a small dedicated thread.
final class SlackObserver: @unchecked Sendable {
    var onEvent: (() -> Void)?

    private let lock = NSLock()
    private var observer: AXObserver?
    private var observedPID: pid_t = 0
    private var runLoop: CFRunLoop?
    private var thread: Thread?

    private static let notifications: [String] = [
        kAXFocusedWindowChangedNotification,
        kAXMainWindowChangedNotification,
        kAXWindowMovedNotification,
        kAXWindowResizedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
        kAXTitleChangedNotification,
        kAXFocusedUIElementChangedNotification,
        kAXValueChangedNotification,
        kAXUIElementDestroyedNotification,
        kAXCreatedNotification,
        kAXSelectedChildrenChangedNotification,
        kAXRowCountChangedNotification,
        "AXLayoutComplete",
        "AXLoadComplete",
    ]

    func attach(to slack: SlackApp) {
        startThreadIfNeeded()
        lock.lock()
        let alreadyAttached = observer != nil && observedPID == slack.pid
        let loop = runLoop
        lock.unlock()
        guard !alreadyAttached, let loop else { return }

        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            self?.install(pid: slack.pid, app: slack.element)
        }
        CFRunLoopWakeUp(loop)
    }

    func detach() {
        lock.lock()
        let loop = runLoop
        lock.unlock()
        guard let loop else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            self?.uninstall()
        }
        CFRunLoopWakeUp(loop)
    }

    // MARK: - Run loop thread

    private func startThreadIfNeeded() {
        lock.lock()
        guard thread == nil else { lock.unlock(); return }
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [weak self] in
            self?.lock.lock()
            self?.runLoop = CFRunLoopGetCurrent()
            self?.lock.unlock()
            ready.signal()
            // Keep the run loop alive even with no sources attached yet.
            let port = Port()
            RunLoop.current.add(port, forMode: .default)
            while true { RunLoop.current.run(mode: .default, before: .distantFuture) }
        }
        t.name = "veil.slack-observer"
        t.qualityOfService = .userInteractive
        thread = t
        lock.unlock()
        t.start()
        ready.wait()
    }

    // Runs on the observer thread.
    private func install(pid: pid_t, app: AXUIElement) {
        uninstall()
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            Unmanaged<SlackObserver>.fromOpaque(refcon).takeUnretainedValue().onEvent?()
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let created else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.notifications {
            AXObserverAddNotification(created, app, name as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(created), .defaultMode)
        lock.lock()
        observer = created
        observedPID = pid
        lock.unlock()
    }

    // Runs on the observer thread.
    private func uninstall() {
        lock.lock()
        let old = observer
        observer = nil
        observedPID = 0
        lock.unlock()
        if let old {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(old), .defaultMode)
        }
    }
}
