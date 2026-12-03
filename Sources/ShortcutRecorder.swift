import AppKit
import Carbon

extension ShortcutModifiers {
    init(nsFlags: NSEvent.ModifierFlags) {
        var result: ShortcutModifiers = []
        if nsFlags.contains(.control) { result.insert(.control) }
        if nsFlags.contains(.option) { result.insert(.option) }
        if nsFlags.contains(.shift) { result.insert(.shift) }
        if nsFlags.contains(.command) { result.insert(.command) }
        self = result
    }
}

private final class RecorderWindow: NSWindow {
    var handleEvent: ((NSEvent) -> Bool)?
    var onPointerInterrupt: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown && handleEvent?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown, .flagsChanged:
            if handleEvent?(event) == true { return }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            onPointerInterrupt?()
        default:
            break
        }
        super.sendEvent(event)
    }
}

private final class RecorderFieldView: NSView {
    private let contentStack = NSStackView()
    private let hintLabel = NSTextField(labelWithString: "点击录制")
    private let cancelButton = NSButton(title: "取消", target: nil, action: nil)

    var onStartRecording: (() -> Void)?
    var onCancelRecording: (() -> Void)?

    private var hoverTrackingArea: NSTrackingArea?
    private var isHovered = false
    private var isRecording = false

    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.spacing = 6
        contentStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        contentStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        hintLabel.font = .systemFont(ofSize: 12)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.setContentHuggingPriority(.required, for: .horizontal)
        hintLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        cancelButton.bezelStyle = .rounded
        cancelButton.controlSize = .small
        cancelButton.font = .systemFont(ofSize: 12)
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.keyEquivalent = ""
        cancelButton.isHidden = true
        cancelButton.setContentHuggingPriority(.required, for: .horizontal)
        cancelButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        let stack = NSStackView(views: [contentStack, spacer, hintLabel, cancelButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 46),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("录制全局快捷键")
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override func resetCursorRects() {
        if !isRecording {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        guard !isRecording else { return }
        window?.makeFirstResponder(self)
        onStartRecording?()
    }

    override func keyDown(with event: NSEvent) {
        if !isRecording,
           !event.isARepeat,
           event.keyCode == UInt16(kVK_Space) || event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter),
           ShortcutModifiers(nsFlags: event.modifierFlags).isEmpty {
            onStartRecording?()
            return
        }
        super.keyDown(with: event)
    }

    func update(currentShortcut: Shortcut?, isRecording: Bool, state: RecorderState) {
        let wasRecording = self.isRecording
        self.isRecording = isRecording
        if wasRecording != isRecording {
            window?.invalidateCursorRects(for: self)
        }
        hintLabel.isHidden = isRecording
        cancelButton.isHidden = !isRecording

        clearContentStack()
        let accessibilityText: String

        if isRecording {
            switch state {
            case .idle:
                accessibilityText = "按下快捷键，或双击修饰键"
                contentStack.addArrangedSubview(
                    makeLabel(accessibilityText, size: 13.5, weight: .regular, color: .secondaryLabelColor)
                )
            case .holdingModifiers(let modifiers):
                accessibilityText = "\(modifiers.symbolPrefix)…"
                for symbol in modifiers.symbolList {
                    contentStack.addArrangedSubview(makeKeycap(symbol, style: .accent))
                }
                contentStack.addArrangedSubview(
                    makeLabel("…", size: 14, weight: .medium, color: .secondaryLabelColor)
                )
            case .waitingSecondTap(let key):
                accessibilityText = "再按一次 \(key.symbol)"
                contentStack.addArrangedSubview(
                    makeLabel("再按一次", size: 14, weight: .medium, color: .labelColor)
                )
                contentStack.addArrangedSubview(makeKeycap(key.symbol, style: .accent))
            case .holdingSecondTap(let key):
                accessibilityText = "双击 \(key.symbol)"
                contentStack.addArrangedSubview(
                    makeLabel("双击", size: 14, weight: .medium, color: .labelColor)
                )
                contentStack.addArrangedSubview(makeKeycap(key.symbol, style: .accent))
            }
        } else if let currentShortcut {
            accessibilityText = currentShortcut.label
            switch currentShortcut {
            case .combo:
                for token in currentShortcut.keycapTokens {
                    contentStack.addArrangedSubview(makeKeycap(token, style: .prominent))
                }
            case .doubleTap(let key):
                contentStack.addArrangedSubview(
                    makeLabel("双击", size: 14, weight: .medium, color: .secondaryLabelColor)
                )
                contentStack.addArrangedSubview(makeKeycap(key.symbol, style: .prominent))
            }
        } else {
            accessibilityText = "未设置"
            contentStack.addArrangedSubview(
                makeLabel(accessibilityText, size: 14, weight: .regular, color: .secondaryLabelColor)
            )
        }

        setAccessibilityValue(accessibilityText)
        updateAppearance()
    }

    private func clearContentStack() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    private func makeLabel(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func makeKeycap(_ text: String, style: KeycapView.Style) -> KeycapView {
        let keycap = KeycapView(size: .regular)
        keycap.configure(text: text, style: style)
        return keycap
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isRecording {
                layer?.backgroundColor = LampTheme.recorderActiveFill.cgColor
                layer?.borderColor = LampTheme.recorderActiveBorder.cgColor
                layer?.borderWidth = 1.5
            } else if isHovered {
                layer?.backgroundColor = LampTheme.recorderHoverFill.cgColor
                layer?.borderColor = LampTheme.recorderHoverBorder.cgColor
                layer?.borderWidth = 1
            } else {
                layer?.backgroundColor = LampTheme.recorderIdleFill.cgColor
                layer?.borderColor = LampTheme.recorderIdleBorder.cgColor
                layer?.borderWidth = 1
            }
        }
    }

    @objc private func cancelClicked() {
        onCancelRecording?()
    }
}

@MainActor
final class ShortcutRecorderWindowController: NSObject, NSWindowDelegate {
    private let window: RecorderWindow
    private let recorderField = RecorderFieldView()
    private let statusRow = NSStackView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let settingsButton = NSButton(title: "打开系统设置", target: nil, action: nil)
    private let resetButton = NSButton(title: "恢复默认", target: nil, action: nil)
    private let doneButton = NSButton(title: "完成", target: nil, action: nil)

