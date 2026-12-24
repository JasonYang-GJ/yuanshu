import AppKit
import Carbon.HIToolbox

/// System-wide hotkey through Carbon's `RegisterEventHotKey`. Needs no extra permission and
/// swallows the keystroke, unlike an `NSEvent` global monitor.
@MainActor
final class GlobalHotKey {
    struct Shortcut {
        let keyCode: Int
        let modifiers: Int
        let displayName: String

        static let optionSpace = Shortcut(keyCode: kVK_Space, modifiers: optionKey, displayName: "⌥Space")
        static let optionShiftSpace = Shortcut(keyCode: kVK_Space, modifiers: optionKey | shiftKey, displayName: "⌥⇧Space")
        static let commandShiftSpace = Shortcut(keyCode: kVK_Space, modifiers: cmdKey | shiftKey, displayName: "⇧⌘Space")
    }

    /// The shortcut that was actually registered.
    let shortcut: Shortcut
    private let id: UInt32
    private let onPress: () -> Void
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    /// Registers the first available shortcut; returns nil when all of them are taken.
    /// `id` tells several hotkeys apart.
    init?(id number: UInt32, candidates: [Shortcut], onPress: @escaping () -> Void) {
        let id = EventHotKeyID(signature: OSType(0x5953_4855), id: number) // "YSHU"
        var reference: EventHotKeyRef?
        let registered = candidates.first { candidate in
            RegisterEventHotKey(
                UInt32(candidate.keyCode),
                UInt32(candidate.modifiers),
                id,
                GetApplicationEventTarget(),
                0,
                &reference
            ) == noErr
        }
        guard let registered else { return nil }
        self.shortcut = registered
        self.id = number
        self.onPress = onPress
        self.hotKeyRef = reference

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                var pressed = EventHotKeyID()
                guard let userData, GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed
                ) == noErr else { return OSStatus(eventNotHandledErr) }
                let number = pressed.id
                let address = UInt(bitPattern: userData)
                // Carbon delivers application events on the main thread.
                let isOurs = MainActor.assumeIsolated {
                    guard let pointer = UnsafeRawPointer(bitPattern: address) else { return false }
                    let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(pointer).takeUnretainedValue()
                    guard hotKey.id == number else { return false }
                    hotKey.onPress()
                    return true
                }
                return isOurs ? noErr : OSStatus(eventNotHandledErr)
            },
            1,
            &spec,
            Unmanaged.passUnretained(self).toOpaque(),
            &handlerRef
        )
    }

    /// Must be called before releasing the object: the handler holds an unretained pointer to it.
    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
        hotKeyRef = nil
        handlerRef = nil
    }
}
