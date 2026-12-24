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
        if let ref { UnregisterEventHotKey(ref) }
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
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let which = hk.id
            Task { @MainActor in which == 2 ? Hotkey.shared.tabAction?() : Hotkey.shared.action?() }
            return noErr
        }, 1, &spec, nil, nil)
        handlerInstalled = true
    }
}
