import Carbon.HIToolbox

/// Shortcut presets the user can choose in Settings (all use Space).
enum ShortcutPreset: String, CaseIterable, Identifiable {
    case controlSpace = "⌃Space", optionSpace = "⌥Space", commandShiftSpace = "⇧⌘Space", controlOptionSpace = "⌃⌥Space"
    var id: String { rawValue }
    var modifiers: UInt32 {
        switch self {
        case .controlSpace: UInt32(controlKey)
        case .optionSpace: UInt32(optionKey)
        case .commandShiftSpace: UInt32(cmdKey | shiftKey)
        case .controlOptionSpace: UInt32(controlKey | optionKey)
        }
    }

    /// macOS uses it for something of its own, so that the app may never hear of it.
    @MainActor var isTaken: Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let keys = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return isTaken(by: keys, keyboards: Self.keyboards)
    }
    func isTaken(by keys: [[String: Any]], keyboards: Int) -> Bool {
        if keyboards < 2, self == .controlSpace || self == .controlOptionSpace { return false }   // those go to the next keyboard
        return keys.contains {
            $0[kHISymbolicHotKeyEnabled] as? Bool == true && $0[kHISymbolicHotKeyCode] as? Int == kVK_Space && $0[kHISymbolicHotKeyModifiers] as? Int == Int(modifiers)
        }
    }

    /// Someone who writes Chinese has at least two.
    @MainActor private static var keyboards: Int {
        let wanted = [kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource as Any, kTISPropertyInputSourceIsSelectCapable: true] as CFDictionary
        return (TISCreateInputSourceList(wanted, false)?.takeRetainedValue() as? [TISInputSource])?.count ?? 0
    }

    @MainActor static var free: ShortcutPreset? { allCases.first { !$0.isTaken } }
}

/// Global hotkey via Carbon (works without Accessibility permission).
@MainActor
final class Hotkey {
    static let shared = Hotkey()
    private var ref: EventHotKeyRef?
    private var tabRef: EventHotKeyRef?
    private var handlerInstalled = false
    var action: (() -> Void)?
    var tabAction: (() -> Void)?

    func register(_ preset: ShortcutPreset) {
        installHandler()
        if let ref { UnregisterEventHotKey(ref); self.ref = nil }
        RegisterEventHotKey(UInt32(kVK_Space), preset.modifiers, Self.id(1), GetApplicationEventTarget(), 0, &ref)
    }

    /// Grabs plain Tab system-wide (swallowing it) only while a confirmation countdown is showing.
    func setTabCaptured(_ on: Bool) {
        installHandler()
        if on, tabRef == nil {
            RegisterEventHotKey(UInt32(kVK_Tab), 0, Self.id(2), GetApplicationEventTarget(), 0, &tabRef)
        } else if !on, let tabRef {
            UnregisterEventHotKey(tabRef)
            self.tabRef = nil
        }
    }

    private static func id(_ n: UInt32) -> EventHotKeyID { EventHotKeyID(signature: OSType(0x4646_4C4C), id: n) }   // "FFLL"

    private func installHandler() {
        guard !handlerInstalled else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk) == noErr,
                  hk.signature == 0x4646_4C4C, hk.id == 1 || hk.id == 2 else { return OSStatus(eventNotHandledErr) }
            let which = hk.id
            Task { @MainActor in which == 2 ? Hotkey.shared.tabAction?() : Hotkey.shared.action?() }
            return noErr
        }, 1, &spec, nil, nil)
        handlerInstalled = status == noErr
    }
}
