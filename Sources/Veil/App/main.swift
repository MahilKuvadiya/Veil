import AppKit

// `veil <command>` (the installed command runs this same binary): set up and
// control Veil from the terminal without opening any window.
if let exitCode = CLI.runIfRequested(CommandLine.arguments) {
    exit(exitCode)
}

// Only one Veil at a time (it may be started by login and by `veil start`).
let me = ProcessInfo.processInfo.processIdentifier
if NSRunningApplication.runningApplications(withBundleIdentifier: Shared.bundleID)
    .contains(where: { $0.processIdentifier != me && !$0.isTerminated }) {
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    // No Dock icon and no menu bar icon (also set by LSUIElement in Info.plist).
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) {
        app.run()
    }
}
