import Carbon
import Foundation

enum ModifierKey: String, CaseIterable, Codable, Hashable, Sendable {
    case control
    case option
    case shift
    case command

    var symbol: String {
        switch self {
        case .control: "⌃"
        case .option: "⌥"
        case .shift: "⇧"
        case .command: "⌘"
        }
    }

    var modifierFlag: ShortcutModifiers {
        switch self {
        case .control: .control
        case .option: .option
        case .shift: .shift
        case .command: .command
        }
    }
}

struct ShortcutModifiers: OptionSet, Codable, Hashable, Sendable {
    let rawValue: UInt32

    static let control = ShortcutModifiers(rawValue: 1 << 0)
    static let option = ShortcutModifiers(rawValue: 1 << 1)
    static let shift = ShortcutModifiers(rawValue: 1 << 2)
    static let command = ShortcutModifiers(rawValue: 1 << 3)

    static let primaryNonShift: ShortcutModifiers = [.control, .option, .command]

    var symbolList: [String] {
        var result: [String] = []
        if contains(.control) { result.append(ModifierKey.control.symbol) }
        if contains(.option) { result.append(ModifierKey.option.symbol) }
        if contains(.shift) { result.append(ModifierKey.shift.symbol) }
        if contains(.command) { result.append(ModifierKey.command.symbol) }
        return result
    }

    var symbolPrefix: String {
        symbolList.joined()
    }

    var singleModifierKey: ModifierKey? {
        switch self {
        case .control: .control
        case .option: .option
        case .shift: .shift
        case .command: .command
        default: nil
        }
    }

    var carbonFlags: UInt32 {
        var flags: UInt32 = 0
        if contains(.control) { flags |= UInt32(controlKey) }
        if contains(.option) { flags |= UInt32(optionKey) }
        if contains(.shift) { flags |= UInt32(shiftKey) }
        if contains(.command) { flags |= UInt32(cmdKey) }
        return flags
    }
}

enum Shortcut: Codable, Hashable, Sendable {
    case combo(keyCode: UInt16, modifiers: ShortcutModifiers)
    case doubleTap(ModifierKey)

    static let defaultsKey = "customShortcut"
    static let legacyPresetDefaultsKey = "shortcutKey"
    static let legacyIntDefaultsKey = "shortcut"

    static let optionSpace = Shortcut.combo(keyCode: UInt16(kVK_Space), modifiers: .option)
    static let optionShiftSpace = Shortcut.combo(keyCode: UInt16(kVK_Space), modifiers: [.option, .shift])
    static let commandSpace = Shortcut.combo(keyCode: UInt16(kVK_Space), modifiers: .command)
    static let controlSpace = Shortcut.combo(keyCode: UInt16(kVK_Space), modifiers: .control)
    static let optionCommandSpace = Shortcut.combo(keyCode: UInt16(kVK_Space), modifiers: [.option, .command])

    static let `default`: Shortcut = .optionSpace
    static let fallbackPresets: [Shortcut] = [
        .optionSpace,
        .optionShiftSpace,
        .controlSpace,
        .optionCommandSpace,
        .commandSpace,
    ]

    static let modifierKeyCodes: Set<UInt16> = [
        UInt16(kVK_Command),
        UInt16(kVK_RightCommand),
        UInt16(kVK_Shift),
        UInt16(kVK_RightShift),
        UInt16(kVK_Option),
        UInt16(kVK_RightOption),
        UInt16(kVK_Control),
        UInt16(kVK_RightControl),
        UInt16(kVK_CapsLock),
        UInt16(kVK_Function),
    ]

    static let functionKeyCodes: Set<UInt16> = [
        UInt16(kVK_F1), UInt16(kVK_F2), UInt16(kVK_F3), UInt16(kVK_F4),
        UInt16(kVK_F5), UInt16(kVK_F6), UInt16(kVK_F7), UInt16(kVK_F8),
        UInt16(kVK_F9), UInt16(kVK_F10), UInt16(kVK_F11), UInt16(kVK_F12),
        UInt16(kVK_F13), UInt16(kVK_F14), UInt16(kVK_F15), UInt16(kVK_F16),
        UInt16(kVK_F17), UInt16(kVK_F18), UInt16(kVK_F19), UInt16(kVK_F20),
    ]

    init?(legacyPresetKey: String) {
        switch legacyPresetKey {
        case "optionSpace": self = .optionSpace
        case "optionShiftSpace": self = .optionShiftSpace
        case "commandSpace": self = .commandSpace
        case "controlSpace": self = .controlSpace
        case "optionCommandSpace": self = .optionCommandSpace
        default: return nil
        }
    }

