import AppKit
import Darwin
import VeilCore

/// The `veil` terminal command: everything about Veil is set up and controlled
/// from here (the app itself has no windows). The installer puts a small
/// `veil` script on the PATH that runs this same binary inside Veil.app, so
/// both share the same Keychain items and preferences.
///
/// Read-only commands (list, status, config, doctor) never read keys,
/// so they never cause a Keychain prompt.
enum CLI {
    /// The public GitHub repo: install.sh on main, Veil.zip, SHA256SUMS and
    /// VERSION attached to each release.
    static let repo = ProcessInfo.processInfo.environment["VEIL_REPO"] ?? "MahilKuvadiya/Veil"
    static var installURL: String { "https://raw.githubusercontent.com/\(repo)/main/install.sh" }

    private static let commands: Set<String> = [
        "join", "create", "invite", "list", "rename", "remove",
        "config", "start", "stop", "restart", "pause", "resume",
        "status", "doctor", "permissions", "diagnose", "update", "uninstall",
        "help", "--help", "-h", "version", "--version",
    ]

    /// Returns an exit code when the arguments are a command, nil to start the
    /// background app as usual.
    static func runIfRequested(_ arguments: [String]) -> Int32? {
        // Typed in a terminal with no command: show help instead of starting
        // the background app inside the terminal.
        if arguments.count == 1 {
            guard isatty(STDIN_FILENO) != 0 else { return nil }
            print(help)
            return 0
        }
        // macOS and Xcode may pass flags like -psn_… or -NSDocument…; anything
        // else that isn't a command is a typo.
        guard commands.contains(arguments[1]) else {
            if arguments[1].hasPrefix("-") { return nil }
            printError("Unknown command \"\(arguments[1])\". See  veil help")
            return 2
        }
        return MainActor.assumeIsolated {
            do {
                return try run(Array(arguments.dropFirst()))
            } catch let error as UsageError {
                printError(error.message)
                return 2
            } catch VeilError.invalidInvite {
                printError("That invite code isn't valid. Check it was copied completely (it starts with veil1.).")
                return 1
            } catch let error as ConfigKey.ValidationError {
                printError(error.description)
                return 2
            } catch {
                printError(error.localizedDescription)
                return 1
            }
        }
    }

    struct UsageError: Error { let message: String }

    @MainActor
    private static func run(_ args: [String]) throws -> Int32 {
        let rest = Array(args.dropFirst())
        switch args[0] {
        case "join": return try join(rest)
        case "create": return try create(rest)
        case "invite": return try invite(rest)
        case "list": return list()
        case "rename": return try rename(rest)
        case "remove": return try remove(rest)
        case "config": return try config(rest)
        case "start": return start()
        case "stop": return stop()
        case "restart": _ = stop(quiet: true); return start()
        case "pause": return setPaused(true)
        case "resume": return setPaused(false)
        case "status": return status()
        case "doctor": return doctor()
        case "permissions": return permissions(wait: rest.contains("--wait"))
        case "diagnose": return try diagnose(rest)
        case "update": return update()
        case "uninstall": return try uninstall(rest)
        case "version", "--version":
            print(version)
            if let latest = latestVersion(), isNewer(latest, than: version) { print("Version \(latest) is available: veil update") }
            return 0
        default: print(help); return 0
        }
    }

    // MARK: - Keys

    @MainActor
    private static func join(_ args: [String]) throws -> Int32 {
        let (positional, options) = try parse(args, valueOptions: ["--as"])
        guard positional.count <= 1 else { throw UsageError(message: "Usage: veil join [<invite code>] [--as <name>]") }
        let code = try readSecret(positional.first, prompt: "Paste the invite code (hidden) and press Return: ")
        let invite = try Invite(code: code)
        let store = KeyStore(keyring: Keyring(), loadKeys: false)
        let name = options["--as"] ?? (invite.name.isEmpty ? "key-\(invite.key.keyID)" : invite.name)
        if let existing = store.keys.first(where: { $0.keyID == invite.key.keyID }), options["--as"] == nil {
            print("You already have this key, as \"\(existing.name)\".")
            return 0
        }
        do {
            let entry = try store.add(name: name, key: invite.key)
            print("✓ Added key \"\(entry.name)\" (\(entry.keyID)). Messages sent with it now show as text in Slack.")
        } catch KeyStore.StoreError.nameTaken(let taken) {
            throw UsageError(message: "You already have a different key named \"\(taken)\". Add this one under another name:  veil join --as <name>")
        }
        hintIfNotRunning()
        return 0
    }

