import AppKit
import Carbon
import OSLog
import ServiceManagement

@main
enum LampApplication {
    @MainActor
    static func main() {
        CrashLogger.install()
        let app = LampNSApplication.shared
        let launcher = Launcher()
        app.delegate = launcher
        app.run()
        withExtendedLifetime(launcher) {}
    }
}

private final class LampNSApplication: NSApplication {
    override func reportException(_ exception: NSException) {
        let userInfoDescription: String? = exception.userInfo.flatMap { info in
            guard !info.isEmpty else { return nil }
            return info.map { "\($0.key): \($0.value)" }.sorted().joined(separator: "; ")
        }
        CrashLogger.recordExceptionReport(
            identity: ObjectIdentifier(exception),
            name: exception.name.rawValue,
            reason: exception.reason,
            userInfoDescription: userInfoDescription,
            callStackSymbols: exception.callStackSymbols,
            source: "NSApplication.reportException"
        )
        super.reportException(exception)
    }
}

private struct SendableCGImage: @unchecked Sendable {
    let image: CGImage
}

@MainActor
private final class Launcher: NSObject, NSApplicationDelegate, NSWindowDelegate,
        NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate,
        NSMenuItemValidation {
    private static let panelWidth: CGFloat = 560
    private static let searchHeight: CGFloat = 64
    private static let calculatorRowHeight: CGFloat = 68
    private static let appRowHeight: CGFloat = 44
    private static let sectionHeaderHeight: CGFloat = 26
    private static let separatedSectionHeaderHeight: CGFloat = 36
    private static let maxVisibleAppRows = 7
    private static let frequentRecommendationLimit = 9
    private static let emptyStateTotalLimit = 7
    private static let resultsContentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
    private static let zeroEdgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    private static let cornerRadius: CGFloat = 16
    private static let shadowInsets = NSEdgeInsets(top: 18, left: 28, bottom: 36, right: 28)

    private enum TableItem {
        case sectionHeader(title: String, showsTopDivider: Bool)
        case calculator(CalculatorResult, quickIndex: Int)
        case app(entry: AppEntry, highlight: MatchHighlight, quickIndex: Int)
    }

    private enum SelectedRowIdentity: Equatable {
        case calculator
        case app(String)
    }
    private static let legacyBundleID = "local.frequent-search"
    private static let quickOpenKeyCodes: [UInt16] = [
        UInt16(kVK_ANSI_1), UInt16(kVK_ANSI_2), UInt16(kVK_ANSI_3),
        UInt16(kVK_ANSI_4), UInt16(kVK_ANSI_5), UInt16(kVK_ANSI_6),
        UInt16(kVK_ANSI_7), UInt16(kVK_ANSI_8), UInt16(kVK_ANSI_9),
    ]

    private let title = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Lamp"
    private let bundleID = Bundle.main.bundleIdentifier ?? "local.lamp"
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "local.lamp", category: "launcher")
    private let panel = SearchPanel(
        contentRect: NSRect(
            x: 0,
            y: 0,
            width: Launcher.panelWidth + Launcher.shadowInsets.left + Launcher.shadowInsets.right,
            height: Launcher.searchHeight + Launcher.shadowInsets.top + Launcher.shadowInsets.bottom
        ),
        styleMask: [.borderless], backing: .buffered, defer: false
    )
    private let surface = PanelSurfaceView()
    private let shadowView = PanelShadowView()
    private let field = NSTextField(string: "")
    private let table = NonFocusingTableView()
    private let scroll = NSScrollView()
    private let divider = NSBox()
    private let noticeDivider = NSBox()
    private let notice = NSView()
    private let message = NSTextField(labelWithString: "")
    private lazy var noticeHeight = notice.heightAnchor.constraint(equalToConstant: 0)
    private lazy var scrollBottomConstraint = scroll.bottomAnchor.constraint(equalTo: notice.topAnchor)
    private lazy var scrollCollapsedHeightConstraint: NSLayoutConstraint = {
        let constraint = scroll.heightAnchor.constraint(equalToConstant: 0)
        constraint.priority = .defaultLow
        return constraint
    }()
    private let icons = NSCache<NSURL, NSImage>()
    private let iconQueue = DispatchQueue(label: "local.lamp.icons", qos: .userInitiated)
    private let persistenceQueue = DispatchQueue(label: "local.lamp.persistence", qos: .utility)
    private let modifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    private lazy var historyURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(bundleID, isDirectory: true)
        .appendingPathComponent("usage.json")
    private lazy var hotKey = GlobalHotKey(
        onPress: { [weak self] in self?.toggle() },
        onStatusChange: { [weak self] status in self?.handleHotKeyStatusChange(status) }
    )

    private var statusItem: NSStatusItem?
    private var shortcutMenuItem: NSMenuItem?
    private var shortcutRecorder: ShortcutRecorderWindowController?
    private var launchAtLoginItem: NSMenuItem?
    private var history = UsageHistory()
    private var apps: [AppEntry] = []
    private var displayedApps: [AppEntry] = []
    private var tableItems: [TableItem] = []
    private var duplicateTitles = Set<String>()
    private var runningAppPaths = Set<String>()
    private var inFlightIcons = Set<URL>()
    private var appLoad: Task<Void, Never>?
    private var activationTimeout: Task<Void, Never>?
    private var copyFeedbackTask: Task<Void, Never>?
    private var catalogWatcher: AppCatalogWatcher?
    private var workspaceObservers: [any NSObjectProtocol] = []
    private var catalogDirty = true
    private var catalogTime: Date?
    private var request = SearchRequest("")
    private var searchSession = 0
    private var openingSession: Int?
    private var waitingForActivation = false
    private var isDismissing = false
    private var isCommandHeld = false
    private var searchSyncScheduled = false
    private lazy var searchFieldEditor: SearchFieldEditor = {
        let editor = SearchFieldEditor(frame: .zero)
        editor.isFieldEditor = true
        editor.isRichText = false
        editor.allowsUndo = true
        // Opt into TextKit 1 to avoid macOS 14/15 TextKit 2 IME setMarkedText assertions.
        _ = editor.layoutManager
        editor.insertionPointColor = LampTheme.accent
        editor.onTextChange = { [weak self] in
            self?.scheduleSearchQuerySync()
        }
        return editor
    }()

    private var rememberKeywords: Bool { UserDefaults.standard.object(forKey: "rememberKeywords") as? Bool ?? true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        CrashLogger.recordBreadcrumb("applicationDidFinishLaunching")
        icons.countLimit = 256
        migrateLegacyDataIfNeeded()
        do {
            history = try UsageHistory.load(from: historyURL)
        } catch {
            log.error("Unable to load search history: \(error.localizedDescription, privacy: .private)")
            CrashLogger.logDiagnostic("Unable to load search history: \(error.localizedDescription)")
            history = UsageHistory()
        }
        installEditMenu()
        configurePanel()
        configureStatusMenu()
        startObservingCatalog()
        DispatchQueue.main.async { [weak self] in
            self?.present()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        CrashLogger.recordBreadcrumb("applicationShouldHandleReopen(visible=\(hasVisibleWindows))")
        DispatchQueue.main.async { [weak self] in
            self?.present()
        }
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        hotKey.refreshPermissionIfNeeded()
        guard panel.isVisible else {
            activationTimeout?.cancel()
            activationTimeout = nil
            waitingForActivation = false
            return
        }
        if waitingForActivation || !panel.isKeyWindow {
            showKeyPanel()
        } else {
            focusSearchField()
        }
        if panel.isKeyWindow {
            activationTimeout?.cancel()
            activationTimeout = nil
            waitingForActivation = false
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        shortcutRecorder?.close()
        hotKey.uninstall()
        catalogWatcher?.stop()
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
        workspaceObservers.removeAll()
        persistenceQueue.sync {}
    }

    private func migrateLegacyDataIfNeeded() {
        let manager = FileManager.default
        let appSupport = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let legacyHistory = appSupport
            .appendingPathComponent(Self.legacyBundleID, isDirectory: true)
            .appendingPathComponent("usage.json")
        if !manager.fileExists(atPath: historyURL.path), manager.fileExists(atPath: legacyHistory.path) {
            do {
                try manager.createDirectory(at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.copyItem(at: legacyHistory, to: historyURL)
            } catch {
                log.error("Unable to migrate legacy history: \(error.localizedDescription, privacy: .private)")
            }
        }

        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "migratedLegacyDefaults") else { return }
        defaults.set(true, forKey: "migratedLegacyDefaults")
        guard let legacyDefaults = UserDefaults(suiteName: Self.legacyBundleID) else { return }
        if defaults.object(forKey: "rememberKeywords") == nil,
           let remember = legacyDefaults.object(forKey: "rememberKeywords") as? Bool {
            defaults.set(remember, forKey: "rememberKeywords")
        }
        if defaults.data(forKey: Shortcut.defaultsKey) == nil,
           defaults.string(forKey: Shortcut.legacyPresetDefaultsKey) == nil,
           let raw = legacyDefaults.object(forKey: Shortcut.legacyIntDefaultsKey) as? Int,
           let mapped = Shortcut(legacyRawValue: raw) {
            mapped.save(to: defaults)
        }
    }

    private func startObservingCatalog() {
        catalogWatcher = AppCatalogWatcher { [weak self] in
            self?.markCatalogDirty()
        }
        catalogWatcher?.start()

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshRunningApps()
                    self?.markCatalogDirty()
                }
            }
            workspaceObservers.append(observer)
        }
    }

    private func markCatalogDirty() {
        catalogDirty = true
        if panel.isVisible {
            refreshApps()
        }
    }

    private func configurePanel() {
        panel.title = title
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        panel.handleKey = { [weak self] event in self?.handleKey(event) ?? false }
        panel.handleFlagsChanged = { [weak self] event in self?.handleFlagsChanged(event) }
        panel.surfaceRectProvider = { [weak self] in self?.surface.frame ?? .zero }
        panel.onClickOutsideSurface = { [weak self] in self?.dismiss() }

        let materialMask = Self.makeMaterialMask(radius: Self.cornerRadius)
        let container = PanelContainerView()
        container.onLayout = { [weak self] in
            guard let self else { return }
            self.shadowView.surfaceFrame = self.surface.frame
        }
        panel.contentView = container

        shadowView.cornerRadius = Self.cornerRadius
        shadowView.maskImage = materialMask

        surface.material = .popover
        surface.state = .active
        surface.blendingMode = .behindWindow
        surface.maskImage = materialMask
        surface.wantsLayer = true
        surface.layer?.cornerRadius = Self.cornerRadius
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        surface.updateBorderColor()

        let badge = BadgeView()
        let glyph = NSImageView(image: LampGlyph.image)
        glyph.contentTintColor = LampTheme.badgeGlyph
        badge.addSubview(glyph)

        field.placeholderString = "搜索应用或计算"
        field.setAccessibilityLabel("搜索应用或计算")
        field.delegate = self
        field.font = .systemFont(ofSize: 24, weight: .regular)
        field.usesSingleLineMode = true
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byClipping
        let header = NSView()
        header.addSubview(badge)
        header.addSubview(field)

        configureResultsTable()
        divider.boxType = .separator
        divider.isHidden = true
        noticeDivider.boxType = .separator
        noticeDivider.isHidden = true
        message.font = .systemFont(ofSize: 13)
        message.textColor = .secondaryLabelColor
        notice.isHidden = true
        notice.addSubview(message)

        for view in [shadowView, surface] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        for view in [header, scroll, divider, notice, noticeDivider] {
            view.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(view)
        }
        for view in [badge, field, glyph, message] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            shadowView.topAnchor.constraint(equalTo: container.topAnchor),
            shadowView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            shadowView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            shadowView.trailingAnchor.constraint(equalTo: container.trailingAnchor),

            surface.topAnchor.constraint(equalTo: container.topAnchor, constant: Self.shadowInsets.top),
            surface.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Self.shadowInsets.bottom),
            surface.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Self.shadowInsets.left),
            surface.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Self.shadowInsets.right),

            header.topAnchor.constraint(equalTo: surface.topAnchor),
            header.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.searchHeight),
            badge.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            badge.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 32),
            badge.heightAnchor.constraint(equalTo: badge.widthAnchor),
            glyph.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            glyph.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            glyph.widthAnchor.constraint(equalToConstant: 18),
            glyph.heightAnchor.constraint(equalTo: glyph.widthAnchor),
            field.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            field.centerYAnchor.constraint(equalTo: header.centerYAnchor, constant: -0.5),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            scrollCollapsedHeightConstraint,
            divider.centerYAnchor.constraint(equalTo: header.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 14),
            divider.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -14),
            divider.heightAnchor.constraint(equalToConstant: 1),
            noticeDivider.topAnchor.constraint(equalTo: notice.topAnchor),
            noticeDivider.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 14),
            noticeDivider.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -14),
            noticeDivider.heightAnchor.constraint(equalToConstant: 1),
            notice.topAnchor.constraint(greaterThanOrEqualTo: header.bottomAnchor),
            notice.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            notice.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            notice.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            noticeHeight,
            message.leadingAnchor.constraint(equalTo: notice.leadingAnchor, constant: 16),
            message.trailingAnchor.constraint(lessThanOrEqualTo: notice.trailingAnchor, constant: -16),
            message.centerYAnchor.constraint(equalTo: notice.centerYAnchor),
        ])
        panel.initialFirstResponder = field
    }

    private static func makeMaterialMask(radius: CGFloat) -> NSImage {
        let inset = ceil(radius * 1.6)
        let side = 2 * inset + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            guard let cgContext = NSGraphicsContext.current?.cgContext else { return false }
            let maskLayer = CALayer()
            maskLayer.frame = CGRect(x: 0, y: 0, width: side, height: side)
            maskLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
            maskLayer.cornerRadius = radius
            maskLayer.cornerCurve = .continuous
            maskLayer.render(in: cgContext)
            return true
        }
        mask.capInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        mask.resizingMode = .stretch
        return mask
    }

    private func configureResultsTable() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("application"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = Self.appRowHeight
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.allowsMultipleSelection = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(openClickedResult)
        table.canHoverRow = { [weak self] row in self?.isSelectableRow(row) ?? false }
        table.setAccessibilityLabel("搜索结果")

        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = Self.zeroEdgeInsets
        scroll.scrollerStyle = .overlay
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.isHidden = true
        scroll.documentView = table
    }

    private func installEditMenu() {
        let main = NSMenu()
        let application = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        application.submenu = NSMenu(title: title)
        application.submenu?.addItem(withTitle: "退出 \(title)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(application)
        let edit = NSMenuItem()
        let commands = NSMenu(title: "编辑")
        commands.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        commands.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        commands.addItem(.separator())
        commands.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        commands.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        commands.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        commands.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.submenu = commands
        main.addItem(edit)
        NSApp.mainMenu = main
    }

    private func configureStatusMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = LampGlyph.image
        item.button?.setAccessibilityLabel(title)

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "打开 \(title)", action: #selector(openFromMenu), keyEquivalent: "").target = self

        let shortcut = menu.addItem(withTitle: "快捷键…", action: #selector(openShortcutRecorderFromMenu), keyEquivalent: "")
        shortcut.target = self
        shortcutMenuItem = shortcut

        let learning = menu.addItem(withTitle: "记住关键词选择", action: #selector(toggleLearning(_:)), keyEquivalent: "")
        learning.target = self
        learning.state = rememberKeywords ? .on : .off

        let launchAtLogin = menu.addItem(withTitle: "登录时打开", action: #selector(toggleLaunchAtLogin(_:)), keyEquivalent: "")
        launchAtLogin.target = self
        launchAtLogin.state = SMAppService.mainApp.status == .enabled ? .on : .off
        launchAtLoginItem = launchAtLogin

        let clear = menu.addItem(withTitle: "清除搜索记录", action: #selector(clearHistory), keyEquivalent: "")
        clear.target = self

        let logs = menu.addItem(withTitle: "打开日志目录", action: #selector(openLogsFolder), keyEquivalent: "")
        logs.target = self

        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 \(title)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
            .target = NSApp
        item.menu = menu
        statusItem = item

        let saved = Shortcut.load(from: .standard)
        _ = hotKey.registerBestAvailable(preferred: saved)
        updateShortcutMenu()
    }

    func menuWillOpen(_ menu: NSMenu) {
        hotKey.refreshPermissionIfNeeded()
        updateShortcutMenu()
        launchAtLoginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(clearHistory) {
            return !history.isEmpty
        }
        return true
    }

    @objc private func openFromMenu() {
        // Let AppKit finish tracking the status menu before the panel takes keyboard focus.
        DispatchQueue.main.async { [weak self] in self?.present() }
    }

    @objc private func openShortcutRecorderFromMenu() {
        DispatchQueue.main.async { [weak self] in self?.openShortcutRecorder() }
    }

    @objc private func openLogsFolder() {
        let directory = CrashLogger.logsDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let latestCrash = CrashLogger.latestCrashLog(in: directory) {
            NSWorkspace.shared.activateFileViewerSelecting([latestCrash])
        } else {
            NSWorkspace.shared.open(directory)
        }
    }

    private func openShortcutRecorder() {
        dismiss()
        let controller: ShortcutRecorderWindowController
        if let existing = shortcutRecorder {
            controller = existing
        } else {
            let created = ShortcutRecorderWindowController(
                currentShortcut: hotKey.desired,
                status: hotKey.status
            )
            created.onRecordingChanged = { [weak self] recording in
                self?.hotKey.setSuspended(recording)
            }
            created.onSelectShortcut = { [weak self] shortcut in
                self?.selectShortcut(shortcut) ?? .failed
            }
            created.onOpenInputMonitoringSettings = { [weak self] in
                self?.openInputMonitoringSettings()
            }
            shortcutRecorder = created
            controller = created
        }
        controller.update(current: hotKey.desired, status: hotKey.status)
        activateApp()
        controller.show()
    }

    private func selectShortcut(_ shortcut: Shortcut) -> HotKeyStatus {
        let status = hotKey.apply(shortcut, promptForPermission: true)
        if status != .failed {
            shortcut.save(to: .standard)
        }
        updateShortcutMenu()
        return status
    }

    private func openInputMonitoringSettings() {
        GlobalHotKey.requestInputMonitoringPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    private func handleHotKeyStatusChange(_ status: HotKeyStatus) {
        switch status {
        case .active(let shortcut):
            CrashLogger.recordBreadcrumb("hotKeyStatus=active(\(shortcut.label))")
        case .needsInputMonitoring(let shortcut):
            CrashLogger.logDiagnostic("HotKey needs Input Monitoring: \(shortcut.label)")
        case .failed:
            CrashLogger.logDiagnostic("HotKey registration failed")
        }
        updateShortcutMenu()
        shortcutRecorder?.update(current: hotKey.desired, status: status)
    }

    private func updateShortcutMenu() {
        switch hotKey.status {
        case .active(let shortcut):
            shortcutMenuItem?.title = "快捷键：\(shortcut.label)…"
            statusItem?.button?.toolTip = "\(title)（\(shortcut.label)）"
            statusItem?.button?.appearsDisabled = false
        case .needsInputMonitoring(let shortcut):
            shortcutMenuItem?.title = "快捷键：\(shortcut.label)（待授权）…"
            statusItem?.button?.toolTip = "\(title)（\(shortcut.label)，需要输入监控权限）"
            statusItem?.button?.appearsDisabled = true
        case .failed:
            shortcutMenuItem?.title = "快捷键：未设置…"
            statusItem?.button?.toolTip = "\(title)（快捷键未注册，请在菜单中设置）"
            statusItem?.button?.appearsDisabled = true
        }
    }

    @objc private func toggleLearning(_ sender: NSMenuItem) {
        let enabled = !rememberKeywords
        UserDefaults.standard.set(enabled, forKey: "rememberKeywords")
        sender.state = enabled ? .on : .off
        if panel.isVisible { updateResults(preserveSelection: true) }
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            log.error("Unable to update launch at login: \(error.localizedDescription, privacy: .private)")
            CrashLogger.logDiagnostic("Unable to update launch at login: \(error.localizedDescription)")
            activateApp()
            let alert = NSAlert()
            alert.messageText = "无法更新「登录时打开」"
            alert.informativeText = "请确认 Lamp 已移入「应用程序」文件夹，或在系统设置中管理登录项。"
            alert.runModal()
        }
        sender.state = service.status == .enabled ? .on : .off
    }

    @objc private func clearHistory() {
        history.clear()
        persistHistory()
        if panel.isVisible { updateResults(preserveSelection: true) }
    }

    private func toggle() {
        if panel.isVisible { dismiss() } else { present() }
    }

    private func present() {
        shortcutRecorder?.close()
        refreshRunningApps()
        syncCommandModifierState()
        if !panel.isVisible {
            searchSession += 1
            openingSession = nil
            searchSyncScheduled = false
            copyFeedbackTask?.cancel()
            copyFeedbackTask = nil
            table.clearHover()
            field.stringValue = ""
            request = SearchRequest("")
            updateResults(preserveSelection: false, repositionOnScreen: true)
            shadowView.needsDisplay = true
        }
        let session = searchSession
        waitingForActivation = !NSApp.isActive || !panel.isKeyWindow
        CrashLogger.recordBreadcrumb("present(session=\(session), appActive=\(NSApp.isActive), panelKey=\(panel.isKeyWindow))")
        activationTimeout?.cancel()
        activateApp()
        showKeyPanel()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isVisible, self.searchSession == session else { return }
            if !NSApp.isActive || !self.panel.isKeyWindow {
                self.activateApp()
                self.panel.makeKeyAndOrderFront(nil)
            }
            self.focusSearchField()
        }
        if waitingForActivation {
            activationTimeout = Task { [weak self] in
                for delay in [50, 90, 140] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard !Task.isCancelled, let self, self.panel.isVisible, self.searchSession == session else {
                        return
                    }
                    if NSApp.isActive && self.panel.isKeyWindow {
                        self.focusSearchField()
                        self.waitingForActivation = false
                        self.activationTimeout = nil
                        return
                    }
                    self.activateApp()
                    self.showKeyPanel()
                }
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, let self else { return }
                self.waitingForActivation = false
                self.activationTimeout = nil
                if self.panel.isVisible, !NSApp.isActive || !self.panel.isKeyWindow {
                    CrashLogger.logDiagnostic(
                        "Panel not key after activation retries (active=\(NSApp.isActive), key=\(self.panel.isKeyWindow), firstResponder=\(String(describing: self.panel.firstResponder)))"
                    )
                }
            }
        } else {
            activationTimeout = nil
        }
        refreshApps()
    }

    private func activateApp() {
        NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        NSApp.activate(ignoringOtherApps: true)
    }

    private func panelFrame(forSurfaceRect surfaceRect: NSRect) -> NSRect {
        NSRect(
            x: surfaceRect.minX - Self.shadowInsets.left,
            y: surfaceRect.minY - Self.shadowInsets.bottom,
            width: surfaceRect.width + Self.shadowInsets.left + Self.shadowInsets.right,
            height: surfaceRect.height + Self.shadowInsets.top + Self.shadowInsets.bottom
        )
    }

    private func surfaceFrame(forPanelFrame panelFrame: NSRect) -> NSRect {
        NSRect(
            x: panelFrame.minX + Self.shadowInsets.left,
            y: panelFrame.minY + Self.shadowInsets.bottom,
            width: panelFrame.width - Self.shadowInsets.left - Self.shadowInsets.right,
            height: panelFrame.height - Self.shadowInsets.top - Self.shadowInsets.bottom
        )
    }

    private func showKeyPanel() {
        panel.layoutIfNeeded()
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        focusSearchField()
    }

    private func focusSearchField() {
        guard panel.isVisible else { return }
        if let editor = field.currentEditor() as? NSTextView, panel.firstResponder === editor {
            editor.insertionPointColor = LampTheme.accent
            if panel.isKeyWindow {
                editor.updateInsertionPointStateAndRestartTimer(true)
            }
            return
        }
        _ = panel.makeFirstResponder(field)
        if let editor = field.currentEditor() as? NSTextView {
            editor.insertionPointColor = LampTheme.accent
            if panel.isKeyWindow {
                editor.updateInsertionPointStateAndRestartTimer(true)
            }
        }
    }

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        if let textField = client as? NSTextField, textField === field {
            return searchFieldEditor
        }
        if let cell = client as? NSCell, cell === field.cell {
            return searchFieldEditor
        }
        return nil
    }

    func windowDidBecomeKey(_ notification: Notification) {
        activationTimeout?.cancel()
        activationTimeout = nil
        waitingForActivation = false
        focusSearchField()
        syncCommandModifierState()
        let focused = panel.firstResponder === field.currentEditor()
        CrashLogger.recordBreadcrumb("windowDidBecomeKey(editorFocused=\(focused))")
    }

    func windowDidResignKey(_ notification: Notification) {
        CrashLogger.recordBreadcrumb("windowDidResignKey(waiting=\(waitingForActivation))")
        if !waitingForActivation { dismiss() }
    }

    private func dismiss() {
        activationTimeout?.cancel()
        activationTimeout = nil
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        waitingForActivation = false
        openingSession = nil
        searchSyncScheduled = false
        setCommandHeld(false)
        table.clearHover()
        guard panel.isVisible else { return }
        CrashLogger.recordBreadcrumb("dismiss")
        isDismissing = true
        defer { isDismissing = false }
        if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() {
            editor.inputContext?.discardMarkedText()
            if editor.hasMarkedText() {
                editor.unmarkText()
            }
        }
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
    }

    private func refreshApps() {
        if appLoad != nil { return }
        if !catalogDirty, let catalogTime, Date.now.timeIntervalSince(catalogTime) < 300 { return }
        catalogDirty = false
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleURL)
        let ownID = Bundle.main.bundleIdentifier
        let scan = Task.detached(priority: .userInitiated) {
            AppCatalog.load(running: running, excluding: ownID)
        }
        appLoad = Task { [weak self] in
            let apps = await scan.value
            guard let self else { return }
            self.apps = apps
            self.catalogTime = .now
            self.appLoad = nil
            self.catalogWatcher?.start()
            self.prewarmIcons(for: apps)
            if self.panel.isVisible { self.updateResults(preserveSelection: true) }
        }
    }

    private func prewarmIcons(for catalog: [AppEntry]) {
        let now = Date.now
        let recommendations = recommendedApps(
            from: catalog,
            history: history,
            frequentLimit: Self.frequentRecommendationLimit,
            totalLimit: Self.emptyStateTotalLimit,
            now: now
        )
        var seenIDs = Set<String>()
        var topApps: [AppEntry] = []
        for entry in recommendations.frequent + recommendations.defaults where seenIDs.insert(entry.id).inserted {
            topApps.append(entry)
        }
        if topApps.count < 16 {
            let sortedCatalog = catalog.sorted { lhs, rhs in
                let lhsScore = history.usage(of: lhs.id, now: now).score
                let rhsScore = history.usage(of: rhs.id, now: now).score
                if lhsScore != rhsScore { return lhsScore > rhsScore }
                let lhsUsed = lhs.lastUsed ?? .distantPast
                let rhsUsed = rhs.lastUsed ?? .distantPast
                if lhsUsed != rhsUsed { return lhsUsed > rhsUsed }
                return lhs.title < rhs.title
            }
            for entry in sortedCatalog where seenIDs.insert(entry.id).inserted {
                topApps.append(entry)
                if topApps.count == 16 { break }
            }
        }
        for entry in topApps where icons.object(forKey: entry.url as NSURL) == nil {
            requestIcon(for: entry.url)
        }
    }

    private func canonicalBundlePath(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func refreshRunningApps() {
        runningAppPaths = Set(
            NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular }
                .compactMap(\.bundleURL)
                .map { canonicalBundlePath(for: $0) }
        )
        updateVisibleRunningIndicators()
    }

    private func updateVisibleRunningIndicators() {
        guard table.numberOfColumns > 0, table.numberOfRows > 0 else { return }
        let visibleRows = table.rows(in: table.visibleRect)
        guard visibleRows.length > 0 else { return }
        for row in visibleRows.location..<(visibleRows.location + visibleRows.length) {
            guard row >= 0,
                  row < table.numberOfRows,
                  let entry = appEntry(atTableRow: row),
                  let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? ResultCell else {
                continue
            }
            cell.setRunning(runningAppPaths.contains(canonicalBundlePath(for: entry.url)))
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        scheduleSearchQuerySync()
    }

    private func scheduleSearchQuerySync() {
        guard panel.isVisible, !isDismissing, !searchSyncScheduled else { return }
        searchSyncScheduled = true
        let session = searchSession
        DispatchQueue.main.async { [weak self] in
            guard let self, self.searchSyncScheduled, self.searchSession == session else { return }
            self.searchSyncScheduled = false
            self.syncSearchQuery()
        }
    }

    private func flushScheduledSearchQuerySync() {
        guard searchSyncScheduled else { return }
        searchSyncScheduled = false
        syncSearchQuery()
    }

    private func syncSearchQuery() {
        guard panel.isVisible, !isDismissing else { return }
        let nextRequest: SearchRequest
        let markedLength: Int
        if let editor = field.currentEditor() as? NSTextView {
            let marked = editor.markedRange()
            markedLength = marked.location == NSNotFound ? 0 : marked.length
            nextRequest = SearchRequest(editor.string, markedRange: marked)
        } else {
            markedLength = 0
            nextRequest = SearchRequest(field.stringValue)
        }
        guard nextRequest != request else { return }
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        request = nextRequest
        updateResults()
        CrashLogger.recordBreadcrumb("syncSearchQuery(len=\(nextRequest.term.count), marked=\(markedLength), rows=\(displayedApps.count))")
    }

    private func updateResults(preserveSelection: Bool = false, repositionOnScreen: Bool = false) {
        let selectedIdentity = preserveSelection ? selectedRowIdentity(atTableRow: table.selectedRow) : nil

        let emptyMessage: String?
        if request.tokens.isEmpty {
            let recommendations = recommendedApps(
                from: apps,
                history: history,
                frequentLimit: Self.frequentRecommendationLimit,
                totalLimit: Self.emptyStateTotalLimit
            )
            var items: [TableItem] = []
            var flatApps: [AppEntry] = []
            if !recommendations.frequent.isEmpty {
                items.append(.sectionHeader(title: "高频应用", showsTopDivider: false))
                for entry in recommendations.frequent {
                    items.append(.app(entry: entry, highlight: .empty, quickIndex: flatApps.count))
                    flatApps.append(entry)
                }
            }
            if !recommendations.defaults.isEmpty {
                items.append(.sectionHeader(title: "推荐应用", showsTopDivider: !recommendations.frequent.isEmpty))
                for entry in recommendations.defaults {
                    items.append(.app(entry: entry, highlight: .empty, quickIndex: flatApps.count))
                    flatApps.append(entry)
                }
            }
            displayedApps = flatApps
            tableItems = items
            emptyMessage = nil
        } else {
            let calcResult = Calculator.evaluate(request.term)
            let matches = Array(ranked(apps, for: request, history: history, rememberKeywords: rememberKeywords).prefix(30))
            var items: [TableItem] = []
            var nextQuickIndex = 0
            if let calcResult {
                items.append(.calculator(calcResult, quickIndex: nextQuickIndex))
                nextQuickIndex += 1
                if !matches.isEmpty {
                    items.append(.sectionHeader(title: "应用", showsTopDivider: true))
                }
            }
            for entry in matches {
                items.append(.app(entry: entry, highlight: entry.matchHighlight(for: request), quickIndex: nextQuickIndex))
                nextQuickIndex += 1
            }
            displayedApps = matches
            tableItems = items
            emptyMessage = (calcResult == nil && matches.isEmpty)
                ? (catalogTime == nil ? "正在查找应用…" : "未找到匹配的应用")
                : nil
        }

        var titleCounts: [String: Int] = [:]
        for entry in displayedApps {
            titleCounts[entry.title, default: 0] += 1
        }
        duplicateTitles = Set(titleCounts.compactMap { $0.value > 1 ? $0.key : nil })

        table.reloadData()
        resizeResults(message: emptyMessage, repositionOnScreen: repositionOnScreen)
        if let targetRow = selectedIdentity.flatMap({ tableRowIndex(for: $0) }) ?? firstSelectableTableRow() {
            selectTableRow(targetRow)
        }
    }

    private func height(for item: TableItem) -> CGFloat {
        switch item {
        case .calculator:
            return Self.calculatorRowHeight
        case .app:
            return Self.appRowHeight
        case .sectionHeader(_, let showsTopDivider):
            return showsTopDivider ? Self.separatedSectionHeaderHeight : Self.sectionHeaderHeight
        }
    }

    private func computeResultsHeight() -> CGFloat {
        guard !tableItems.isEmpty else { return 0 }
        var totalHeight: CGFloat = 0
        var visibleSlots = 0
        for item in tableItems {
            totalHeight += height(for: item) + table.intercellSpacing.height
            switch item {
            case .calculator:
                visibleSlots += 2
            case .app:
                visibleSlots += 1
            case .sectionHeader:
                break
            }
            if visibleSlots >= Self.maxVisibleAppRows {
                break
            }
        }
        return totalHeight + Self.resultsContentInsets.top + Self.resultsContentInsets.bottom
    }

    private func collapseResultsScrollIfNeeded() {
        let needsCollapse = scrollBottomConstraint.isActive
            || !scrollCollapsedHeightConstraint.isActive
            || !scroll.isHidden
            || scroll.hasVerticalScroller
            || scroll.contentInsets.top != 0
            || scroll.contentInsets.bottom != 0
        guard needsCollapse else { return }
        scrollBottomConstraint.isActive = false
        scrollCollapsedHeightConstraint.isActive = true
        scroll.isHidden = true
        scroll.hasVerticalScroller = false
        scroll.contentInsets = Self.zeroEdgeInsets
        scroll.tile()
    }

    private func expandResultsScrollIfNeeded() {
        let needsExpand = !scrollBottomConstraint.isActive
            || scrollCollapsedHeightConstraint.isActive
            || scroll.isHidden
            || !scroll.hasVerticalScroller
            || scroll.contentInsets.top != Self.resultsContentInsets.top
            || scroll.contentInsets.bottom != Self.resultsContentInsets.bottom
        if needsExpand {
            scrollCollapsedHeightConstraint.isActive = false
            scroll.contentInsets = Self.resultsContentInsets
            scroll.hasVerticalScroller = true
            scroll.isHidden = false
            scrollBottomConstraint.isActive = true
            scroll.tile()
        }
        panel.layoutIfNeeded()
    }

    private func resizeResults(
        message text: String?,
        isError: Bool = false,
        repositionOnScreen: Bool = false
    ) {
        let hasResults = !tableItems.isEmpty
        message.stringValue = text ?? ""
        message.textColor = isError ? .systemRed : .secondaryLabelColor
        notice.isHidden = text == nil
        noticeDivider.isHidden = notice.isHidden || !hasResults

        if !hasResults {
            collapseResultsScrollIfNeeded()
        }

        noticeHeight.constant = text == nil ? 0 : 42

        if !hasResults {
            panel.updateConstraintsIfNeeded()
        }

        let resultsHeight = computeResultsHeight()
        let height = Self.searchHeight + resultsHeight + noticeHeight.constant
        divider.isHidden = height == Self.searchHeight

        let nextSurface: NSRect
        if repositionOnScreen {
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
                let visible = screen.visibleFrame
                let width = min(Self.panelWidth, visible.width - 32)
                let top = visible.maxY - min(145, visible.height / 5)
                let originY = max(visible.minY + 16, min(top - height, visible.maxY - height))
                nextSurface = NSRect(x: visible.midX - width / 2, y: originY, width: width, height: height)
            } else {
                let currentSurface = surfaceFrame(forPanelFrame: panel.frame)
                nextSurface = NSRect(
                    x: currentSurface.origin.x,
                    y: currentSurface.maxY - height,
                    width: currentSurface.width,
                    height: height
                )
            }
        } else {
            let currentSurface = surfaceFrame(forPanelFrame: panel.frame)
            var originY = currentSurface.maxY - height
            if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame {
                originY = max(visible.minY + 16, min(originY, visible.maxY - height))
            }
            nextSurface = NSRect(x: currentSurface.origin.x, y: originY, width: currentSurface.width, height: height)
        }

        let targetPanelFrame = panelFrame(forSurfaceRect: nextSurface)
        if repositionOnScreen || panel.frame != targetPanelFrame {
            panel.setFrame(targetPanelFrame, display: panel.isVisible && !repositionOnScreen)
            shadowView.needsDisplay = true
        }

        if hasResults {
            expandResultsScrollIfNeeded()
        }
    }

    private func isSelectableRow(_ row: Int) -> Bool {
        guard tableItems.indices.contains(row) else { return false }
        switch tableItems[row] {
        case .calculator, .app: return true
        case .sectionHeader: return false
        }
    }

    private func appEntry(atTableRow row: Int) -> AppEntry? {
        guard tableItems.indices.contains(row) else { return nil }
        if case .app(let entry, _, _) = tableItems[row] { return entry }
        return nil
    }

    private func selectedRowIdentity(atTableRow row: Int) -> SelectedRowIdentity? {
        guard tableItems.indices.contains(row) else { return nil }
        switch tableItems[row] {
        case .calculator: return .calculator
        case .app(let entry, _, _): return .app(entry.id)
        case .sectionHeader: return nil
        }
    }

    private func tableRowIndex(for identity: SelectedRowIdentity) -> Int? {
        tableItems.firstIndex { item in
            switch (identity, item) {
            case (.calculator, .calculator): true
            case (.app(let id), .app(let entry, _, _)): entry.id == id
            default: false
            }
        }
    }

    private func tableRowIndex(forQuickIndex quickIndex: Int) -> Int? {
        tableItems.firstIndex { item in
            switch item {
            case .calculator(_, let index), .app(_, _, let index):
                index == quickIndex
            case .sectionHeader:
                false
            }
        }
    }

    private func firstSelectableTableRow() -> Int? {
        tableItems.indices.first { isSelectableRow($0) }
    }

    private func lastSelectableTableRow() -> Int? {
        tableItems.indices.last { isSelectableRow($0) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tableItems.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard tableItems.indices.contains(row) else { return Self.appRowHeight }
        return height(for: tableItems[row])
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        isSelectableRow(row)
    }

    func tableView(
        _ tableView: NSTableView,
        selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet
    ) -> IndexSet {
        let filtered = IndexSet(proposedSelectionIndexes.filter { isSelectableRow($0) })
        if !filtered.isEmpty {
            return filtered
        }
        if isSelectableRow(tableView.selectedRow) {
            return IndexSet(integer: tableView.selectedRow)
        }
        return IndexSet()
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard tableItems.indices.contains(row) else { return ResultRow() }
        switch tableItems[row] {
        case .sectionHeader:
            return SectionHeaderRow()
        case .calculator, .app:
            return ResultRow()
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard tableItems.indices.contains(row) else { return nil }
        switch tableItems[row] {
        case .sectionHeader(let title, let showsTopDivider):
            let identifier = NSUserInterfaceItemIdentifier("sectionHeaderCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? SectionHeaderCell
                ?? SectionHeaderCell()
            cell.identifier = identifier
            cell.configure(title: title, showsTopDivider: showsTopDivider)
            return cell
        case .calculator(let result, let quickIndex):
            let identifier = NSUserInterfaceItemIdentifier("calculatorCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? CalculatorCell
                ?? CalculatorCell()
            cell.identifier = identifier
            cell.configure(
                result: result,
                rowIndex: quickIndex,
                isSelected: tableView.isRowSelected(row),
                isCommandHeld: isCommandHeld
            )
            return cell
        case .app(let entry, let highlight, let quickIndex):
            let identifier = NSUserInterfaceItemIdentifier("resultCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? ResultCell ?? ResultCell()
            cell.identifier = identifier
            let cachedIcon = icons.object(forKey: entry.url as NSURL)
            if cachedIcon == nil {
                requestIcon(for: entry.url)
            }
            let isRunning = runningAppPaths.contains(canonicalBundlePath(for: entry.url))
            cell.configure(
                name: entry.title,
                highlight: highlight,
                detail: disambiguationDetail(for: entry),
                rowIndex: quickIndex,
                isSelected: tableView.isRowSelected(row),
                isCommandHeld: isCommandHeld,
                isRunning: isRunning,
                icon: cachedIcon,
                url: entry.url
            )
            return cell
        }
    }

    private func disambiguationDetail(for entry: AppEntry) -> String? {
        guard duplicateTitles.contains(entry.title) else { return nil }
        let filename = entry.url.deletingPathExtension().lastPathComponent
        let sameTitleRows = displayedApps.filter { $0.title == entry.title }
        let sameFilenameCount = sameTitleRows.count {
            $0.url.deletingPathExtension().lastPathComponent == filename
        }
        if sameFilenameCount == 1 && filename != entry.title {
            return filename
        }
        return (entry.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    private func requestIcon(for url: URL) {
        guard icons.object(forKey: url as NSURL) == nil, inFlightIcons.insert(url).inserted else { return }
        let path = url.path
        iconQueue.async { [weak self] in
            let rawIcon = NSWorkspace.shared.icon(forFile: path)
            var rect = NSRect(x: 0, y: 0, width: 54, height: 54)
            let cgImage = rawIcon.cgImage(forProposedRect: &rect, context: nil, hints: nil)
            let sendableImage = cgImage.map(SendableCGImage.init)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.inFlightIcons.remove(url)
                let image: NSImage
                if let cg = sendableImage?.image {
                    image = NSImage(cgImage: cg, size: NSSize(width: 27, height: 27))
                } else {
                    image = NSWorkspace.shared.icon(forFile: path)
                    image.size = NSSize(width: 27, height: 27)
                }
                self.icons.setObject(image, forKey: url as NSURL)
                self.applyLoadedIcon(image, for: url)
            }
        }
    }

    private func applyLoadedIcon(_ image: NSImage, for url: URL) {
        guard table.numberOfColumns > 0, table.numberOfRows > 0 else { return }
        let visibleRows = table.rows(in: table.visibleRect)
        guard visibleRows.length > 0 else { return }
        for row in visibleRows.location..<(visibleRows.location + visibleRows.length) {
            guard row >= 0, row < table.numberOfRows else { continue }
            if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? ResultCell,
               cell.representedURL == url {
                cell.updateIcon(image)
            }
        }
    }

    private func selectTableRow(_ index: Int) {
        guard isSelectableRow(index), index < table.numberOfRows else { return }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        if index == firstSelectableTableRow(), index > 0 {
            table.scrollRowToVisible(0)
        }
        table.scrollRowToVisible(index)
    }

    private func stepSelection(by delta: Int) {
        let selectableRows = tableItems.indices.filter { isSelectableRow($0) }
        guard !selectableRows.isEmpty else { return }
        if let currentPos = selectableRows.firstIndex(of: table.selectedRow) {
            let nextPos = (currentPos + delta + selectableRows.count) % selectableRows.count
            selectTableRow(selectableRows[nextPos])
        } else {
            let target = delta >= 0 ? selectableRows[0] : selectableRows[selectableRows.count - 1]
            selectTableRow(target)
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        flushScheduledSearchQuerySync()
        let pressed = event.modifierFlags.intersection(modifiers)
        if pressed == .command {
            if event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
                if !event.isARepeat { activate(tableRow: table.selectedRow, alternate: true) }
                return true
            }
            if let index = Self.quickOpenKeyCodes.firstIndex(of: event.keyCode) {
                if !event.isARepeat { activate(quickIndex: index, alternate: false) }
                return true
            }
            let hasTextSelectionOrMarked: Bool = if let editor = field.currentEditor() as? NSTextView {
                editor.hasMarkedText() || editor.selectedRange().length > 0
            } else {
                false
            }
            if event.keyCode == UInt16(kVK_ANSI_C),
               !hasTextSelectionOrMarked,
               tableItems.indices.contains(table.selectedRow),
               case .calculator(let result, _) = tableItems[table.selectedRow] {
                if !event.isARepeat {
                    copyCalculatorResult(result, dismissAfterCopy: false)
                }
                return true
            }
        }
        if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() { return false }
        switch event.keyCode {
        case UInt16(kVK_Escape) where pressed.isEmpty:
            dismiss()
        case UInt16(kVK_UpArrow) where pressed.isEmpty,
             UInt16(kVK_ANSI_P) where pressed == .control:
            stepSelection(by: -1)
        case UInt16(kVK_DownArrow) where pressed.isEmpty,
             UInt16(kVK_ANSI_N) where pressed == .control:
            stepSelection(by: 1)
        case UInt16(kVK_Tab) where pressed.isEmpty || pressed == .shift:
            stepSelection(by: pressed == .shift ? -1 : 1)
        case UInt16(kVK_UpArrow) where pressed == .command:
            if let first = firstSelectableTableRow() { selectTableRow(first) }
        case UInt16(kVK_DownArrow) where pressed == .command:
            if let last = lastSelectableTableRow() { selectTableRow(last) }
        case UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter):
            guard pressed.isEmpty else { return false }
            if !event.isARepeat { activate(tableRow: table.selectedRow, alternate: false) }
        default:
            return false
        }
        return true
    }

    @objc private func openClickedResult() {
        let alternate = NSApp.currentEvent?.modifierFlags.contains(.command) == true
        activate(tableRow: table.clickedRow, alternate: alternate)
    }

    private func activate(tableRow: Int, alternate: Bool) {
        guard tableItems.indices.contains(tableRow) else { return }
        switch tableItems[tableRow] {
        case .calculator(let result, _):
            if alternate {
                continueCalculating(with: result)
            } else {
                copyCalculatorResult(result, dismissAfterCopy: true)
            }
        case .app(let entry, _, _):
            open(entry: entry, reveal: alternate, rowDescription: "tableRow=\(tableRow)")
        case .sectionHeader:
            break
        }
    }

    private func activate(quickIndex: Int, alternate: Bool) {
        guard let row = tableRowIndex(forQuickIndex: quickIndex) else { return }
        activate(tableRow: row, alternate: alternate)
    }

    private func copyCalculatorResult(_ result: CalculatorResult, dismissAfterCopy: Bool) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(result.copyValue, forType: .string)
        CrashLogger.recordBreadcrumb("calculatorCopy(dismiss=\(dismissAfterCopy))")
        if dismissAfterCopy {
            dismiss()
            return
        }
        showCalculatorCopiedFeedback()
    }

    private func showCalculatorCopiedFeedback() {
        copyFeedbackTask?.cancel()
        setCalculatorCopiedFeedback(true)
        let session = searchSession
        copyFeedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled, let self, self.panel.isVisible, self.searchSession == session else { return }
            self.setCalculatorCopiedFeedback(false)
            self.copyFeedbackTask = nil
        }
    }

    private func setCalculatorCopiedFeedback(_ copied: Bool) {
        guard table.numberOfColumns > 0, table.numberOfRows > 0 else { return }
        for row in tableItems.indices {
            if case .calculator = tableItems[row],
               let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? CalculatorCell {
                cell.setCopiedFeedback(copied)
            }
        }
    }

    private func continueCalculating(with result: CalculatorResult) {
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() {
            editor.inputContext?.discardMarkedText()
            if editor.hasMarkedText() {
                editor.unmarkText()
            }
        }
        let nextText = "=\(result.copyValue)"
        field.stringValue = nextText
        focusSearchField()
        if let editor = field.currentEditor() as? NSTextView {
            editor.string = nextText
            let endLocation = (nextText as NSString).length
            editor.setSelectedRange(NSRange(location: endLocation, length: 0))
        }
        searchSyncScheduled = false
        syncSearchQuery()
        CrashLogger.recordBreadcrumb("calculatorContinue")
    }

    private func open(entry: AppEntry, reveal: Bool, rowDescription: String) {
        let request = self.request
        CrashLogger.recordBreadcrumb("open(\(rowDescription), reveal=\(reveal), apps=\(displayedApps.count))")
        guard FileManager.default.fileExists(atPath: entry.url.path) else {
            catalogDirty = true
            refreshApps()
            showFailure("找不到「\(entry.title)」")
            return
        }
        let workspace = NSWorkspace.shared
        if reveal {
            dismiss()
            workspace.activateFileViewerSelecting([entry.url])
            return
        }

        let session = searchSession
        guard openingSession != session else { return }
        openingSession = session
        dismiss()

        let remember = rememberKeywords
        let logger = log
        Self.openApplication(at: entry.url) { [weak self] error in
            Task { @MainActor [weak self] in
                if let error {
                    let description = error.localizedDescription
                    logger.error("Unable to open \(entry.title, privacy: .public): \(description, privacy: .private)")
                    CrashLogger.logDiagnostic("Unable to open app (\(entry.id)): \(description)")
                    NSSound.beep()
                    return
                }
                CrashLogger.recordBreadcrumb("openSucceeded(\(entry.id))")
                self?.didOpen(entry, request: request, rememberKeywords: remember)
            }
        }
    }

    private nonisolated static func openApplication(
        at url: URL,
        completion: @escaping @Sendable ((any Error)?) -> Void
    ) {
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
            completion(error)
        }
    }

    private func didOpen(_ entry: AppEntry, request: SearchRequest, rememberKeywords: Bool) {
        history.record(entry.id, for: request, rememberKeywords: rememberKeywords)
        persistHistory()
    }

    private func persistHistory() {
        let snapshot = history
        let targetURL = historyURL
        let logger = log
        persistenceQueue.async {
            do {
                try snapshot.save(to: targetURL)
            } catch {
                let description = error.localizedDescription
                logger.error("Unable to save search history: \(description, privacy: .private)")
                CrashLogger.logDiagnostic("Unable to save search history: \(description)")
            }
        }
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        setCommandHeld(event.modifierFlags.intersection(modifiers) == .command)
    }

    private func syncCommandModifierState() {
        setCommandHeld(NSEvent.modifierFlags.intersection(modifiers) == .command)
    }

    private func setCommandHeld(_ held: Bool) {
        guard held != isCommandHeld else { return }
        isCommandHeld = held
        guard table.numberOfColumns > 0, table.numberOfRows > 0 else { return }
        let visibleRows = table.rows(in: table.visibleRect)
        guard visibleRows.length > 0 else { return }
        for row in visibleRows.location..<(visibleRows.location + visibleRows.length) {
            guard row >= 0, row < table.numberOfRows else { continue }
            if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? any SelectableResultCell {
                cell.setCommandHeld(held)
            }
        }
    }

    private func showFailure(_ description: String) {
        resizeResults(message: description, isError: true)
        NSSound.beep()
    }
}

private final class SearchFieldEditor: NSTextView {
    var onTextChange: (@MainActor () -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            insertionPointColor = LampTheme.accent
        }
        return accepted
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        insertionPointColor = LampTheme.accent
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onTextChange?()
    }

    override func unmarkText() {
        super.unmarkText()
        onTextChange?()
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        onTextChange?()
    }
}

private final class SearchPanel: NSPanel {
    var handleKey: ((NSEvent) -> Bool)?
    var handleFlagsChanged: ((NSEvent) -> Void)?
    var surfaceRectProvider: (() -> NSRect)?
    var onClickOutsideSurface: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            if handleKey?(event) == true { return }
        case .flagsChanged:
            handleFlagsChanged?(event)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if let rect = surfaceRectProvider?(), !rect.contains(event.locationInWindow) {
                onClickOutsideSurface?()
                return
            }
        default:
            break
        }
        super.sendEvent(event)
    }
}

