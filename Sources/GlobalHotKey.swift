import ApplicationServices
import Carbon
import CoreGraphics
import Foundation

extension ShortcutModifiers {
    init(cgFlags: CGEventFlags) {
        var result: ShortcutModifiers = []
        if cgFlags.contains(.maskControl) { result.insert(.control) }
        if cgFlags.contains(.maskAlternate) { result.insert(.option) }
        if cgFlags.contains(.maskShift) { result.insert(.shift) }
        if cgFlags.contains(.maskCommand) { result.insert(.command) }
        self = result
    }
}

enum HotKeyStatus: Equatable, Sendable {
    case active(Shortcut)
    case needsInputMonitoring(Shortcut)
    case failed
}

private func globalEventTapCallback(
    _: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let rawType = type.rawValue
    let modifiers = type == .flagsChanged ? ShortcutModifiers(cgFlags: event.flags) : []
    MainActor.assumeIsolated {
        let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(userInfo).takeUnretainedValue()
        hotKey.handleTapEvent(rawType: rawType, modifiers: modifiers)
    }
    return Unmanaged.passUnretained(event)
}

@MainActor
final class GlobalHotKey {
    private static let signature: OSType = 0x4C414D50 // 'LAMP'

    private let onPress: @MainActor () -> Void
    private let onStatusChange: @MainActor (HotKeyStatus) -> Void

    private nonisolated(unsafe) var eventHandler: EventHandlerRef?
    private nonisolated(unsafe) var registration: EventHotKeyRef?
    private nonisolated(unsafe) var keyboardTap: CFMachPort?
    private nonisolated(unsafe) var keyboardSource: CFRunLoopSource?
    private nonisolated(unsafe) var pointerTap: CFMachPort?
    private nonisolated(unsafe) var pointerSource: CFRunLoopSource?
    private nonisolated(unsafe) var permissionPollTask: Task<Void, Never>?

    private var activeCarbonID: UInt32 = 0
    private var nextCarbonID: UInt32 = 0
    private var doubleTapDetector: DoubleTapDetector?

    private(set) var desired: Shortcut?
    private(set) var status: HotKeyStatus = .failed
    private(set) var isSuspended: Bool = false

