import AppKit
import VeilCore

enum OverlayTheme: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "Match macOS"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

enum SettingsTab: Hashable {
    case channels, general
}

/// App-wide state shown in Settings and the menu bar.
@MainActor
final class AppModel: ObservableObject {
    @Published var accessibilityGranted = false
    @Published var paused = false
    @Published var settingsTab: SettingsTab = .channels
    @Published var overlayTheme: OverlayTheme {
        didSet { UserDefaults.standard.set(overlayTheme.rawValue, forKey: "overlayTheme") }
    }

    // A coarse summary of the latest snapshot. Only republished on change, so
    // the 30 Hz monitor does not churn SwiftUI.
    @Published private(set) var slackRunning = false
    @Published private(set) var slackLocation: SlackLocation?
    @Published private(set) var visibleMessages = 0

    init() {
        overlayTheme = OverlayTheme(rawValue: UserDefaults.standard.string(forKey: "overlayTheme") ?? "") ?? .system
    }

    func update(from snapshot: SlackSnapshot) {
        if slackRunning != snapshot.slackRunning { slackRunning = snapshot.slackRunning }
        if slackLocation != snapshot.location { slackLocation = snapshot.location }
        if visibleMessages != snapshot.cards.count { visibleMessages = snapshot.cards.count }
    }
}