    @MainActor
    private static func create(_ args: [String]) throws -> Int32 {
        guard !args.isEmpty, !args.contains(where: { $0.hasPrefix("--") }) else {
            throw UsageError(message: "Usage: veil create <name>   e.g. veil create finance-team")
        }
        let store = KeyStore(keyring: Keyring(), loadKeys: false)
        let key = ChannelKey.generate()
        let entry = try store.add(name: args.joined(separator: " "), key: key)
        print("✓ Created key \"\(entry.name)\" (\(entry.keyID)).")
        printShareInstructions(Invite(key: key, name: entry.name).code)
        hintIfNotRunning()
        return 0
    }

    @MainActor
    private static func invite(_ args: [String]) throws -> Int32 {
        let (positional, options) = try parse(args, valueOptions: [], flags: ["--raw"])
        guard !positional.isEmpty else { throw UsageError(message: "Usage: veil invite <name> [--raw]") }
        let store = KeyStore(keyring: Keyring(), loadKeys: false)
        let entry = try find(positional.joined(separator: " "), in: store)
        guard let code = store.inviteCode(for: entry) else {
            throw UsageError(message: "The key \"\(entry.name)\" is missing from this Mac's Keychain. Add it again with an invite code.")
        }
        if options["--raw"] != nil {
            print(code)
        } else {
            print("Invite for key \"\(entry.name)\":")
            printShareInstructions(code)
        }
        return 0
    }

    /// The two ready-to-paste lines a teammate needs.
    private static func printShareInstructions(_ code: String) {
        print("""

        Send ONE of these lines to each person who should read messages sent with
        this key. It contains the key: share it privately (in person, a password
        manager, an end-to-end encrypted messenger), never in Slack, email or a ticket.

          New to Veil (installs and adds the key):
            curl -fsSL \(installURL) | bash -s -- --join \(code)

          Already has Veil:
            veil join \(code)
        """)
    }

    @MainActor
    private static func list() -> Int32 {
        let store = KeyStore(keyring: Keyring(), loadKeys: false)
        if store.keys.isEmpty {
            print("No keys yet. Run  veil join  (with an invite code) or  veil create <name>.")
        }
        let width = max(4, store.keys.map(\.name.count).max() ?? 0)
        for entry in store.keys {
            print("\(entry.name.padding(toLength: width, withPad: " ", startingAt: 0))  \(entry.keyID)")
        }
        return 0
    }

    @MainActor
    private static func rename(_ args: [String]) throws -> Int32 {
        guard args.count == 2 else { throw UsageError(message: "Usage: veil rename <name> <new name>   (quote names with spaces)") }
        let store = KeyStore(keyring: Keyring(), loadKeys: false)
        let entry = try find(args[0], in: store)
        do {
            let renamed = try store.rename(entry, to: args[1])
            print("✓ Renamed \"\(entry.name)\" to \"\(renamed.name)\". Only your list changes; the key is the same.")
        } catch KeyStore.StoreError.nameTaken(let taken) {
            throw UsageError(message: "You already have a key named \"\(taken)\".")
        }
        return 0
    }

    @MainActor
    private static func remove(_ args: [String]) throws -> Int32 {
        guard !args.isEmpty else { throw UsageError(message: "Usage: veil remove <name>") }
        let store = KeyStore(keyring: Keyring(), loadKeys: false)
        let entry = try find(args.joined(separator: " "), in: store)
        store.remove(entry)
        print("✓ Removed key \"\(entry.name)\" from this Mac. Messages sent with it now show an orange \"you don't have key \(entry.keyID)\" card.")
        return 0
    }