private final class PanelContainerView: NSView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

private final class PanelShadowView: NSView {
    var surfaceFrame: NSRect = .zero {
        didSet {
            if oldValue != surfaceFrame { needsDisplay = true }
        }
    }
    var cornerRadius: CGFloat = 16 {
        didSet {
            if oldValue != cornerRadius { needsDisplay = true }
        }
    }
    var maskImage: NSImage? {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !surfaceFrame.isEmpty,
              let maskImage,
              let context = NSGraphicsContext.current?.cgContext else { return }

        let casterRect = surfaceFrame.insetBy(dx: 0.5, dy: 0.5)
        guard !casterRect.isEmpty else { return }

        let isDark = effectiveAppearance.isDark
        let ambientAlpha: CGFloat = isDark ? 0.44 : 0.20
        let contactAlpha: CGFloat = isDark ? 0.28 : 0.12

        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -10),
            blur: 24,
            color: NSColor.black.withAlphaComponent(ambientAlpha).cgColor
        )
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        maskImage.draw(in: casterRect, from: .zero, operation: .sourceOver, fraction: 1)
        context.endTransparencyLayer()
        context.restoreGState()

        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -2),
            blur: 6,
            color: NSColor.black.withAlphaComponent(contactAlpha).cgColor
        )
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        maskImage.draw(in: casterRect, from: .zero, operation: .sourceOver, fraction: 1)
        context.endTransparencyLayer()
        context.restoreGState()

        maskImage.draw(in: surfaceFrame, from: .zero, operation: .destinationOut, fraction: 1)
    }
}