    private var engine = ShortcutRecorderEngine()
    private nonisolated(unsafe) var tapTimeoutTask: Task<Void, Never>?

    private var currentShortcut: Shortcut?
    private var status: HotKeyStatus = .failed
    private var isRecording = false
    private var errorMessage: String?

    var onRecordingChanged: ((Bool) -> Void)?
    var onSelectShortcut: ((Shortcut) -> HotKeyStatus)?
    var onOpenInputMonitoringSettings: (() -> Void)?

    init(currentShortcut: Shortcut?, status: HotKeyStatus) {
        self.currentShortcut = currentShortcut
        self.status = status
        self.window = RecorderWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 120),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        super.init()
        configureWindow()
        refreshUI()
    }

    deinit {
        tapTimeoutTask?.cancel()
    }

    func show() {
        stopRecording()
        errorMessage = nil
        refreshUI()
        if !window.isVisible {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        stopRecording()
        window.orderOut(nil)
    }

    func update(current: Shortcut?, status: HotKeyStatus) {
        self.currentShortcut = current
        self.status = status
        if !isRecording, case .active = status {
            errorMessage = nil
        }
        refreshUI()
    }

    func windowDidResignKey(_ notification: Notification) {
        stopRecording()
    }

    func windowWillClose(_ notification: Notification) {
        stopRecording()
    }

    private func configureWindow() {
        window.title = "全局快捷键"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]
        window.delegate = self
        window.handleEvent = { [weak self] event in self?.handleEvent(event) ?? false }
        window.onPointerInterrupt = { [weak self] in self?.handlePointerInterrupt() }

        recorderField.onStartRecording = { [weak self] in self?.startRecording() }
        recorderField.onCancelRecording = { [weak self] in self?.stopRecording() }

        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        settingsButton.target = self
        settingsButton.action = #selector(openSettingsClicked)
        settingsButton.bezelStyle = .rounded
        settingsButton.controlSize = .small
        settingsButton.keyEquivalent = ""
        settingsButton.setContentHuggingPriority(.required, for: .horizontal)
        settingsButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let statusSpacer = NSView()
        statusSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        statusSpacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 8
        statusRow.addArrangedSubview(statusLabel)
        statusRow.addArrangedSubview(statusSpacer)
        statusRow.addArrangedSubview(settingsButton)
        statusRow.isHidden = true

        resetButton.target = self
        resetButton.action = #selector(restoreDefaultClicked)
        resetButton.bezelStyle = .rounded
        resetButton.keyEquivalent = ""

        doneButton.target = self
        doneButton.action = #selector(doneClicked)
        doneButton.bezelStyle = .rounded
        doneButton.keyEquivalent = ""

        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        footerSpacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        let footerRow = NSStackView(views: [resetButton, footerSpacer, doneButton])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.spacing = 8

        let root = NSStackView(views: [recorderField, statusRow, footerRow])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        root.translatesAutoresizingMaskIntoConstraints = false

        guard let contentView = window.contentView else { return }
        contentView.addSubview(root)
        NSLayoutConstraint.activate([
            contentView.widthAnchor.constraint(equalToConstant: 360),
            root.topAnchor.constraint(equalTo: contentView.topAnchor),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            recorderField.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -32),
            statusRow.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -32),
            footerRow.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -32),
        ])
        window.initialFirstResponder = recorderField
    }

    private func startRecording() {
        guard !isRecording else { return }
        cancelTapTimeout()
        errorMessage = nil
        isRecording = true
        engine.reset(initialFlags: ShortcutModifiers(nsFlags: NSEvent.modifierFlags))
        onRecordingChanged?(true)
        refreshUI()
    }

    private func stopRecording() {
        guard isRecording else { return }
        cancelTapTimeout()
        engine.reset()
        isRecording = false
        errorMessage = nil
        onRecordingChanged?(false)
        refreshUI()
    }

    private func handlePointerInterrupt() {
        guard isRecording else { return }
        cancelTapTimeout()
        engine.handleInterrupt()
        refreshUI()
    }

    private func handleEvent(_ event: NSEvent) -> Bool {
        if !isRecording {
            if event.type == .keyDown,
               !event.isARepeat,
               event.keyCode == UInt16(kVK_Escape),
               ShortcutModifiers(nsFlags: event.modifierFlags).isEmpty {
                window.close()
                return true
            }
            return false
        }

        let now = ProcessInfo.processInfo.systemUptime
        switch event.type {
        case .flagsChanged:
            let modifiers = ShortcutModifiers(nsFlags: event.modifierFlags)
            let outcome = engine.handleFlagsChanged(modifiers, at: now)
            switch outcome {
            case .stateChanged(let nextState):
                switch nextState {
                case .holdingModifiers, .holdingSecondTap:
                    errorMessage = nil
                    cancelTapTimeout()
                case .waitingSecondTap:
                    errorMessage = nil
                    scheduleTapTimeout()
                case .idle:
                    cancelTapTimeout()
                }
                refreshUI()
            case .captured(let shortcut):
                cancelTapTimeout()
                errorMessage = nil
                applyShortcut(shortcut, fromRecording: true)
            case .cancelled, .invalid:
                break
            }
            return true

        case .keyDown:
            let modifiers = ShortcutModifiers(nsFlags: event.modifierFlags)
            guard let outcome = engine.handleKeyDown(
                keyCode: event.keyCode,
                modifiers: modifiers,
                isRepeat: event.isARepeat
            ) else {
                return true
            }

            switch outcome {
            case .cancelled:
                stopRecording()
            case .invalid(let message):
                cancelTapTimeout()
                errorMessage = message
                refreshUI()
            case .captured(let shortcut):
                cancelTapTimeout()
                errorMessage = nil
                applyShortcut(shortcut, fromRecording: true)
            case .stateChanged:
                break
            }
            return true

        default:
            return false
        }
    }

    private func applyShortcut(_ shortcut: Shortcut, fromRecording: Bool) {
        let nextStatus = onSelectShortcut?(shortcut) ?? .failed
        if nextStatus == .failed {
            errorMessage = "\(shortcut.label) 已被系统或其他应用占用"
            if isRecording {
                engine.reset(initialFlags: ShortcutModifiers(nsFlags: NSEvent.modifierFlags))
            }
            refreshUI()
            return
        }

        errorMessage = nil
        currentShortcut = shortcut
        status = nextStatus
        if fromRecording || isRecording {
            cancelTapTimeout()
            engine.reset()
            isRecording = false
        }
        refreshUI()
    }

    private func scheduleTapTimeout() {
        cancelTapTimeout()
        let delayMilliseconds = Int((engine.maxTapGap * 1000).rounded()) + 20
        tapTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            guard !Task.isCancelled, let self, self.isRecording else { return }
            let nextState = self.engine.handleTimeout(at: ProcessInfo.processInfo.systemUptime)
            if nextState == .idle {
                self.refreshUI()
            }
        }
    }

    private func cancelTapTimeout() {
        tapTimeoutTask?.cancel()
        tapTimeoutTask = nil
    }

    private func refreshUI() {
        let wasVisible = window.isVisible
        let previousTop = window.frame.maxY

        recorderField.update(currentShortcut: currentShortcut, isRecording: isRecording, state: engine.state)

        if let errorMessage {
            statusLabel.stringValue = errorMessage
            statusLabel.textColor = .systemRed
            settingsButton.isHidden = true
            statusRow.isHidden = false
        } else if case .needsInputMonitoring = status {
            statusLabel.stringValue = "双击修饰键需要「输入监控」权限"
            statusLabel.textColor = .secondaryLabelColor
            settingsButton.isHidden = false
            statusRow.isHidden = false
        } else {
            statusRow.isHidden = true
            settingsButton.isHidden = true
        }

        let isDefaultActive: Bool = if case .active(let active) = status, active == .default {
            true
        } else {
            false
        }
        resetButton.isEnabled = !isDefaultActive
        doneButton.keyEquivalent = isRecording ? "" : "\r"
        window.layoutIfNeeded()
        if wasVisible && abs(window.frame.maxY - previousTop) > 0.5 {
            window.setFrameOrigin(NSPoint(x: window.frame.origin.x, y: previousTop - window.frame.height))
        }
    }

    @objc private func restoreDefaultClicked() {
        applyShortcut(.default, fromRecording: false)
    }

    @objc private func doneClicked() {
        stopRecording()
        window.close()
    }

    @objc private func openSettingsClicked() {
        onOpenInputMonitoringSettings?()
    }
}
