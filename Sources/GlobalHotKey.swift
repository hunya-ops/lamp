import Carbon

enum Shortcut: String, CaseIterable, Sendable {
    case optionSpace
    case optionShiftSpace
    case commandSpace
    case controlSpace
    case optionCommandSpace

    init?(legacyRawValue: Int) {
        switch legacyRawValue {
        case 0: self = .optionSpace
        case 1: self = .optionShiftSpace
        case 2: self = .commandSpace
        default: return nil
        }
    }

    var label: String {
        switch self {
        case .optionSpace: "⌥ 空格"
        case .optionShiftSpace: "⌥⇧ 空格"
        case .commandSpace: "⌘ 空格"
        case .controlSpace: "⌃ 空格"
        case .optionCommandSpace: "⌥⌘ 空格"
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .optionSpace: UInt32(optionKey)
        case .optionShiftSpace: UInt32(optionKey | shiftKey)
        case .commandSpace: UInt32(cmdKey)
        case .controlSpace: UInt32(controlKey)
        case .optionCommandSpace: UInt32(optionKey | cmdKey)
        }
    }

    var hotKeyID: UInt32 {
        switch self {
        case .optionSpace: 1
        case .optionShiftSpace: 2
        case .commandSpace: 3
        case .controlSpace: 4
        case .optionCommandSpace: 5
        }
    }
}

@MainActor
final class GlobalHotKey {
    private static let signature: OSType = 0x4C414D50 // 'LAMP'
    private let onPress: () -> Void
    private nonisolated(unsafe) var eventHandler: EventHandlerRef?
    private nonisolated(unsafe) var registration: EventHotKeyRef?
    private(set) var current: Shortcut?

    init(onPress: @escaping () -> Void) {
        self.onPress = onPress
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &id
            )
            guard status == noErr else { return status }
            return MainActor.assumeIsolated {
                let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
                guard id.signature == GlobalHotKey.signature,
                      id.id == hotKey.current?.hotKeyID else { return OSStatus(eventNotHandledErr) }
                hotKey.onPress()
                return noErr
            }
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        if status != noErr { eventHandler = nil }
    }

    deinit {
        if let registration { UnregisterEventHotKey(registration) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    func register(_ shortcut: Shortcut) -> Bool {
        guard eventHandler != nil else { return false }
        if current == shortcut { return true }
        let identifier = EventHotKeyID(signature: Self.signature, id: shortcut.hotKeyID)
        var next: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(kVK_Space),
            shortcut.modifiers,
            identifier,
            GetApplicationEventTarget(),
            0,
            &next
        )
        guard status == noErr, let next else { return false }
        if let registration { UnregisterEventHotKey(registration) }
        registration = next
        current = shortcut
        return true
    }

    @discardableResult
    func registerBestAvailable(preferred: Shortcut) -> Shortcut? {
        for candidate in [preferred] + Shortcut.allCases.filter({ $0 != preferred }) {
            if register(candidate) {
                return candidate
            }
        }
        return nil
    }

    func uninstall() {
        if let registration { UnregisterEventHotKey(registration) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
        registration = nil
        eventHandler = nil
        current = nil
    }
}