private final class PanelSurfaceView: NSVisualEffectView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorderColor()
    }

    func updateBorderColor() {
        wantsLayer = true
        layer?.borderWidth = 1
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = LampTheme.panelBorder.cgColor
        }
    }
}

private final class BadgeView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = LampTheme.badgeBackground.cgColor
            layer?.borderColor = LampTheme.badgeBorder.cgColor
        }
    }
}

private final class NonFocusingTableView: NSTableView {
    private var hoverTrackingArea: NSTrackingArea?
    private var hoveredRow = -1
    var canHoverRow: ((Int) -> Bool)?

    override var acceptsFirstResponder: Bool { false }

    override func reloadData() {
        clearHover()
        super.reloadData()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        setHoveredRow(row(at: point))
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
    }

    func clearHover() {
        setHoveredRow(-1)
    }

    private func setHoveredRow(_ nextRow: Int) {
        let resolvedRow = (nextRow >= 0 && (canHoverRow?(nextRow) ?? true)) ? nextRow : -1
        guard resolvedRow != hoveredRow else { return }
        if hoveredRow >= 0, hoveredRow < numberOfRows,
           let previous = rowView(atRow: hoveredRow, makeIfNecessary: false) as? ResultRow {
            previous.isHovered = false
        }
        hoveredRow = resolvedRow
        if hoveredRow >= 0, hoveredRow < numberOfRows,
           let current = rowView(atRow: hoveredRow, makeIfNecessary: false) as? ResultRow {
            current.isHovered = true
        }
    }
}