    @MainActor
    private static func find(_ name: String, in store: KeyStore) throws -> NamedKey {
        if let match = store.key(named: name) { return match }
        // Also accept a key ID, as shown by `veil list` and on orange cards.
        if let match = store.keys.first(where: { $0.keyID == name.lowercased() }) { return match }
        throw UsageError(message: "No key named \"\(name)\". See  veil list")
    }

    // MARK: - Settings

    private static func config(_ args: [String]) throws -> Int32 {
        let settings = Settings.load()
        switch args.first {
        case nil, "list":
            for key in ConfigKey.allCases {
                let value = settings[key]
                let marker = value == key.defaultValue ? "" : "   (default \(key.defaultValue))"
                print("\(key.rawValue.padding(toLength: 15, withPad: " ", startingAt: 0)) \(value)\(marker)")
                print("\(String(repeating: " ", count: 16))\(key.summary)")
            }
            print("")
            print("Change one with:  veil config set <name> <value>")
            return 0

        case "get":
            guard args.count == 2 else { throw UsageError(message: "Usage: veil config get <name>") }
            print(settings[try configKey(args[1])])
            return 0

        case "set":
            guard args.count >= 3 else {
                throw UsageError(message: "Usage: veil config set <name> <value>   e.g. veil config set compose-hotkey cmd+shift+e")
            }
            let key = try configKey(args[1])
            let value = try key.normalize(args[2...].joined(separator: " "))
            if key.isHotkey {
                var proposed = settings.values
                proposed[key] = value
                if let (a, b) = ConfigKey.hotkeyConflict(in: proposed) {
                    let other = a == key ? b : a
                    throw UsageError(message: "\(value) is already used by \(other.rawValue). Pick another shortcut.")
                }
            }
            if key == .autostart { try Autostart.set(value == "on") }
            Settings.set(key, value)
            Shared.post(Shared.Note.configChanged)
            print("✓ \(key.rawValue) = \(value)")
            if key.isHotkey, value != "off" { reportHotkey(key, value: value) }
            return 0

        case "reset":
            let keys = try args.count > 1 ? [configKey(args[1])] : ConfigKey.allCases
            var proposed = settings.values
            for key in keys { proposed[key] = key.defaultValue }
            if let (a, b) = ConfigKey.hotkeyConflict(in: proposed) {
                throw UsageError(message: "Resetting would give \(a.rawValue) and \(b.rawValue) the same shortcut. Change \(keys.contains(a) ? b.rawValue : a.rawValue) first.")
            }
            for key in keys {
                if key == .autostart { try Autostart.set(key.defaultValue == "on") }
                Settings.set(key, key.defaultValue)
            }
            Shared.post(Shared.Note.configChanged)
            print("✓ Reset \(keys.count == 1 ? keys[0].rawValue : "all settings") to the default.")
            return 0

        default:
            throw UsageError(message: "Usage: veil config [list | get <name> | set <name> <value> | reset [<name>]]")
        }
    }

    private static func configKey(_ name: String) throws -> ConfigKey {
        guard let key = ConfigKey(rawValue: name.lowercased()) else {
            let names = ConfigKey.allCases.map(\.rawValue).joined(separator: ", ")
            throw UsageError(message: "Unknown setting \"\(name)\". Settings: \(names)")
        }
        return key
    }