    init?(legacyRawValue: Int) {
        switch legacyRawValue {
        case 0: self = .optionSpace
        case 1: self = .optionShiftSpace
        case 2: self = .commandSpace
        default: return nil
        }
    }

    var isValid: Bool {
        switch self {
        case .combo(let keyCode, let modifiers):
            Self.isValidCombo(keyCode: keyCode, modifiers: modifiers)
        case .doubleTap:
            true
        }
    }

    var label: String {
        switch self {
        case .doubleTap(let key):
            return "双击 \(key.symbol)"
        case .combo(let keyCode, let modifiers):
            let prefix = modifiers.symbolPrefix
            let key = Self.keyLabel(for: keyCode)
            return prefix.isEmpty ? key : "\(prefix) \(key)"
        }
    }

    var keycapTokens: [String] {
        switch self {
        case .doubleTap(let key):
            [key.symbol]
        case .combo(let keyCode, let modifiers):
            modifiers.symbolList + [Self.keyLabel(for: keyCode)]
        }
    }

    static func isValidCombo(keyCode: UInt16, modifiers: ShortcutModifiers) -> Bool {
        guard !modifierKeyCodes.contains(keyCode) else { return false }
        if functionKeyCodes.contains(keyCode) { return true }
        return !modifiers.intersection(.primaryNonShift).isEmpty
    }

