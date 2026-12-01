import Carbon

enum Shortcut: Int, CaseIterable {
    case optionSpace, optionShiftSpace, commandSpace

    var label: String {
        switch self {
        case .optionSpace: "⌥ 空格"
        case .optionShiftSpace: "⌥⇧ 空格"
        case .commandSpace: "⌘ 空格"
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .optionSpace: UInt32(optionKey)
        case .optionShiftSpace: UInt32(optionKey | shiftKey)
        case .commandSpace: UInt32(cmdKey)
        }
    }
}

@MainActor
final class GlobalHotKey {
    private static let signature: OSType = 0x46535243
    private let onPress: () -> Void
    private var eventHandler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private(set) var current: Shortcut?

    init(onPress: @escaping () -> Void) {
        self.onPress = onPress
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr else { return status }
            return MainActor.assumeIsolated {
                let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
                guard id.signature == GlobalHotKey.signature,
                      id.id == hotKey.current.map({ UInt32($0.rawValue) + 1 }) else { return OSStatus(eventNotHandledErr) }
                hotKey.onPress()
                return noErr
            }
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        if status != noErr { eventHandler = nil }
    }

    func register(_ shortcut: Shortcut) -> Bool {
        guard eventHandler != nil else { return false }
        if current == shortcut { return true }
        let identifier = EventHotKeyID(signature: Self.signature, id: UInt32(shortcut.rawValue) + 1)
        var next: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(kVK_Space), shortcut.modifiers, identifier,
                                         GetApplicationEventTarget(), 0, &next)
        guard status == noErr, let next else { return false }
        if let registration { UnregisterEventHotKey(registration) }
        registration = next
        current = shortcut
        return true
    }

    func uninstall() {
        if let registration { UnregisterEventHotKey(registration) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
        registration = nil
        eventHandler = nil
        current = nil
    }
}