    /// After a shortcut change, tell the user if the running app couldn't
    /// register it (another app owns that combination).
    private static func reportHotkey(_ key: ConfigKey, value: String) {
        guard isRunning else { return }
        let symbols = (try? Hotkey(value).symbols) ?? value
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            UserDefaults.standard.synchronize()
            // The app stores "<result>|<shortcut>"; wait for this shortcut's.
            if let entry = (UserDefaults.standard.dictionary(forKey: Shared.Status.hotkeys) as? [String: String])?[key.rawValue],
               entry.hasSuffix("|" + value) {
                let result = String(entry.dropLast(value.count + 1))
                if result == "ok" {
                    print("  Active now: \(symbols)")
                } else {
                    print("  ⚠️ \(symbols) didn't work: \(result). Pick another shortcut.")
                }
                return
            }
        }
    }

    // MARK: - App control

    /// The background app's processes (never this command's own process).
    private static var appProcesses: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: Shared.bundleID)
            .filter { !$0.isTerminated && $0.processIdentifier != getpid() }
    }

    private static var isRunning: Bool { !appProcesses.isEmpty }

    /// Refuses to act on a path that isn't the installed Veil.app (e.g. when
    /// run from a build folder), so uninstall and autostart can't touch the
    /// wrong place.
    static func installedAppPath() throws -> String {
        let path = Bundle.main.bundlePath
        guard Bundle.main.bundleIdentifier == Shared.bundleID, path.hasSuffix(".app") else {
            throw UsageError(message: "Run this from the installed Veil.app (the veil command does that).")
        }
        return path
    }

    private static var appPath: String { Bundle.main.bundlePath }

    @discardableResult
    private static func start(quiet: Bool = false) -> Int32 {
        if isRunning {
            if !quiet { print("Veil is already running.") }
            return 0
        }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = [appPath]
        try? open.run()
        open.waitUntilExit()
        let deadline = Date().addingTimeInterval(5)
        while !isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        guard isRunning else {
            printError("Veil didn't start. Try:  open \"\(appPath)\"")
            return 1
        }
        if !quiet { print("✓ Veil is running.") }
        return 0
    }

    @discardableResult
    private static func stop(quiet: Bool = false) -> Int32 {
        let apps = appProcesses
        guard !apps.isEmpty else {
            if !quiet { print("Veil isn't running.") }
            return 0
        }
        apps.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(5)
        while isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        if isRunning {
            apps.forEach { $0.forceTerminate() }
            let hardDeadline = Date().addingTimeInterval(2)
            while isRunning && Date() < hardDeadline { Thread.sleep(forTimeInterval: 0.1) }
        }
        if !quiet { print("✓ Veil stopped. Encrypted messages show as ciphertext until you run  veil start") }
        return 0
    }

    private static func setPaused(_ paused: Bool) -> Int32 {
        UserDefaults.standard.set(paused, forKey: Shared.pausedKey)
        UserDefaults.standard.synchronize()
        Shared.post(Shared.Note.configChanged)
        print(paused ? "✓ Paused. Encrypted messages show as ciphertext until  veil resume" : "✓ Resumed.")
        if !paused { hintIfNotRunning() }
        return 0
    }

    // MARK: - Health

    @MainActor
    private static func status() -> Int32 {
        let settings = Settings.load()
        let store = KeyStore(keyring: Keyring(), loadKeys: false)
        let access = UserDefaults.standard.object(forKey: Shared.Status.accessibilityGranted) as? Bool
        print("Veil \(version)  (\(appPath))")
        print("Running:        \(isRunning ? (settings.paused ? "yes, paused" : "yes") : "no")")
        print("Accessibility:  \(access == true ? "on" : access == false ? "off" : "unknown")")
        print("Keys:           \(store.keys.isEmpty ? "none" : store.keys.map(\.name).joined(separator: ", "))")
        for key in ConfigKey.allCases where key.isHotkey {
            let value = settings[key]
            let label = key.rawValue.replacingOccurrences(of: "-hotkey", with: "")
            let shown = value == "off" ? "off" : ((try? Hotkey(value).symbols) ?? value)
            print("\((label + ":").padding(toLength: 16, withPad: " ", startingAt: 0))\(shown)")
        }
        print("Autostart:      \(Autostart.isEnabled ? "on" : "off")")
        if !isRunning || access != true || store.keys.isEmpty {
            print("")
            print("Something needs attention. Run  veil doctor")
        }
        return 0
    }

    @MainActor
    private static func doctor() -> Int32 {
        var problems = 0
        func check(_ ok: Bool, _ good: String, _ bad: String, fix: String) {
            if ok {
                print("✓ \(good)")
            } else {
                problems += 1
                print("✗ \(bad)")
                print("    → \(fix)")
            }
        }
        let settings = Settings.load()
        let store = KeyStore(keyring: Keyring(), loadKeys: false)
        let access = UserDefaults.standard.object(forKey: Shared.Status.accessibilityGranted) as? Bool

        check(ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)),
              "macOS 14 or later", "Veil needs macOS 14 or later", fix: "Update macOS.")
        check(isRunning, "Veil is running", "Veil isn't running", fix: "veil start")
        check(!settings.paused, "Veil isn't paused", "Veil is paused", fix: "veil resume")
        check(access == true, "Accessibility access is on",
              access == false ? "Accessibility access is off" : "Accessibility access unknown (Veil hasn't run yet)",
              fix: "veil permissions   (then turn on Veil in the list)")
        let slackInstalled = NSWorkspace.shared.urlForApplication(withBundleIdentifier: SlackApp.bundleIdentifiers[0]) != nil
        check(slackInstalled, "Slack desktop app is installed", "Slack desktop app not found",
              fix: "Install Slack for Mac from slack.com/downloads. Slack in a browser isn't supported.")
        check(!store.keys.isEmpty, "\(store.keys.count) key(s)", "No keys yet",
              fix: "veil join   (paste an invite code)   or   veil create <name>")
        for entry in store.keys {
            check(KeyVault.exists(keyID: entry.keyID), "Key \"\(entry.name)\" is stored",
                  "Key \"\(entry.name)\" is missing from the Keychain", fix: "veil remove \"\(entry.name)\", then add it again with an invite code")
        }
        let registered = UserDefaults.standard.dictionary(forKey: Shared.Status.hotkeys) as? [String: String] ?? [:]
        for key in ConfigKey.allCases where key.isHotkey {
            let value = settings[key]
            guard value != "off" else { continue }
            let symbols = (try? Hotkey(value).symbols) ?? value
            let entry = isRunning ? registered[key.rawValue] : nil
            let result = entry.flatMap { $0.hasSuffix("|" + value) ? String($0.dropLast(value.count + 1)) : nil }
            check(result == nil || result == "ok", "\(key.rawValue) \(symbols) works",
                  "\(key.rawValue) \(symbols): \(result ?? "")", fix: "veil config set \(key.rawValue) <another shortcut>")
        }
        print("")
        print(problems == 0 ? "Everything looks good." : "\(problems) problem(s) found.")
        return problems == 0 ? 0 : 1
    }

    private static func permissions(wait: Bool) -> Int32 {
        let granted = { () -> Bool in
            UserDefaults.standard.synchronize()
            return UserDefaults.standard.bool(forKey: Shared.Status.accessibilityGranted)
        }
        if granted() && isRunning {
            print("✓ Accessibility access is on.")
            return 0
        }
        if !isRunning { start(quiet: true) }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        print("Turn on \"Veil\" in System Settings › Privacy & Security › Accessibility.")
        print("(If Veil isn't in the list, click + and choose \(appPath).)")
        guard wait else { return 0 }
        print("Waiting… (press Ctrl-C to skip and do it later)")
        while !granted() {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        print("✓ Accessibility access is on.")
        return 0
    }

    private static func diagnose(_ args: [String]) throws -> Int32 {
        guard isRunning else { throw UsageError(message: "Veil isn't running. Start it with  veil start") }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        var path = args.first.map { ($0 as NSString).expandingTildeInPath }
            ?? (NSHomeDirectory() as NSString).appendingPathComponent("Desktop/veil-diagnose-\(formatter.string(from: Date())).txt")
        // The app's working directory is /, so hand it an absolute path.
        if !path.hasPrefix("/") {
            path = (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(path)
        }
        final class Box: @unchecked Sendable { var done = false; var error = "" }
        let result = Box()
        let wanted = path
        let observer = DistributedNotificationCenter.default().addObserver(
            forName: Shared.Note.diagnoseDone, object: nil, queue: .main) { note in
            guard note.userInfo?["path"] as? String == wanted else { return }
            result.error = note.userInfo?["error"] as? String ?? ""
            result.done = true
        }
        defer { DistributedNotificationCenter.default().removeObserver(observer) }
        Shared.post(Shared.Note.diagnoseRequest, ["path": path])
        let deadline = Date().addingTimeInterval(15)
        while !result.done && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        guard result.done else { throw UsageError(message: "Veil didn't answer. Check  veil doctor") }
        guard result.error.isEmpty else { throw UsageError(message: result.error) }
        print("✓ Saved Slack's window structure (no message text) to \(path)")
        return 0
    }

    // MARK: - Lifecycle

    private static func update() -> Int32 {
        if let latest = latestVersion(), !isNewer(latest, than: version) {
            print("Veil \(version) is up to date (latest release: \(latest)).")
            return 0
        }
        print("Updating Veil…")
        // Replace this process with the installer, so nothing named Veil is
        // left running while the installer quits and replaces the app.
        let script = "set -o pipefail; curl -fsSL \(installURL) | bash -s -- --update"
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("bash"), strdup("-c"), strdup(script), nil]
        execv("/bin/bash", argv)
        printError("Couldn't start the installer: \(String(cString: strerror(errno)))")
        return 1
    }

    @MainActor
    private static func uninstall(_ args: [String]) throws -> Int32 {
        let deleteKeys = args.contains("--delete-keys")
        let app = try installedAppPath()
        if !args.contains("--yes") {
            let what = deleteKeys ? "Veil, its settings and ALL your keys" : "Veil and its settings (your keys stay in the Keychain)"
            guard confirm("Remove \(what)? [y/N] ") else { print("Cancelled."); return 1 }
        }
        stop(quiet: true)
        try? Autostart.set(false)
        if deleteKeys {
            let store = KeyStore(keyring: Keyring(), loadKeys: false)
            for entry in store.keys { KeyVault.delete(keyID: entry.keyID) }
        }
        if deleteKeys {
            UserDefaults.standard.removePersistentDomain(forName: Shared.bundleID)
        } else {
            // Keep the key list with the keys, so a reinstall picks them up.
            for name in UserDefaults.standard.dictionaryRepresentation().keys
            where name.hasPrefix("config.") || name.hasPrefix("state.") || name.hasPrefix("status.") {
                UserDefaults.standard.removeObject(forKey: name)
            }
        }
        UserDefaults.standard.synchronize()
        for dir in ["/usr/local/bin", "/opt/homebrew/bin", NSHomeDirectory() + "/.local/bin"] {
            let path = dir + "/veil"
            if let script = try? String(contentsOfFile: path, encoding: .utf8), script.contains("Veil.app") {
                try? FileManager.default.removeItem(atPath: path)
            }
        }
        try? FileManager.default.removeItem(atPath: app)
        print("✓ Veil is uninstalled.\(deleteKeys ? "" : " Your keys are kept for a reinstall; to delete them use  veil uninstall --delete-keys")")
        return 0
    }

    // MARK: - Helpers

    /// The newest released version (the latest GitHub Release's VERSION file), or nil offline.
    private static func latestVersion() -> String? {
        guard let url = URL(string: "https://github.com/\(repo)/releases/latest/download/VERSION"),
              let data = try? Data(contentsOf: url) else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Compares dotted versions numerically ("0.10.0" is newer than "0.9.1").
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    private static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    private static let help = """
    veil: encrypted Slack messages for macOS

    Keys
      veil create <name>              make a new key and print the lines to send teammates
      veil join [<code>] [--as <name>]  add a key from an invite code (asked for, hidden, if omitted)
      veil invite <name> [--raw]      print the lines to send a teammate again (or just the code)
      veil list                       list your keys
      veil rename <name> <new name>   rename a key in your list
      veil remove <name>              delete a key from this Mac

    Settings
      veil config                     show all settings
      veil config set <name> <value>  e.g.  veil config set compose-hotkey cmd+shift+e
      veil config reset [<name>]      back to the default

    App
      veil start | stop | restart     run or quit the background app
      veil pause | resume             stop or restart decrypting on screen
      veil status                     quick overview
      veil doctor                     check everything and say how to fix problems
      veil permissions [--wait]       open the Accessibility settings page
      veil diagnose [<file>]          save Slack's window structure (no message text)
      veil update                     install the latest version
      veil uninstall [--delete-keys]  remove Veil

    Default shortcuts: ⌥⌘E write a secure message · ⌥⌘O hold to see the original
    text · ⌥⌘P pause.
    """

    private static func parse(_ args: [String], valueOptions: Set<String>, flags: Set<String> = []) throws -> ([String], [String: String]) {
        var positional: [String] = []
        var options: [String: String] = [:]
        var iterator = args.makeIterator()
        while let arg = iterator.next() {
            if valueOptions.contains(arg) {
                guard let value = iterator.next() else { throw UsageError(message: "\(arg) needs a value") }
                options[arg] = value
            } else if flags.contains(arg) {
                options[arg] = "1"
            } else if arg.hasPrefix("--") {
                throw UsageError(message: "Unknown option \(arg)")
            } else {
                positional.append(arg)
            }
        }
        return (positional, options)
    }

    /// A secret from the argument, from piped input, or typed at a hidden
    /// prompt. Hidden so it stays off the screen; prefer it to an argument,
    /// which would be saved in shell history.
    private static func readSecret(_ argument: String?, prompt: String) throws -> String {
        if let argument, argument != "-" { return argument }
        if isatty(STDIN_FILENO) == 0 {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        FileHandle.standardError.write(Data(prompt.utf8))
        var old = termios()
        tcgetattr(STDIN_FILENO, &old)
        cliSavedTerminal = old
        signal(SIGINT, cliRestoreTerminalAndExit)
        var hidden = old
        hidden.c_lflag &= ~tcflag_t(ECHO)
        tcsetattr(STDIN_FILENO, TCSANOW, &hidden)
        defer {
            tcsetattr(STDIN_FILENO, TCSANOW, &old)
            FileHandle.standardError.write(Data("\n".utf8))
        }
        let value = (readLine(strippingNewline: true) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw UsageError(message: "Nothing entered.") }
        return value
    }

    private static func confirm(_ question: String) -> Bool {
        FileHandle.standardError.write(Data(question.utf8))
        let answer = (readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        return answer == "y" || answer == "yes"
    }

    private static func hintIfNotRunning() {
        if !isRunning { print("Veil isn't running. Start it with:  veil start") }
    }

    private static func printError(_ message: String) {
        FileHandle.standardError.write(Data("veil: \(message)\n".utf8))
    }
}

/// Terminal settings before the hidden prompt, restored if Ctrl-C is pressed
/// there (a `defer` doesn't run on a signal).
nonisolated(unsafe) private var cliSavedTerminal = termios()

private func cliRestoreTerminalAndExit(_ signal: Int32) {
    tcsetattr(STDIN_FILENO, TCSANOW, &cliSavedTerminal)
    _exit(130)
}

/// Start at login through a LaunchAgent that opens the app (so macOS treats
/// it as Veil.app, with its own Accessibility permission).
enum Autostart {
    static let label = "app.veil.mac"
    static var plistPath: String {
        (NSHomeDirectory() as NSString).appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    static var isEnabled: Bool { FileManager.default.fileExists(atPath: plistPath) }

    static func set(_ enabled: Bool) throws {
        if enabled {
            let app = try CLI.installedAppPath()
            let plist: [String: Any] = [
                "Label": label,
                "ProgramArguments": ["/usr/bin/open", "-g", app],
                "RunAtLoad": true,
                "LimitLoadToSessionType": "Aqua",
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try FileManager.default.createDirectory(atPath: (plistPath as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: plistPath))
        } else if isEnabled {
            let launchctl = Process()
            launchctl.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            launchctl.arguments = ["bootout", "gui/\(getuid())/\(label)"]
            launchctl.standardError = FileHandle.nullDevice
            try? launchctl.run()
            launchctl.waitUntilExit()
            try FileManager.default.removeItem(atPath: plistPath)
        }
    }
}