private final class SectionHeaderRow: NSTableRowView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        selectionHighlightStyle = .none
    }

    required init?(coder: NSCoder) { nil }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {}
}

private final class SectionHeaderCell: NSTableCellView {
    private let separator = NSBox()
    private let titleLabel = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)

        separator.boxType = .separator
        separator.isHidden = true

        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        for view in [separator, titleLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            separator.heightAnchor.constraint(equalToConstant: 1),

            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(title: String, showsTopDivider: Bool) {
        titleLabel.stringValue = title
        separator.isHidden = !showsTopDivider
    }
}

@MainActor
private protocol SelectableResultCell: AnyObject {
    func setSelected(_ selected: Bool)
    func setCommandHeld(_ held: Bool)
}

private final class ResultRow: NSTableRowView {
    var isHovered = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override var isSelected: Bool {
        didSet {
            if oldValue != isSelected {
                needsDisplay = true
                if numberOfColumns > 0, let cell = view(atColumn: 0) as? any SelectableResultCell {
                    cell.setSelected(isSelected)
                }
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard !isSelected, isHovered else { return }
        let highlight = bounds.insetBy(dx: 8, dy: 1)
        LampTheme.hoverFill.setFill()
        NSBezierPath(roundedRect: highlight, xRadius: 9, yRadius: 9).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let highlight = bounds.insetBy(dx: 8, dy: 1)
        LampTheme.selectionFill.setFill()
        NSBezierPath(roundedRect: highlight, xRadius: 9, yRadius: 9).fill()
        LampTheme.accent.setFill()
        let markerHeight = min(24, max(16, highlight.height * 0.40))
        let marker = NSRect(x: highlight.minX + 3, y: highlight.midY - markerHeight / 2, width: 2.5, height: markerHeight)
        NSBezierPath(roundedRect: marker, xRadius: 1.25, yRadius: 1.25).fill()
    }
}

private final class ResultCell: NSTableCellView, SelectableResultCell {
    private static let titleParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    private static let detailParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        return style
    }()

    private let iconSlot = NSView()
    private let iconPlaceholder = NSView()
    private let icon = NSImageView()
    private let runningDot = NSView()
    private let name = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let actionHintLabel = NSTextField(labelWithString: "在访达中显示")
    private let keycap = KeycapView(size: .compact)
    private lazy var textStack = NSStackView(views: [name, detailLabel])
    private lazy var trailingStack = NSStackView(views: [actionHintLabel, keycap])

    private(set) var representedURL: URL?
    private var rowIndex = -1
    private var isSelectedState = false
    private var isCommandHeldState = false

    init() {
        super.init(frame: .zero)

        iconPlaceholder.wantsLayer = true
        iconPlaceholder.layer?.cornerRadius = 6.5
        iconPlaceholder.layer?.cornerCurve = .continuous

        icon.imageScaling = .scaleProportionallyUpOrDown

        runningDot.wantsLayer = true
        runningDot.layer?.cornerRadius = 1.75
        runningDot.isHidden = true

        name.font = .systemFont(ofSize: 15, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        name.allowsDefaultTighteningForTruncation = true
        name.setContentHuggingPriority(.defaultLow + 1, for: .horizontal)
        name.setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)

        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.isHidden = true

        actionHintLabel.font = .systemFont(ofSize: 11, weight: .regular)
        actionHintLabel.textColor = .secondaryLabelColor
        actionHintLabel.setContentHuggingPriority(.required, for: .horizontal)
        actionHintLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionHintLabel.isHidden = true

        textStack.orientation = .horizontal
        textStack.alignment = .firstBaseline
        textStack.spacing = 6

        trailingStack.orientation = .horizontal
        trailingStack.alignment = .centerY
        trailingStack.spacing = 6
        trailingStack.setContentHuggingPriority(.required, for: .horizontal)
        trailingStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        for view in [iconPlaceholder, icon] {
            view.translatesAutoresizingMaskIntoConstraints = false
            iconSlot.addSubview(view)
        }
        for view in [iconSlot, runningDot, textStack, trailingStack] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        imageView = icon
        textField = name
        NSLayoutConstraint.activate([
            iconSlot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16.5),
            iconSlot.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),
            iconSlot.widthAnchor.constraint(equalToConstant: 27),
            iconSlot.heightAnchor.constraint(equalToConstant: 27),

            iconPlaceholder.topAnchor.constraint(equalTo: iconSlot.topAnchor),
            iconPlaceholder.bottomAnchor.constraint(equalTo: iconSlot.bottomAnchor),
            iconPlaceholder.leadingAnchor.constraint(equalTo: iconSlot.leadingAnchor),
            iconPlaceholder.trailingAnchor.constraint(equalTo: iconSlot.trailingAnchor),

            icon.topAnchor.constraint(equalTo: iconSlot.topAnchor),
            icon.bottomAnchor.constraint(equalTo: iconSlot.bottomAnchor),
            icon.leadingAnchor.constraint(equalTo: iconSlot.leadingAnchor),
            icon.trailingAnchor.constraint(equalTo: iconSlot.trailingAnchor),

            runningDot.centerXAnchor.constraint(equalTo: iconSlot.centerXAnchor),
            runningDot.topAnchor.constraint(equalTo: iconSlot.bottomAnchor, constant: 2),
            runningDot.widthAnchor.constraint(equalToConstant: 3.5),
            runningDot.heightAnchor.constraint(equalToConstant: 3.5),

            trailingStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            trailingStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 58),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingStack.leadingAnchor, constant: -10),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        updateLayerColors()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerColors()
    }

    func configure(
        name title: String,
        highlight: MatchHighlight,
        detail: String?,
        rowIndex: Int,
        isSelected: Bool,
        isCommandHeld: Bool,
        isRunning: Bool,
        icon image: NSImage?,
        url: URL
    ) {
        representedURL = url
        icon.image = image
        iconPlaceholder.isHidden = image != nil
        runningDot.isHidden = !isRunning
        applyAttributedTitle(title, ranges: highlight.titleRanges)
        applyDetail(detail, highlight: highlight)
        self.rowIndex = rowIndex
        self.isSelectedState = isSelected
        self.isCommandHeldState = isCommandHeld
        updateKeycap()
    }

    func updateIcon(_ image: NSImage) {
        icon.image = image
        iconPlaceholder.isHidden = true
    }

    func setRunning(_ running: Bool) {
        runningDot.isHidden = !running
    }

    func setSelected(_ selected: Bool) {
        guard isSelectedState != selected else { return }
        isSelectedState = selected
        updateKeycap()
    }

    func setCommandHeld(_ held: Bool) {
        guard isCommandHeldState != held else { return }
        isCommandHeldState = held
        updateKeycap()
    }

    private func updateKeycap() {
        actionHintLabel.isHidden = !(isSelectedState && isCommandHeldState)
        if isSelectedState {
            keycap.configure(
                text: isCommandHeldState ? "⌘↩" : "↩",
                style: isCommandHeldState ? .accent : .prominent
            )
            keycap.isHidden = false
        } else if rowIndex >= 0 && rowIndex < 9 {
            keycap.configure(
                text: "⌘\(rowIndex + 1)",
                style: isCommandHeldState ? .accent : .muted
            )
            keycap.isHidden = false
        } else {
            keycap.isHidden = true
        }
    }

    private func applyAttributedTitle(_ title: String, ranges: [NSRange]) {
        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: Self.titleParagraphStyle,
        ]
        guard !ranges.isEmpty else {
            name.attributedStringValue = NSAttributedString(string: title, attributes: baseAttributes)
            return
        }
        let attributed = NSMutableAttributedString(string: title, attributes: baseAttributes)
        let length = (title as NSString).length
        let highlightAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: LampTheme.matchHighlightText,
        ]
        for range in ranges where range.location >= 0 && range.location + range.length <= length {
            attributed.addAttributes(highlightAttributes, range: range)
        }
        name.attributedStringValue = attributed
    }

    private func applyDetail(_ detail: String?, highlight: MatchHighlight) {
        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: Self.detailParagraphStyle,
        ]
        if let detail {
            detailLabel.attributedStringValue = NSAttributedString(string: detail, attributes: baseAttributes)
            detailLabel.isHidden = false
            return
        }
        guard let alias = highlight.matchedAlias else {
            detailLabel.attributedStringValue = NSAttributedString(string: "", attributes: baseAttributes)
            detailLabel.isHidden = true
            return
        }
        let attributed = NSMutableAttributedString(string: alias, attributes: baseAttributes)
        let length = (alias as NSString).length
        let highlightAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ]
        for range in highlight.aliasRanges where range.location >= 0 && range.location + range.length <= length {
            attributed.addAttributes(highlightAttributes, range: range)
        }
        detailLabel.attributedStringValue = attributed
        detailLabel.isHidden = false
    }

    private func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            iconPlaceholder.layer?.backgroundColor = LampTheme.iconPlaceholderFill.cgColor
            runningDot.layer?.backgroundColor = LampTheme.runningDot.cgColor
        }
    }
}

