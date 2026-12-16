import Carbon
import Foundation
import VeilCore

/// System-wide keyboard shortcuts through Carbon's RegisterEventHotKey. It
/// needs no extra permission and works while any app is in front. Reports
/// both press and release, so a shortcut can act while held.
@MainActor
final class HotKeys {
    static let shared = HotKeys()

    private struct Entry {
        let ref: EventHotKeyRef
        let onPress: () -> Void
        let onRelease: (() -> Void)?
    }

    private var entries: [UInt32: Entry] = [:]
    private var nextID: UInt32 = 1
    private var installed = false

    enum RegisterError: Error, CustomStringConvertible {
        case taken(OSStatus)
        var description: String {
            switch self {
            case .taken(let status):
                status == OSStatus(eventHotKeyExistsErr)
                    ? "another app already uses this shortcut"
                    : "macOS refused this shortcut (error \(status))"
            }
        }
    }

    func register(_ hotkey: Hotkey, onPress: @escaping () -> Void, onRelease: (() -> Void)? = nil) throws {
        installIfNeeded()
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x5645_494C) /* 'VEIL' */, id: id)
        let status = RegisterEventHotKey(UInt32(hotkey.keyCode), UInt32(hotkey.modifiers.carbonFlags), hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { throw RegisterError.taken(status) }
        entries[id] = Entry(ref: ref, onPress: onPress, onRelease: onRelease)
    }

    func unregisterAll() {
        for entry in entries.values { UnregisterEventHotKey(entry.ref) }
        entries.removeAll()
    }

    fileprivate func fire(_ id: UInt32, pressed: Bool) {
        guard let entry = entries[id] else { return }
        if pressed { entry.onPress() } else { entry.onRelease?() }
    }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), hotKeyCallback, specs.count, &specs, nil, nil)
    }
}

private func hotKeyCallback(_ next: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
    guard status == noErr else { return status }
    let id = hotKeyID.id
    let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
    DispatchQueue.main.async {
        MainActor.assumeIsolated { HotKeys.shared.fire(id, pressed: pressed) }
    }
    return noErr
}