    init(
        onPress: @escaping @MainActor () -> Void,
        onStatusChange: @escaping @MainActor (HotKeyStatus) -> Void = { _ in }
    ) {
        self.onPress = onPress
        self.onStatusChange = onStatusChange

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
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
                      id.id == hotKey.activeCarbonID,
                      !hotKey.isSuspended else {
                    return OSStatus(eventNotHandledErr)
                }
                hotKey.onPress()
                return noErr
            }
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        if status != noErr { eventHandler = nil }
    }

    deinit {
        permissionPollTask?.cancel()
        for (tap, source) in [(keyboardTap, keyboardSource), (pointerTap, pointerSource)] {
            if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
            if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
            if let tap { CFMachPortInvalidate(tap) }
        }
        if let registration { UnregisterEventHotKey(registration) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    static func hasInputMonitoringPermission() -> Bool {
        CGPreflightListenEventAccess() || AXIsProcessTrusted()
    }

    static func requestInputMonitoringPermission() {
        _ = CGRequestListenEventAccess()
    }

    @discardableResult
    func apply(_ shortcut: Shortcut, promptForPermission: Bool = false) -> HotKeyStatus {
        guard shortcut.isValid else { return .failed }

        switch shortcut {
        case .combo(let keyCode, let modifiers):
            guard eventHandler != nil else { return .failed }
            if desired == shortcut && registration != nil && !isSuspended {
                updateStatus(.active(shortcut))
                return .active(shortcut)
            }

            nextCarbonID &+= 1
            if nextCarbonID == 0 { nextCarbonID = 1 }
            let hotKeyID = nextCarbonID
            let identifier = EventHotKeyID(signature: Self.signature, id: hotKeyID)
            var next: EventHotKeyRef?
            let osStatus = RegisterEventHotKey(
                UInt32(keyCode),
                modifiers.carbonFlags,
                identifier,
                GetApplicationEventTarget(),
                0,
                &next
            )
            guard osStatus == noErr, let next else {
                return .failed
            }

            stopDoubleTapMonitor()
            stopPermissionPolling()
            if let registration {
                UnregisterEventHotKey(registration)
            }
            registration = next
            activeCarbonID = hotKeyID
            desired = shortcut
            isSuspended = false
            let activeStatus = HotKeyStatus.active(shortcut)
            updateStatus(activeStatus)
            return activeStatus

        case .doubleTap(let modifier):
            if let registration {
                UnregisterEventHotKey(registration)
                self.registration = nil
            }
            activeCarbonID = 0
            stopDoubleTapMonitor()
            stopPermissionPolling()
            desired = shortcut
            isSuspended = false
            doubleTapDetector = DoubleTapDetector(target: modifier)
            let nextStatus = startDoubleTapMonitor(for: shortcut, promptForPermission: promptForPermission)
            updateStatus(nextStatus)
            return nextStatus
        }
    }

    @discardableResult
    func registerBestAvailable(preferred: Shortcut) -> HotKeyStatus {
        if case .doubleTap = preferred {
            return apply(preferred, promptForPermission: false)
        }
        for candidate in [preferred] + Shortcut.fallbackPresets.filter({ $0 != preferred }) {
            let result = apply(candidate, promptForPermission: false)
            if result != .failed {
                return result
            }
        }
        updateStatus(.failed)
        return .failed
    }

    func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        isSuspended = suspended
        if suspended {
            if let registration {
                UnregisterEventHotKey(registration)
                self.registration = nil
            }
            activeCarbonID = 0
            if let keyboardTap { CGEvent.tapEnable(tap: keyboardTap, enable: false) }
            if let pointerTap { CGEvent.tapEnable(tap: pointerTap, enable: false) }
            doubleTapDetector?.reset()
        } else if let desired {
            switch desired {
            case .combo:
                if apply(desired, promptForPermission: false) == .failed {
                    updateStatus(.failed)
                }
            case .doubleTap:
                doubleTapDetector?.reset()
                if let keyboardTap {
                    CGEvent.tapEnable(tap: keyboardTap, enable: true)
                    if let pointerTap { CGEvent.tapEnable(tap: pointerTap, enable: true) }
                    updateStatus(.active(desired))
                } else {
                    refreshPermissionIfNeeded()
                }
            }
        }
    }

    func refreshPermissionIfNeeded() {
        guard case .needsInputMonitoring(let shortcut) = status,
              !isSuspended,
              Self.hasInputMonitoringPermission() else { return }
        _ = apply(shortcut, promptForPermission: false)
    }

    func uninstall() {
        stopPermissionPolling()
        stopDoubleTapMonitor()
        if let registration { UnregisterEventHotKey(registration) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
        registration = nil
        eventHandler = nil
        activeCarbonID = 0
        desired = nil
        isSuspended = false
        status = .failed
    }

    fileprivate func handleTapEvent(rawType: UInt32, modifiers: ShortcutModifiers) {
        if rawType == CGEventType.tapDisabledByTimeout.rawValue
            || rawType == CGEventType.tapDisabledByUserInput.rawValue {
            if !isSuspended {
                if let keyboardTap { CGEvent.tapEnable(tap: keyboardTap, enable: true) }
                if let pointerTap { CGEvent.tapEnable(tap: pointerTap, enable: true) }
            }
            doubleTapDetector?.reset()
            return
        }

        guard !isSuspended else { return }

        if rawType == CGEventType.flagsChanged.rawValue {
            if doubleTapDetector?.handleFlagsChanged(modifiers, at: ProcessInfo.processInfo.systemUptime) == true {
                DispatchQueue.main.async { [weak self] in
                    self?.onPress()
                }
            }
        } else {
            doubleTapDetector?.handleInterrupt()
        }
    }

    private func startDoubleTapMonitor(for shortcut: Shortcut, promptForPermission: Bool) -> HotKeyStatus {
        if !Self.hasInputMonitoringPermission() {
            if promptForPermission {
                Self.requestInputMonitoringPermission()
            }
            if !Self.hasInputMonitoringPermission() {
                startPermissionPolling()
                return .needsInputMonitoring(shortcut)
            }
        }

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        let keyboardMask = (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
            | (CGEventMask(1) << CGEventType.keyDown.rawValue)

        guard let kbTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: keyboardMask,
            callback: globalEventTapCallback,
            userInfo: userInfo
        ),
              let kbSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, kbTap, 0) else {
            stopDoubleTapMonitor()
            startPermissionPolling()
            return .needsInputMonitoring(shortcut)
        }

        keyboardTap = kbTap
        keyboardSource = kbSource
        CFRunLoopAddSource(CFRunLoopGetMain(), kbSource, .commonModes)
        CGEvent.tapEnable(tap: kbTap, enable: true)

        let pointerMask = (CGEventMask(1) << CGEventType.leftMouseDown.rawValue)
            | (CGEventMask(1) << CGEventType.rightMouseDown.rawValue)
            | (CGEventMask(1) << CGEventType.otherMouseDown.rawValue)
            | (CGEventMask(1) << CGEventType.scrollWheel.rawValue)
        if let ptrTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: pointerMask,
            callback: globalEventTapCallback,
            userInfo: userInfo
        ),
           let ptrSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, ptrTap, 0) {
            pointerTap = ptrTap
            pointerSource = ptrSource
            CFRunLoopAddSource(CFRunLoopGetMain(), ptrSource, .commonModes)
            CGEvent.tapEnable(tap: ptrTap, enable: true)
        }

        return .active(shortcut)
    }

    private func stopDoubleTapMonitor() {
        releaseTap(&keyboardTap, &keyboardSource)
        releaseTap(&pointerTap, &pointerSource)
        doubleTapDetector = nil
    }

    private func releaseTap(_ tap: inout CFMachPort?, _ source: inout CFRunLoopSource?) {
        if let currentTap = tap { CGEvent.tapEnable(tap: currentTap, enable: false) }
        if let currentSource = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), currentSource, .commonModes) }
        if let currentTap = tap { CFMachPortInvalidate(currentTap) }
        tap = nil
        source = nil
    }

    private func startPermissionPolling() {
        stopPermissionPolling()
        permissionPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, let self else { return }
                self.refreshPermissionIfNeeded()
                if case .needsInputMonitoring = self.status {
                    continue
                }
                return
            }
        }
    }

    private func stopPermissionPolling() {
        permissionPollTask?.cancel()
        permissionPollTask = nil
    }

    private func updateStatus(_ next: HotKeyStatus) {
        guard status != next else { return }
        status = next
        onStatusChange(next)
    }
}
