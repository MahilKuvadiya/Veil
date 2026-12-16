import AppKit
import Carbon
import Combine
import SwiftUI
import UniformTypeIdentifiers
import VeilCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let keyring = Keyring()
    private lazy var store = ChannelStore(keyring: keyring)
    private let model = AppModel()
    private let overlay = OverlayController()
    private var monitor: SlackMonitor!
    private var composer: ComposerController!
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var latestSnapshot = SlackSnapshot()
    private var permissionTimer: Timer?
    private var monitorRunning = false
    private var subscriptions = Set<AnyCancellable>()
    private var eventMonitors: [Any] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        monitor = SlackMonitor(keyring: keyring) { [weak self] snapshot in
            self?.handle(snapshot)
        }
        composer = ComposerController(store: store, monitor: monitor,
                                      currentSnapshot: { [weak self] in self?.latestSnapshot ?? SlackSnapshot() },
                                      openSettings: { [weak self] in self?.showSettings(.channels) })

        overlay.appearance = model.overlayTheme.appearance
        model.$overlayTheme.dropFirst().sink { [weak self] theme in
            self?.overlay.appearance = theme.appearance
        }.store(in: &subscriptions)
        model.$paused.dropFirst().removeDuplicates().sink { [weak self] paused in
            self?.applyPause(paused)
        }.store(in: &subscriptions)
        store.$channels.dropFirst().sink { [weak self] _ in
            self?.monitor.rescanSoon()
        }.store(in: &subscriptions)

        setUpStatusItem()
        observeSystemEvents()
        HotKeys.shared.register(keyCode: kVK_ANSI_E, modifiers: cmdKey | optionKey) { [weak self] in
            self?.composer.toggle()
        }
        HotKeys.shared.register(keyCode: kVK_ANSI_P, modifiers: cmdKey | optionKey) { [weak self] in
            self?.model.paused.toggle()
        }

        startWhenTrusted(prompt: true)
    }

    // MARK: - Reacting instantly to app, Space and input changes

    private func observeSystemEvents() {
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

        // Global monitors see input meant for other apps (needs Accessibility).
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                // NSEvent.mouseLocation is Cocoa (bottom-left); convert to AX (top-left).
                let cocoa = NSEvent.mouseLocation
                let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
                self?.overlay.mouseDown(atAX: CGPoint(x: cocoa.x, y: primaryHeight - cocoa.y))
                self?.monitor.kick()
            }
        }) { eventMonitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            MainActor.assumeIsolated {
                let cocoa = NSEvent.mouseLocation
                let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
                self?.overlay.scrolled(deltaY: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                                       phase: event.phase.rawValue, momentumPhase: event.momentumPhase.rawValue,
                                       atAX: CGPoint(x: cocoa.x, y: primaryHeight - cocoa.y))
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

    func applicationWillTerminate(_ notification: Notification) {
        composer.close()
        monitor.stop()
    }

    // MARK: - Permission

    private func startWhenTrusted(prompt: Bool) {
        if AX.isTrusted(prompt: prompt) {
            permissionGranted()
            return
        }
        model.accessibilityGranted = false
        showSettings(.general)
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
        model.accessibilityGranted = true
        if !model.paused { startMonitor() }
        if store.channels.isEmpty { showSettings(.channels) }
    }

    private func startMonitor() {
        guard !monitorRunning, model.accessibilityGranted else { return }
        monitorRunning = true
        monitor.start()
    }

    private func applyPause(_ paused: Bool) {
        overlay.isPaused = paused
        if paused {
            monitorRunning = false
            monitor.stop()
        } else {
            startMonitor()
        }
        updateStatusIcon(paused: paused)
    }

    // MARK: - Snapshots

    private func handle(_ snapshot: SlackSnapshot) {
        latestSnapshot = snapshot
        overlay.apply(snapshot)
        model.update(from: snapshot)
    }

    // MARK: - Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateStatusIcon(paused: model.paused)
    }

    /// `paused` is passed in because @Published sinks run before the property changes.
    private func updateStatusIcon(paused: Bool) {
        let name = paused ? "lock.slash" : "lock.shield"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Veil")
        image?.isTemplate = true
        statusItem?.button?.image = image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let status = NSMenuItem(title: statusLine(), action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        let compose = NSMenuItem(title: "Write Secure Message…", action: #selector(composeMessage), keyEquivalent: "e")
        compose.keyEquivalentModifierMask = [.command, .option]
        compose.target = self
        menu.addItem(compose)

        let pause = NSMenuItem(title: model.paused ? "Resume Overlay" : "Pause Overlay",
                               action: #selector(togglePause), keyEquivalent: "p")
        pause.keyEquivalentModifierMask = [.command, .option]
        pause.target = self
        menu.addItem(pause)

        menu.addItem(.separator())
        let channels = NSMenuItem(title: "Protected Channels…", action: #selector(openChannels), keyEquivalent: "")
        channels.target = self
        menu.addItem(channels)
        let settings = NSMenuItem(title: "Settings…", action: #selector(openGeneral), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Veil", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func statusLine() -> String {
        if !model.accessibilityGranted { return "Needs Accessibility access" }
        if model.paused { return "Paused" }
        guard latestSnapshot.slackRunning else { return "Waiting for Slack" }
        guard let location = latestSnapshot.location else { return "Watching Slack" }
        let protected = store.channel(matching: location) != nil
        return protected ? "🔒 \(location.channel) is protected" : "\(location.channel) is not protected"
    }

    @objc private func composeMessage() { composer.show() }
    @objc private func togglePause() { model.paused.toggle() }
    @objc private func openChannels() { showSettings(.channels) }
    @objc private func openGeneral() { showSettings(.general) }

    // MARK: - Settings window

    private func showSettings(_ tab: SettingsTab) {
        model.settingsTab = tab
        if settingsWindow == nil {
            let actions = SettingsActions(
                openAccessibilitySettings: {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                },
                recheckPermission: { [weak self] in self?.startWhenTrusted(prompt: true) },
                saveDiagnostics: { [weak self] in self?.saveDiagnostics() })
            let view = SettingsView(model: model, store: store, actions: actions)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 500),
                                  styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "Veil"
            window.contentView = NSHostingView(rootView: view)
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
        // macOS may refuse to activate a menu bar app while another app is in
        // front, which would leave this window behind Slack.
        settingsWindow?.orderFrontRegardless()
    }

    /// Opening Veil again (Finder, Spotlight, `open`) shows the settings window,
    /// in case the menu bar icon is hidden by the notch or a menu bar manager.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings(model.settingsTab)
        return false
    }

    private func saveDiagnostics() {
        guard let slack = monitor.currentSlack()?.app ?? SlackApp.find() else {
            let alert = NSAlert()
            alert.messageText = "Slack isn't running"
            alert.informativeText = "Open Slack on a channel with encrypted messages, then try again."
            alert.runModal()
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "veil-ax-dump.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task.detached {
            let text = AXDump.dump(slack: slack)
            try? text.write(to: url, atomically: true, encoding: .utf8)
            await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }
}
