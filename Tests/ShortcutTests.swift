import Carbon
import Foundation

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) throws {
    guard condition() else {
        throw TestFailure(description: "Line \(line): \(message)")
    }
}

@main
enum ShortcutTests {
    static func main() {
        do {
            try testCodableAndLegacyMigration()
            try testComboValidation()
            try testLabels()
            try testDoubleTapDetector()
            try testShortcutRecorderEngine()
            print("All ShortcutTests passed.")
        } catch {
            fputs("ShortcutTests failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func testCodableAndLegacyMigration() throws {
        let samples: [Shortcut] = [
            .optionSpace,
            .combo(keyCode: UInt16(kVK_ANSI_K), modifiers: [.control, .shift]),
            .combo(keyCode: UInt16(kVK_F5), modifiers: []),
            .doubleTap(.control),
            .doubleTap(.option),
            .doubleTap(.shift),
            .doubleTap(.command),
        ]

        for sample in samples {
            let data = try JSONEncoder().encode(sample)
            let decoded = try JSONDecoder().decode(Shortcut.self, from: data)
            try expect(decoded == sample, "Codable round-trip failed for \(sample)")
        }

        let presetPairs: [(String, Shortcut)] = [
            ("optionSpace", .optionSpace),
            ("optionShiftSpace", .optionShiftSpace),
            ("commandSpace", .commandSpace),
            ("controlSpace", .controlSpace),
            ("optionCommandSpace", .optionCommandSpace),
        ]
        for (raw, expected) in presetPairs {
            try expect(Shortcut(legacyPresetKey: raw) == expected, "Expected legacyPresetKey '\(raw)' to map")
        }
        try expect(Shortcut(legacyPresetKey: "unknown") == nil, "Unknown legacyPresetKey should return nil")

        try expect(Shortcut(legacyRawValue: 0) == .optionSpace, "Legacy int 0 should map to optionSpace")
        try expect(Shortcut(legacyRawValue: 1) == .optionShiftSpace, "Legacy int 1 should map to optionShiftSpace")
        try expect(Shortcut(legacyRawValue: 2) == .commandSpace, "Legacy int 2 should map to commandSpace")
        try expect(Shortcut(legacyRawValue: 3) == nil, "Legacy int 3 should return nil")

        let suiteName = "local.lamp.tests.shortcut.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestFailure(description: "Unable to create isolated UserDefaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        try expect(Shortcut.load(from: defaults) == .default, "Empty UserDefaults should load default shortcut")

        defaults.set(1, forKey: Shortcut.legacyIntDefaultsKey)
        try expect(Shortcut.load(from: defaults) == .optionShiftSpace, "Should load legacy int shortcut")

        defaults.set("controlSpace", forKey: Shortcut.legacyPresetDefaultsKey)
        try expect(Shortcut.load(from: defaults) == .controlSpace, "Legacy preset string should override legacy int")

        let custom = Shortcut.doubleTap(.control)
        custom.save(to: defaults)
        try expect(Shortcut.load(from: defaults) == custom, "Saved custom shortcut should take precedence")

        let invalidCombo = Shortcut.combo(keyCode: UInt16(kVK_ANSI_A), modifiers: [])
        defaults.set(try JSONEncoder().encode(invalidCombo), forKey: Shortcut.defaultsKey)
        try expect(Shortcut.load(from: defaults) == .controlSpace, "Invalid persisted combo should be ignored")
    }

    private static func testComboValidation() throws {
        try expect(Shortcut.isValidCombo(keyCode: UInt16(kVK_Space), modifiers: .option), "⌥ Space should be valid")
        try expect(Shortcut.isValidCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: [.control, .shift]), "⌃⇧ K should be valid")
        try expect(Shortcut.isValidCombo(keyCode: UInt16(kVK_Return), modifiers: .command), "⌘ Return should be valid")
        try expect(Shortcut.isValidCombo(keyCode: UInt16(kVK_UpArrow), modifiers: .option), "⌥ UpArrow should be valid")

        try expect(Shortcut.isValidCombo(keyCode: UInt16(kVK_F1), modifiers: []), "Bare F1 should be valid")
        try expect(Shortcut.isValidCombo(keyCode: UInt16(kVK_F5), modifiers: []), "Bare F5 should be valid")
        try expect(Shortcut.isValidCombo(keyCode: UInt16(kVK_F20), modifiers: .shift), "⇧ F20 should be valid")
        try expect(Shortcut.isValidCombo(keyCode: UInt16(kVK_F12), modifiers: .control), "⌃ F12 should be valid")

        try expect(!Shortcut.isValidCombo(keyCode: UInt16(kVK_Space), modifiers: []), "Bare Space must be rejected")
        try expect(!Shortcut.isValidCombo(keyCode: UInt16(kVK_ANSI_A), modifiers: []), "Bare A must be rejected")
        try expect(!Shortcut.isValidCombo(keyCode: UInt16(kVK_Return), modifiers: []), "Bare Return must be rejected")
        try expect(!Shortcut.isValidCombo(keyCode: UInt16(kVK_Escape), modifiers: []), "Bare Escape must be rejected")

        try expect(!Shortcut.isValidCombo(keyCode: UInt16(kVK_ANSI_A), modifiers: .shift), "Shift-only A must be rejected")
        try expect(!Shortcut.isValidCombo(keyCode: UInt16(kVK_Space), modifiers: .shift), "Shift-only Space must be rejected")

        for modKey in Shortcut.modifierKeyCodes {
            try expect(!Shortcut.isValidCombo(keyCode: modKey, modifiers: .command), "Modifier keyCode \(modKey) must be rejected")
        }
    }

    private static func testLabels() throws {
        try expect(Shortcut.optionSpace.label == "⌥ 空格", "Unexpected optionSpace label: \(Shortcut.optionSpace.label)")
        try expect(Shortcut.optionShiftSpace.label == "⌥⇧ 空格", "Unexpected optionShiftSpace label")
        try expect(Shortcut.commandSpace.label == "⌘ 空格", "Unexpected commandSpace label")
        try expect(Shortcut.controlSpace.label == "⌃ 空格", "Unexpected controlSpace label")
        try expect(Shortcut.optionCommandSpace.label == "⌥⌘ 空格", "Unexpected optionCommandSpace label")

        let allMods = Shortcut.combo(
            keyCode: UInt16(kVK_ANSI_A),
            modifiers: [.command, .shift, .option, .control]
        )
        try expect(allMods.label == "⌃⌥⇧⌘ A", "Modifiers must render in ⌃⌥⇧⌘ order; got \(allMods.label)")
        try expect(Shortcut.combo(keyCode: UInt16(kVK_F5), modifiers: []).label == "F5", "Bare F5 label mismatch")
        try expect(Shortcut.combo(keyCode: UInt16(kVK_F5), modifiers: .shift).label == "⇧ F5", "⇧ F5 label mismatch")
        try expect(Shortcut.combo(keyCode: UInt16(kVK_UpArrow), modifiers: .command).label == "⌘ ↑", "⌘ ↑ label mismatch")
        try expect(Shortcut.combo(keyCode: UInt16(kVK_Return), modifiers: .option).label == "⌥ ↩", "⌥ ↩ label mismatch")

        try expect(Shortcut.doubleTap(.control).label == "双击 ⌃", "Double-tap Control label mismatch")
        try expect(Shortcut.doubleTap(.option).label == "双击 ⌥", "Double-tap Option label mismatch")
        try expect(Shortcut.doubleTap(.shift).label == "双击 ⇧", "Double-tap Shift label mismatch")
        try expect(Shortcut.doubleTap(.command).label == "双击 ⌘", "Double-tap Command label mismatch")

        try expect(ShortcutModifiers([.command, .control]).symbolList == ["⌃", "⌘"],
                   "symbolList must preserve ⌃⌥⇧⌘ order")
        try expect(ShortcutModifiers.option.symbolList == ["⌥"], "Single symbolList mismatch")
        try expect(Shortcut.optionSpace.keycapTokens == ["⌥", "空格"], "optionSpace keycapTokens mismatch")
        try expect(Shortcut.optionShiftSpace.keycapTokens == ["⌥", "⇧", "空格"], "optionShiftSpace keycapTokens mismatch")
        try expect(Shortcut.combo(keyCode: UInt16(kVK_F5), modifiers: []).keycapTokens == ["F5"],
                   "Bare F5 keycapTokens mismatch")
        try expect(Shortcut.doubleTap(.option).keycapTokens == ["⌥"], "doubleTap keycapTokens mismatch")
        try expect(allMods.keycapTokens == ["⌃", "⌥", "⇧", "⌘", "A"], "allMods keycapTokens mismatch")
    }

    private static func testDoubleTapDetector() throws {
        var detector = DoubleTapDetector(target: .control, maxHoldDuration: 0.35, maxTapGap: 0.35)

        // Clean double-tap triggers only on 2nd release.
        try expect(!detector.handleFlagsChanged([.control], at: 1.00), "1st down must not trigger")
        try expect(!detector.handleFlagsChanged([], at: 1.08), "1st up must not trigger")
        try expect(!detector.handleFlagsChanged([.control], at: 1.20), "2nd down must not trigger")
        try expect(detector.handleFlagsChanged([], at: 1.28), "2nd clean up must trigger")

        // Triple-tap fires only once; 4th tap completes next pair.
        try expect(!detector.handleFlagsChanged([.control], at: 1.38), "3rd down starts new cycle")
        try expect(!detector.handleFlagsChanged([], at: 1.45), "3rd up must not trigger")
        try expect(!detector.handleFlagsChanged([.control], at: 1.55), "4th down must not trigger")
        try expect(detector.handleFlagsChanged([], at: 1.62), "4th up completes second pair")

        // Hold too long on 1st tap rejected.
        detector.reset()
        try expect(!detector.handleFlagsChanged([.control], at: 2.00), "Long hold 1st down")
        try expect(!detector.handleFlagsChanged([], at: 2.50), "Long hold 1st up")
        try expect(!detector.handleFlagsChanged([.control], at: 2.60), "Following down starts fresh tap 1")
        try expect(!detector.handleFlagsChanged([], at: 2.68), "Following up should not trigger")

        // Hold too long on 2nd tap rejected.
        detector.reset()
        try expect(!detector.handleFlagsChanged([.control], at: 3.00), "1st down")
        try expect(!detector.handleFlagsChanged([], at: 3.08), "1st up")
        try expect(!detector.handleFlagsChanged([.control], at: 3.20), "2nd down")
        try expect(!detector.handleFlagsChanged([], at: 3.70), "Long hold 2nd up must not trigger")

        // Gap too long becomes fresh tap 1, then quick next tap triggers.
        detector.reset()
        try expect(!detector.handleFlagsChanged([.control], at: 4.00), "1st down")
        try expect(!detector.handleFlagsChanged([], at: 4.08), "1st up")
        try expect(!detector.handleFlagsChanged([.control], at: 4.60), "Late down becomes fresh tap 1")
        try expect(!detector.handleFlagsChanged([], at: 4.68), "Fresh tap 1 up")
        try expect(!detector.handleFlagsChanged([.control], at: 4.80), "Quick tap 2 down")
        try expect(detector.handleFlagsChanged([], at: 4.88), "Quick tap 2 up triggers")

        // Pressing ⌃C twice does not trigger.
        detector.reset()
        try expect(!detector.handleFlagsChanged([.control], at: 5.00), "⌃ down")
        detector.handleInterrupt()
        try expect(!detector.handleFlagsChanged([], at: 5.08), "⌃ up after C")
        try expect(!detector.handleFlagsChanged([.control], at: 5.18), "2nd ⌃ down")
        detector.handleInterrupt()
        try expect(!detector.handleFlagsChanged([], at: 5.26), "2nd ⌃ up after C must not trigger")

        // Clean tap 1 followed by ⌃C does not trigger.
        detector.reset()
        try expect(!detector.handleFlagsChanged([.control], at: 6.00), "1st ⌃ down")
        try expect(!detector.handleFlagsChanged([], at: 6.08), "1st ⌃ up")
        try expect(!detector.handleFlagsChanged([.control], at: 6.18), "2nd ⌃ down")
        detector.handleInterrupt()
        try expect(!detector.handleFlagsChanged([], at: 6.26), "2nd ⌃ up after C must not trigger")

        // Mouse/key interrupt while waiting between taps cancels double-tap.
        detector.reset()
        try expect(!detector.handleFlagsChanged([.control], at: 7.00), "1st ⌃ down")
        try expect(!detector.handleFlagsChanged([], at: 7.08), "1st ⌃ up")
        detector.handleInterrupt()
        try expect(!detector.handleFlagsChanged([.control], at: 7.18), "Down after interrupt becomes tap 1")
        try expect(!detector.handleFlagsChanged([], at: 7.26), "Up after interrupt must not trigger")

        // Multi-modifier chord ⌃⇧ rejected.
        detector.reset()
        try expect(!detector.handleFlagsChanged([.control], at: 8.00), "⌃ down")
        try expect(!detector.handleFlagsChanged([.control, .shift], at: 8.05), "⇧ added")
        try expect(!detector.handleFlagsChanged([.control], at: 8.10), "⇧ up")
        try expect(!detector.handleFlagsChanged([], at: 8.15), "⌃ up")
        try expect(!detector.handleFlagsChanged([.control], at: 8.22), "Next ⌃ down starts tap 1")
        try expect(!detector.handleFlagsChanged([], at: 8.28), "Next ⌃ up must not trigger")

        // Non-primary flag changes (CapsLock/Fn/second physical side) taint safely.
        detector.reset()
        try expect(!detector.handleFlagsChanged([.control], at: 9.00), "⌃ down")
        try expect(!detector.handleFlagsChanged([.control], at: 9.04), "Secondary side or Fn pressed")
        try expect(!detector.handleFlagsChanged([], at: 9.08), "Release after secondary taint")
        try expect(!detector.handleFlagsChanged([.control], at: 9.16), "Next ⌃ down starts tap 1")
        try expect(!detector.handleFlagsChanged([], at: 9.22), "Must not trigger")
    }

    private static func testShortcutRecorderEngine() throws {
        var engine = ShortcutRecorderEngine(maxHoldDuration: 0.45, maxTapGap: 0.60)

        // Combo capture: ⌃⇧ K.
        try expect(engine.handleFlagsChanged([.control], at: 1.0) == .stateChanged(.holdingModifiers([.control])),
                   "Should preview ⌃")
        try expect(engine.handleFlagsChanged([.control, .shift], at: 1.1) == .stateChanged(.holdingModifiers([.control, .shift])),
                   "Should preview ⌃⇧")
        let comboOutcome = engine.handleKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: [.control, .shift], isRepeat: false)
        try expect(comboOutcome == .captured(.combo(keyCode: UInt16(kVK_ANSI_K), modifiers: [.control, .shift])),
                   "Should capture ⌃⇧ K")
        try expect(engine.state == .idle, "Engine should reset to idle after combo capture")

        // Bare F5 capture.
        let f5Outcome = engine.handleKeyDown(keyCode: UInt16(kVK_F5), modifiers: [], isRepeat: false)
        try expect(f5Outcome == .captured(.combo(keyCode: UInt16(kVK_F5), modifiers: [])), "Bare F5 should capture")

        // Full double-tap ⌃ flow.
        try expect(engine.handleFlagsChanged([.control], at: 2.00) == .stateChanged(.holdingModifiers([.control])),
                   "Tap 1 down should show holdingModifiers")
        try expect(engine.handleFlagsChanged([], at: 2.10) == .stateChanged(.waitingSecondTap(.control)),
                   "Tap 1 up should show waitingSecondTap")
        try expect(engine.handleFlagsChanged([.control], at: 2.25) == .stateChanged(.holdingSecondTap(.control)),
                   "Tap 2 down should show holdingSecondTap")
        try expect(engine.handleFlagsChanged([], at: 2.35) == .captured(.doubleTap(.control)),
                   "Tap 2 up should capture double-tap Control")
        try expect(engine.state == .idle, "Engine should return to idle after capture")

        // Timeout returns waitingSecondTap to idle.
        _ = engine.handleFlagsChanged([.option], at: 3.00)
        _ = engine.handleFlagsChanged([], at: 3.10)
        try expect(engine.handleTimeout(at: 3.50) == .waitingSecondTap(.option), "Should stay waiting before maxTapGap")
        try expect(engine.handleTimeout(at: 3.75) == .idle, "Should return to idle after maxTapGap")

        // 1st tap ⌃ followed by ⌃ Space captures combo.
        _ = engine.handleFlagsChanged([.control], at: 4.00)
        _ = engine.handleFlagsChanged([], at: 4.10)
        try expect(engine.handleFlagsChanged([.control], at: 4.25) == .stateChanged(.holdingSecondTap(.control)),
                   "2nd down previews holdingSecondTap")
        let spaceCombo = engine.handleKeyDown(keyCode: UInt16(kVK_Space), modifiers: .control, isRepeat: false)
        try expect(spaceCombo == .captured(.controlSpace), "Pressing Space on 2nd hold should capture ⌃ Space")

        // Switching from 1st tap ⌃ to double-tap ⌥.
        _ = engine.handleFlagsChanged([.control], at: 5.00)
        _ = engine.handleFlagsChanged([], at: 5.10)
        try expect(engine.handleFlagsChanged([.option], at: 5.20) == .stateChanged(.holdingModifiers([.option])),
                   "Pressing ⌥ after ⌃ tap starts new ⌥ tap")
        try expect(engine.handleFlagsChanged([], at: 5.30) == .stateChanged(.waitingSecondTap(.option)),
                   "Releasing ⌥ waits for 2nd ⌥ tap")
        try expect(engine.handleFlagsChanged([.option], at: 5.40) == .stateChanged(.holdingSecondTap(.option)),
                   "2nd ⌥ down")
        try expect(engine.handleFlagsChanged([], at: 5.50) == .captured(.doubleTap(.option)),
                   "2nd ⌥ up captures double-tap Option")

        // Multi-modifier chord released without key returns cleanly to idle without waitingSecondTap.
        _ = engine.handleFlagsChanged([.control], at: 6.00)
        _ = engine.handleFlagsChanged([.control, .shift], at: 6.05)
        _ = engine.handleFlagsChanged([.control], at: 6.10)
        try expect(engine.handleFlagsChanged([], at: 6.15) == .stateChanged(.idle),
                   "Releasing multi-modifier chord must return to idle, not waitingSecondTap")

        // Escape cancels; modifier keyDown and repeat ignored.
        try expect(engine.handleKeyDown(keyCode: UInt16(kVK_Control), modifiers: .control, isRepeat: false) == nil,
                   "Modifier keyDown must be ignored")
        try expect(engine.handleKeyDown(keyCode: UInt16(kVK_ANSI_A), modifiers: .command, isRepeat: true) == nil,
                   "Repeat keyDown must be ignored")
        try expect(engine.handleKeyDown(keyCode: UInt16(kVK_Escape), modifiers: [], isRepeat: false) == .cancelled,
                   "Bare Escape should cancel recording")
        try expect(engine.handleKeyDown(keyCode: UInt16(kVK_Escape), modifiers: .command, isRepeat: false)
                   == .captured(.combo(keyCode: UInt16(kVK_Escape), modifiers: .command)),
                   "⌘ Escape should capture as combo")

        // Invalid keys return .invalid.
        if case .invalid = engine.handleKeyDown(keyCode: UInt16(kVK_ANSI_A), modifiers: [], isRepeat: false) {
        } else {
            throw TestFailure(description: "Bare A must return .invalid")
        }
        if case .invalid = engine.handleKeyDown(keyCode: UInt16(kVK_ANSI_A), modifiers: .shift, isRepeat: false) {
        } else {
            throw TestFailure(description: "Shift-only A must return .invalid")
        }

        // Initial held modifier on reset is tainted and must not enter waitingSecondTap on release.
        engine.reset(initialFlags: [.control])
        try expect(engine.handleFlagsChanged([], at: 7.00) == .stateChanged(.idle),
                   "Releasing initial held modifier must return to idle without waitingSecondTap")
    }
}
