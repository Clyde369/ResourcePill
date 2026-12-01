import Carbon.HIToolbox

/// One system-wide shortcut. Carbon's, because it needs no Accessibility permission.
@MainActor final class HotKey {
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    /// nil when another app already has it.
    init?(code: Int = kVK_ANSI_N, modifiers: Int = controlKey | optionKey, action: @escaping () -> Void) {
        self.action = action
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
            MainActor.assumeIsolated { Unmanaged<HotKey>.fromOpaque(me!).takeUnretainedValue().action() }
            return noErr
        }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let id = EventHotKeyID(signature: 0x5250_4C4C, id: 1) // "RPLL"
        guard RegisterEventHotKey(UInt32(code), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &key) == noErr else {
            stop()
            return nil
        }
    }

    func stop() {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        (key, handler) = (nil, nil)
    }
}
