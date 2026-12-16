import AppKit
import Combine
import VeilCore

/// The background app. It has no windows and no menu bar icon: everything is
/// configured with the `veil` command, which talks to it through shared
/// preferences and distributed notifications. The only things it draws are
/// the decrypted cards over Slack and the secure message box.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let keyring = Keyring()
    private lazy var store = ChannelStore(keyring: keyring)
    private let overlay = OverlayController()
    private var monitor: SlackMonitor!
    private var composer: ComposerController!
    private var settings = Settings.load()
    private var latestSnapshot = SlackSnapshot()
    private var permissionTimer: Timer?
    private var monitorRunning = false
    private var systemEventsObserved = false
    private var subscriptions = Set<AnyCancellable>()
    private var eventMonitors: [Any] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        monitor = SlackMonitor(keyring: keyring) { [weak self] snapshot in
            self?.handle(snapshot)
        }
        composer = ComposerController(store: store, monitor: monitor,
                                      currentSnapshot: { [weak self] in self?.latestSnapshot ?? SlackSnapshot() })

        store.$channels.dropFirst().sink { [weak self] _ in
            self?.monitor.rescanSoon()
        }.store(in: &subscriptions)

        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: ChannelStore.changedNotification, object: nil, queue: .main) { [weak self] note in
            let sender = note.object as? String
            MainActor.assumeIsolated {
                guard let self, sender != String(ProcessInfo.processInfo.processIdentifier) else { return }
                self.store.reload()
            }
        }
        center.addObserver(forName: Shared.Note.configChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySettings() }
        }
        center.addObserver(forName: Shared.Note.diagnoseRequest, object: nil, queue: .main) { [weak self] note in
            let path = note.userInfo?["path"] as? String
            MainActor.assumeIsolated { self?.writeDiagnostics(to: path) }
        }

        applySettings()
        startWhenTrusted()
    }

    func applicationWillTerminate(_ notification: Notification) {
        composer.close()
        monitor.stop()
        UserDefaults.standard.set(false, forKey: Shared.peekingKey)
    }

    // MARK: - Settings (from `veil config`, `veil pause`, `veil resume`)

    private func applySettings() {
        UserDefaults.standard.synchronize()
        settings = Settings.load()
        overlay.appearance = switch settings[.theme] {
        case "light": NSAppearance(named: .aqua)
        case "dark": NSAppearance(named: .darkAqua)
        default: nil
        }
        setPaused(settings.paused)
        registerHotkeys()
    }

    private func registerHotkeys() {
        HotKeys.shared.unregisterAll()
        overlay.isPeeking = false
        var report: [String: String] = [:]

        func register(_ key: ConfigKey, onPress: @escaping () -> Void, onRelease: (() -> Void)? = nil) {
            // "<result>|<shortcut>", so `veil config set` can tell this
            // registration from the one before it.
            let value = settings[key]
            guard let hotkey = settings.hotkey(key) else { report[key.rawValue] = "off|off"; return }
            do {
                try HotKeys.shared.register(hotkey, onPress: onPress, onRelease: onRelease)
                report[key.rawValue] = "ok|\(value)"
            } catch {
                report[key.rawValue] = "\(error)|\(value)"
            }
        }

        register(.composeHotkey) { [weak self] in self?.composer.toggle() }
        register(.pauseHotkey) { [weak self] in self?.togglePauseFromHotkey() }
        if settings[.peekMode] == "toggle" {
            register(.peekHotkey) { [weak self] in
                guard let self else { return }
                self.overlay.isPeeking.toggle()
            }
        } else {
            register(.peekHotkey, onPress: { [weak self] in self?.overlay.isPeeking = true },
                     onRelease: { [weak self] in self?.overlay.isPeeking = false })
        }
        UserDefaults.standard.set(report, forKey: Shared.Status.hotkeys)
    }

    private func togglePauseFromHotkey() {
        let paused = !settings.paused
        settings.paused = paused
        UserDefaults.standard.set(paused, forKey: Shared.pausedKey)
        setPaused(paused)
    }

    private func setPaused(_ paused: Bool) {
        overlay.isPaused = paused
        if paused {
            if monitorRunning {
                monitorRunning = false
                monitor.stop()
            }
            composer.close()
        } else {
            startMonitor()
        }
    }

    // MARK: - Permission

    /// Without Accessibility access Veil can't read Slack. macOS shows its own
    /// prompt once; `veil status` and the installer tell the user what to do.
    private func startWhenTrusted() {
        if AX.isTrusted(prompt: true) {
            permissionGranted()
            return
        }
        UserDefaults.standard.set(false, forKey: Shared.Status.accessibilityGranted)
        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                if AX.isTrusted(prompt: false) {
                    timer.invalidate()
                    self?.permissionGranted()
                }
            }
        }
    }

    private func permissionGranted() {
        permissionTimer?.invalidate()
        permissionTimer = nil
        UserDefaults.standard.set(true, forKey: Shared.Status.accessibilityGranted)
        observeSystemEvents()
        if !settings.paused { startMonitor() }
    }

    private func startMonitor() {
        guard !monitorRunning, AX.isTrusted(prompt: false) else { return }
        monitorRunning = true
        monitor.start()
    }

    // MARK: - Snapshots

    private func handle(_ snapshot: SlackSnapshot) {
        latestSnapshot = snapshot
        overlay.apply(snapshot)
    }

    // MARK: - Diagnostics (`veil diagnose`)

    private func writeDiagnostics(to path: String?) {
        guard let path else { return }
        guard let slack = monitor.currentSlack()?.app ?? SlackApp.find() else {
            Shared.post(Shared.Note.diagnoseDone, ["path": path, "error": "Slack isn't running."])
            return
        }
        Task.detached {
            let text = AXDump.dump(slack: slack)
            var failure = ""
            do { try text.write(toFile: path, atomically: true, encoding: .utf8) } catch { failure = "\(error)" }
            Shared.post(Shared.Note.diagnoseDone, ["path": path, "error": failure])
        }
    }

    // MARK: - Reacting instantly to app, Space and input changes

    private func observeSystemEvents() {
        guard !systemEventsObserved else { return }
        systemEventsObserved = true
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let self else { return }
                if let id = app?.bundleIdentifier, SlackApp.bundleIdentifiers.contains(id) {
                    self.overlay.slackActivated()
                } else {
                    self.overlay.otherAppActivated()
                }
                self.monitor.kick()
            }
        }
        for name in [NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
                     NSWorkspace.didDeactivateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.monitor.kick() }
            }
        }
        center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.overlay.spaceChanged()
                self?.monitor.kick()
            }
        }

        // Global monitors see input meant for other apps (needs Accessibility,
        // which is why they are added only once it is granted).
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                self?.overlay.mouseDown(atAX: Self.pointerInAXCoordinates())
                self?.monitor.kick()
            }
        }) { eventMonitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            MainActor.assumeIsolated {
                self?.overlay.scrolled(deltaY: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                                       phase: event.phase.rawValue, momentumPhase: event.momentumPhase.rawValue,
                                       atAX: Self.pointerInAXCoordinates())
                self?.monitor.kick()
            }
        }) { eventMonitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .leftMouseDragged], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.monitor.kick() }
        }) { eventMonitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            MainActor.assumeIsolated {
                self?.overlay.commandKey(isDown: event.modifierFlags.contains(.command))
            }
        }) { eventMonitors.append(m) }
    }

    /// NSEvent.mouseLocation is Cocoa (bottom-left origin); AX is top-left.
    private static func pointerInAXCoordinates() -> CGPoint {
        let cocoa = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: cocoa.x, y: primaryHeight - cocoa.y)
    }
}