private final class CalculatorCell: NSTableCellView, SelectableResultCell {
    private let badgeView = NSView()
    private let badgeSymbol = NSImageView()
    private let valueLabel = NSTextField(labelWithString: "")
    private let expressionLabel = NSTextField(labelWithString: "")
    private let actionHintLabel = NSTextField(labelWithString: "")
    private let keycap = KeycapView(size: .compact)
    private lazy var textStack = NSStackView(views: [valueLabel, expressionLabel])
    private lazy var trailingStack = NSStackView(views: [actionHintLabel, keycap])

    private var rowIndex = -1
    private var isSelectedState = false
    private var isCommandHeldState = false
    private var isCopiedFeedback = false

    init() {
        super.init(frame: .zero)

        badgeView.wantsLayer = true
        badgeView.layer?.cornerRadius = 8
        badgeView.layer?.cornerCurve = .continuous
        badgeView.layer?.borderWidth = 1

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        badgeSymbol.image = NSImage(systemSymbolName: "equal", accessibilityDescription: "计算结果")?
            .withSymbolConfiguration(symbolConfig)
        badgeSymbol.contentTintColor = LampTheme.accent
        badgeSymbol.imageScaling = .scaleNone

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 22, weight: .semibold)
        valueLabel.textColor = .labelColor
        valueLabel.lineBreakMode = .byTruncatingMiddle
        valueLabel.allowsDefaultTighteningForTruncation = true
        valueLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        expressionLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        expressionLabel.textColor = .secondaryLabelColor
        expressionLabel.lineBreakMode = .byTruncatingMiddle
        expressionLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        expressionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        actionHintLabel.font = .systemFont(ofSize: 11, weight: .regular)
        actionHintLabel.textColor = .secondaryLabelColor
        actionHintLabel.setContentHuggingPriority(.required, for: .horizontal)
        actionHintLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionHintLabel.isHidden = true

