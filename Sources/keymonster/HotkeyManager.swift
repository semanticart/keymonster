import Carbon.HIToolbox
import Foundation
import os.log

private let log = Logger(subsystem: "keymonster", category: "hotkeys")

private let hotkeySignature: OSType = 0x434C5047 /* CLPG */

// Module-level globals so the C callback can reach them without captures. Keyed
// by the hotkey id we assign at registration time, so a single handler can fan
// out to many distinct shortcuts.
nonisolated(unsafe) private var _hotkeyCallbacks: [UInt32: () -> Void] = [:]
nonisolated(unsafe) private var _eventHandlerRef: EventHandlerRef?

private func carbonHotKeyHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    var hotkeyID = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
        nil, MemoryLayout<EventHotKeyID>.size, nil, &hotkeyID
    )
    guard status == noErr else { return status }
    guard hotkeyID.signature == hotkeySignature, let callback = _hotkeyCallbacks[hotkeyID.id] else {
        return OSStatus(eventNotHandledErr)
    }
    DispatchQueue.main.async { callback() }
    return noErr
}

/// A single global shortcut and the action to run when it fires.
struct HotkeyBinding {
    let shortcut: Shortcut
    let action: () -> Void
}

@MainActor
final class HotkeyManager {
    nonisolated(unsafe) private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var nextID: UInt32 = 1

    deinit {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        _hotkeyCallbacks.removeAll()
    }

    /// Replace every registered hotkey with `bindings`. Re-registering wholesale
    /// keeps the callback table in sync with settings without per-entry bookkeeping.
    /// Returns any shortcuts Carbon failed to register.
    @discardableResult
    func register(_ bindings: [HotkeyBinding]) -> Set<Shortcut> {
        unregisterAll()
        installHandlerIfNeeded()

        var failed: Set<Shortcut> = []
        for binding in bindings {
            let id = nextID
            nextID += 1
            _hotkeyCallbacks[id] = binding.action
            let hotkeyID = EventHotKeyID(signature: hotkeySignature, id: id)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                binding.shortcut.keyCode, binding.shortcut.carbonModifiers,
                hotkeyID, GetApplicationEventTarget(), 0, &ref
            )
            if status == noErr, let ref {
                hotKeyRefs[id] = ref
            } else {
                _hotkeyCallbacks.removeValue(forKey: id)
                failed.insert(binding.shortcut)
                log.warning(
                    "failed to register hotkey \(binding.shortcut.displayString, privacy: .public) (status \(status))"
                )
            }
        }
        return failed
    }

    func unregisterAll() {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        _hotkeyCallbacks.removeAll()
    }

    private func installHandlerIfNeeded() {
        guard _eventHandlerRef == nil else { return }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(), carbonHotKeyHandler,
            1, &spec, nil, &_eventHandlerRef
        )
    }
}