    static func keyLabel(for keyCode: UInt16) -> String {
        switch Int(keyCode) {
        case kVK_Space: "空格"
        case kVK_Return: "↩"
        case kVK_ANSI_KeypadEnter: "⌤"
        case kVK_Tab: "⇥"
        case kVK_Delete: "⌫"
        case kVK_ForwardDelete: "⌦"
        case kVK_Escape: "⎋"
        case kVK_ANSI_KeypadClear: "⌧"
        case kVK_LeftArrow: "←"
        case kVK_RightArrow: "→"
        case kVK_DownArrow: "↓"
        case kVK_UpArrow: "↑"
        case kVK_Home: "↖"
        case kVK_End: "↘"
        case kVK_PageUp: "⇞"
        case kVK_PageDown: "⇟"
        case kVK_F1: "F1"
        case kVK_F2: "F2"
        case kVK_F3: "F3"
        case kVK_F4: "F4"
        case kVK_F5: "F5"
        case kVK_F6: "F6"
        case kVK_F7: "F7"
        case kVK_F8: "F8"
        case kVK_F9: "F9"
        case kVK_F10: "F10"
        case kVK_F11: "F11"
        case kVK_F12: "F12"
        case kVK_F13: "F13"
        case kVK_F14: "F14"
        case kVK_F15: "F15"
        case kVK_F16: "F16"
        case kVK_F17: "F17"
        case kVK_F18: "F18"
        case kVK_F19: "F19"
        case kVK_F20: "F20"
        case kVK_ANSI_A: "A"
        case kVK_ANSI_B: "B"
        case kVK_ANSI_C: "C"
        case kVK_ANSI_D: "D"
        case kVK_ANSI_E: "E"
        case kVK_ANSI_F: "F"
        case kVK_ANSI_G: "G"
        case kVK_ANSI_H: "H"
        case kVK_ANSI_I: "I"
        case kVK_ANSI_J: "J"
        case kVK_ANSI_K: "K"
        case kVK_ANSI_L: "L"
        case kVK_ANSI_M: "M"
        case kVK_ANSI_N: "N"
        case kVK_ANSI_O: "O"
        case kVK_ANSI_P: "P"
        case kVK_ANSI_Q: "Q"
        case kVK_ANSI_R: "R"
        case kVK_ANSI_S: "S"
        case kVK_ANSI_T: "T"
        case kVK_ANSI_U: "U"
        case kVK_ANSI_V: "V"
        case kVK_ANSI_W: "W"
        case kVK_ANSI_X: "X"
        case kVK_ANSI_Y: "Y"
        case kVK_ANSI_Z: "Z"
        case kVK_ANSI_0: "0"
        case kVK_ANSI_1: "1"
        case kVK_ANSI_2: "2"
        case kVK_ANSI_3: "3"
        case kVK_ANSI_4: "4"
        case kVK_ANSI_5: "5"
        case kVK_ANSI_6: "6"
        case kVK_ANSI_7: "7"
        case kVK_ANSI_8: "8"
        case kVK_ANSI_9: "9"
        case kVK_ANSI_Minus: "-"
        case kVK_ANSI_Equal: "="
        case kVK_ANSI_LeftBracket: "["
        case kVK_ANSI_RightBracket: "]"
        case kVK_ANSI_Backslash: "\\"
        case kVK_ANSI_Semicolon: ";"
        case kVK_ANSI_Quote: "'"
        case kVK_ANSI_Comma: ","
        case kVK_ANSI_Period: "."
        case kVK_ANSI_Slash: "/"
        case kVK_ANSI_Grave: "`"
        case kVK_ISO_Section: "§"
        case kVK_ANSI_Keypad0: "Num 0"
        case kVK_ANSI_Keypad1: "Num 1"
        case kVK_ANSI_Keypad2: "Num 2"
        case kVK_ANSI_Keypad3: "Num 3"
        case kVK_ANSI_Keypad4: "Num 4"
        case kVK_ANSI_Keypad5: "Num 5"
        case kVK_ANSI_Keypad6: "Num 6"
        case kVK_ANSI_Keypad7: "Num 7"
        case kVK_ANSI_Keypad8: "Num 8"
        case kVK_ANSI_Keypad9: "Num 9"
        case kVK_ANSI_KeypadDecimal: "Num ."
        case kVK_ANSI_KeypadMultiply: "Num *"
        case kVK_ANSI_KeypadPlus: "Num +"
        case kVK_ANSI_KeypadDivide: "Num /"
        case kVK_ANSI_KeypadMinus: "Num -"
        case kVK_ANSI_KeypadEquals: "Num ="
        default: "Key \(keyCode)"
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> Shortcut {
        if let data = defaults.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode(Shortcut.self, from: data),
           decoded.isValid {
            return decoded
        }
        if let storedKey = defaults.string(forKey: legacyPresetDefaultsKey),
           let parsed = Shortcut(legacyPresetKey: storedKey) {
            return parsed
        }
        if let legacyRaw = defaults.object(forKey: legacyIntDefaultsKey) as? Int,
           let legacy = Shortcut(legacyRawValue: legacyRaw) {
            return legacy
        }
        return .default
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

struct DoubleTapDetector: Sendable {
    private enum State: Sendable {
        case idle
        case firstDown(at: TimeInterval)
        case waitingSecondDown(firstUpAt: TimeInterval)
        case secondDown(at: TimeInterval)
        case tainted
    }

    let target: ModifierKey
    let maxHoldDuration: TimeInterval
    let maxTapGap: TimeInterval

    private var state: State = .idle
    private var lastFlags: ShortcutModifiers = []

    init(target: ModifierKey, maxHoldDuration: TimeInterval = 0.35, maxTapGap: TimeInterval = 0.35) {
        self.target = target
        self.maxHoldDuration = maxHoldDuration
        self.maxTapGap = maxTapGap
    }

    mutating func reset() {
        state = .idle
        lastFlags = []
    }

    mutating func handleInterrupt() {
        state = lastFlags.isEmpty ? .idle : .tainted
    }

    mutating func handleFlagsChanged(_ flags: ShortcutModifiers, at timestamp: TimeInterval) -> Bool {
        let targetFlag = target.modifierFlag
        let previousFlags = lastFlags
        lastFlags = flags

        if flags == previousFlags {
            state = flags.isEmpty ? .idle : .tainted
            return false
        }

        switch state {
        case .tainted:
            if flags.isEmpty {
                state = .idle
            }
            return false

        case .idle:
            if previousFlags.isEmpty && flags == targetFlag {
                state = .firstDown(at: timestamp)
            } else if !flags.isEmpty {
                state = .tainted
            }
            return false

        case .firstDown(let downAt):
            if flags.isEmpty {
                let held = timestamp - downAt
                if held >= 0 && held <= maxHoldDuration {
                    state = .waitingSecondDown(firstUpAt: timestamp)
                } else {
                    state = .idle
                }
            } else {
                state = .tainted
            }
            return false

        case .waitingSecondDown(let firstUpAt):
            if previousFlags.isEmpty && flags == targetFlag {
                let gap = timestamp - firstUpAt
                if gap >= 0 && gap <= maxTapGap {
                    state = .secondDown(at: timestamp)
                } else {
                    state = .firstDown(at: timestamp)
                }
            } else if !flags.isEmpty {
                state = .tainted
            } else {
                state = .idle
            }
            return false

        case .secondDown(let downAt):
            if flags.isEmpty {
                state = .idle
                let held = timestamp - downAt
                return held >= 0 && held <= maxHoldDuration
            }
            state = .tainted
            return false
        }
    }
}

enum RecorderState: Equatable, Sendable {
    case idle
    case holdingModifiers(ShortcutModifiers)
    case waitingSecondTap(ModifierKey)
    case holdingSecondTap(ModifierKey)
}

enum RecorderOutcome: Equatable, Sendable {
    case stateChanged(RecorderState)
    case captured(Shortcut)
    case cancelled
    case invalid(String)
}

struct ShortcutRecorderEngine: Sendable {
    private enum TapPhase: Sendable {
        case none
        case firstDown(ModifierKey, at: TimeInterval)
        case waitingSecond(ModifierKey, firstUpAt: TimeInterval)
        case secondDown(ModifierKey, at: TimeInterval)
    }

    let maxHoldDuration: TimeInterval
    let maxTapGap: TimeInterval

    private(set) var state: RecorderState = .idle
    private var lastFlags: ShortcutModifiers = []
    private var tainted: Bool = false
    private var tapPhase: TapPhase = .none

    init(maxHoldDuration: TimeInterval = 0.45, maxTapGap: TimeInterval = 0.60) {
        self.maxHoldDuration = maxHoldDuration
        self.maxTapGap = maxTapGap
    }

    mutating func reset(initialFlags: ShortcutModifiers = []) {
        tapPhase = .none
        lastFlags = initialFlags
        tainted = !initialFlags.isEmpty
        state = initialFlags.isEmpty ? .idle : .holdingModifiers(initialFlags)
    }

    mutating func handleTimeout(at timestamp: TimeInterval) -> RecorderState {
        if case .waitingSecond(_, let firstUpAt) = tapPhase, timestamp - firstUpAt >= maxTapGap {
            tapPhase = .none
            state = .idle
        }
        return state
    }

    mutating func handleInterrupt() {
        tapPhase = .none
        tainted = !lastFlags.isEmpty
        state = lastFlags.isEmpty ? .idle : .holdingModifiers(lastFlags)
    }

    mutating func handleKeyDown(keyCode: UInt16, modifiers: ShortcutModifiers, isRepeat: Bool) -> RecorderOutcome? {
        guard !isRepeat, !Shortcut.modifierKeyCodes.contains(keyCode) else { return nil }
        if keyCode == UInt16(kVK_Escape) && modifiers.isEmpty {
            reset()
            return .cancelled
        }

        let combo = Shortcut.combo(keyCode: keyCode, modifiers: modifiers)
        if combo.isValid {
            reset()
            return .captured(combo)
        }

        tapPhase = .none
        lastFlags = modifiers
        tainted = !modifiers.isEmpty
        state = modifiers.isEmpty ? .idle : .holdingModifiers(modifiers)
        return .invalid("请搭配 ⌘ / ⌥ / ⌃，或双击修饰键")
    }

    mutating func handleFlagsChanged(_ flags: ShortcutModifiers, at timestamp: TimeInterval) -> RecorderOutcome {
        let previousFlags = lastFlags
        lastFlags = flags

        if flags == previousFlags {
            tapPhase = .none
            tainted = !flags.isEmpty
            state = flags.isEmpty ? .idle : .holdingModifiers(flags)
            return .stateChanged(state)
        }

        if flags.isEmpty {
            if tainted {
                tainted = false
                tapPhase = .none
                state = .idle
                return .stateChanged(.idle)
            }

            switch tapPhase {
            case .firstDown(let key, let downAt):
                let held = timestamp - downAt
                if held >= 0 && held <= maxHoldDuration {
                    tapPhase = .waitingSecond(key, firstUpAt: timestamp)
                    state = .waitingSecondTap(key)
                } else {
                    tapPhase = .none
                    state = .idle
                }
                return .stateChanged(state)

            case .secondDown(let key, let downAt):
                tapPhase = .none
                state = .idle
                let held = timestamp - downAt
                if held >= 0 && held <= maxHoldDuration {
                    return .captured(.doubleTap(key))
                }
                return .stateChanged(.idle)

            case .none, .waitingSecond:
                tapPhase = .none
                state = .idle
                return .stateChanged(.idle)
            }
        }

        if previousFlags.isEmpty, let singleKey = flags.singleModifierKey, !tainted {
            if case .waitingSecond(let pendingKey, let firstUpAt) = tapPhase {
                let gap = timestamp - firstUpAt
                if pendingKey == singleKey && gap >= 0 && gap <= maxTapGap {
                    tapPhase = .secondDown(singleKey, at: timestamp)
                    state = .holdingSecondTap(singleKey)
                    return .stateChanged(state)
                }
            }
            tapPhase = .firstDown(singleKey, at: timestamp)
            state = .holdingModifiers(flags)
            return .stateChanged(state)
        }

        tapPhase = .none
        tainted = true
        state = .holdingModifiers(flags)
        return .stateChanged(state)
    }
}