        trailingStack.orientation = .horizontal
        trailingStack.alignment = .centerY
        trailingStack.spacing = 6
        trailingStack.setContentHuggingPriority(.required, for: .horizontal)
        trailingStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        badgeSymbol.translatesAutoresizingMaskIntoConstraints = false
        badgeView.addSubview(badgeSymbol)

        for view in [badgeView, textStack, trailingStack] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        textField = valueLabel

        NSLayoutConstraint.activate([
            badgeView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            badgeView.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeView.widthAnchor.constraint(equalToConstant: 32),
            badgeView.heightAnchor.constraint(equalTo: badgeView.widthAnchor),

            badgeSymbol.centerXAnchor.constraint(equalTo: badgeView.centerXAnchor),
            badgeSymbol.centerYAnchor.constraint(equalTo: badgeView.centerYAnchor),

            trailingStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            trailingStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 58),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingStack.leadingAnchor, constant: -12),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        updateLayerColors()
    }

    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
        super.prepareForReuse()
        isCopiedFeedback = false
        isSelectedState = false
        isCommandHeldState = false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerColors()
    }

    func configure(
        result: CalculatorResult,
        rowIndex: Int,
        isSelected: Bool,
        isCommandHeld: Bool
    ) {
        valueLabel.stringValue = result.displayValue
        valueLabel.toolTip = result.displayValue
        expressionLabel.stringValue = result.expression
        expressionLabel.toolTip = result.expression
        self.rowIndex = rowIndex
        self.isSelectedState = isSelected
        self.isCommandHeldState = isCommandHeld
        self.isCopiedFeedback = false
        updateTrailingState()
    }

    func setSelected(_ selected: Bool) {
        guard isSelectedState != selected else { return }
        isSelectedState = selected
        updateTrailingState()
    }

    func setCommandHeld(_ held: Bool) {
        guard isCommandHeldState != held else { return }
        isCommandHeldState = held
        updateTrailingState()
    }

    func setCopiedFeedback(_ copied: Bool) {
        guard isCopiedFeedback != copied else { return }
        isCopiedFeedback = copied
        updateTrailingState()
    }

    private func updateTrailingState() {
        if isCopiedFeedback {
            actionHintLabel.stringValue = "已复制"
            actionHintLabel.textColor = LampTheme.matchHighlightText
            actionHintLabel.isHidden = false
        } else if isSelectedState {
            actionHintLabel.stringValue = isCommandHeldState ? "填入输入框" : "复制"
            actionHintLabel.textColor = .secondaryLabelColor
            actionHintLabel.isHidden = false
        } else {
            actionHintLabel.isHidden = true
        }

        if isSelectedState {
            keycap.configure(
                text: isCommandHeldState ? "⌘↩" : "↩",
                style: isCommandHeldState ? .accent : .prominent
            )
            keycap.isHidden = false
        } else if rowIndex >= 0 && rowIndex < 9 {
            keycap.configure(
                text: "⌘\(rowIndex + 1)",
                style: isCommandHeldState ? .accent : .muted
            )
            keycap.isHidden = false
        } else {
            keycap.isHidden = true
        }
    }

    private func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            badgeView.layer?.backgroundColor = LampTheme.calculatorBadgeFill.cgColor
            badgeView.layer?.borderColor = LampTheme.calculatorBadgeBorder.cgColor
        }
    }
}
