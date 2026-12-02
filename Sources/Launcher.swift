import AppKit
import Carbon
import OSLog
import ServiceManagement

@main
enum LampApplication {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let launcher = Launcher()
        app.delegate = launcher
        app.run()
        withExtendedLifetime(launcher) {}
    }
}

private struct SendableCGImage: @unchecked Sendable {
    let image: CGImage
}

@MainActor
private final class Launcher: NSObject, NSApplicationDelegate, NSWindowDelegate,
        NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private static let panelWidth: CGFloat = 560
    private static let searchHeight: CGFloat = 64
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
        contentRect: NSRect(x: 0, y: 0, width: Launcher.panelWidth, height: Launcher.searchHeight),
        styleMask: [.borderless], backing: .buffered, defer: false
    )
    private let field = NSTextField(string: "")
    private let table = NonFocusingTableView()
    private let scroll = NSScrollView()
    private let divider = NSBox()
    private let notice = NSView()
    private let message = NSTextField(labelWithString: "")
    private lazy var noticeHeight = notice.heightAnchor.constraint(equalToConstant: 0)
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
    private var rows: [AppEntry] = []
    private var duplicateTitles = Set<String>()
    private var inFlightIcons = Set<URL>()
    private var appLoad: Task<Void, Never>?
    private var activationTimeout: Task<Void, Never>?
    private var catalogWatcher: AppCatalogWatcher?
    private var workspaceObservers: [any NSObjectProtocol] = []
    private var catalogDirty = true
    private var catalogTime: Date?
    private var request = SearchRequest("")
    private var searchSession = 0
    private var openingSession: Int?
    private var waitingForActivation = false

    private var rememberKeywords: Bool { UserDefaults.standard.object(forKey: "rememberKeywords") as? Bool ?? true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        icons.countLimit = 256
        migrateLegacyDataIfNeeded()
        do {
            history = try UsageHistory.load(from: historyURL)
        } catch {
            log.error("Unable to load search history: \(error.localizedDescription, privacy: .private)")
            history = UsageHistory()
        }
        installEditMenu()
        configurePanel()
        configureStatusMenu()
        startObservingCatalog()
        present()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        present()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        hotKey.refreshPermissionIfNeeded()
        activationTimeout?.cancel()
        activationTimeout = nil
        guard waitingForActivation else { return }
        waitingForActivation = false
        showKeyPanel()
    }

    func applicationWillTerminate(_ notification: Notification) {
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

        let surface = PanelSurfaceView()
        surface.material = .popover
        surface.state = .active
        surface.blendingMode = .behindWindow
        let cornerRadius: CGFloat = 17
        surface.maskImage = makeMaterialMask(radius: cornerRadius)
        surface.wantsLayer = true
        surface.layer?.cornerRadius = cornerRadius
        surface.layer?.masksToBounds = true
        surface.updateBorderColor()
        panel.contentView = surface

        let badge = NSView()
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor(srgbRed: 0.16, green: 0.19, blue: 0.25, alpha: 1).cgColor
        badge.layer?.cornerRadius = 9
        let glyph = NSImageView(image: LampGlyph.image)
        glyph.contentTintColor = NSColor(srgbRed: 1, green: 0.79, blue: 0.49, alpha: 1)
        badge.addSubview(glyph)

        field.placeholderString = "搜索应用"
        field.setAccessibilityLabel("搜索应用")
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
        message.font = .systemFont(ofSize: 13)
        message.textColor = .secondaryLabelColor
        notice.isHidden = true
        notice.addSubview(message)

        for view in [header, scroll, divider, notice] {
            view.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(view)
        }
        for view in [badge, field, glyph, message] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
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
            field.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: notice.topAnchor),
            divider.centerYAnchor.constraint(equalTo: scroll.topAnchor),
            divider.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 14),
            divider.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -14),
            divider.heightAnchor.constraint(equalToConstant: 1),
            notice.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            notice.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            notice.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            noticeHeight,
            message.leadingAnchor.constraint(equalTo: notice.leadingAnchor, constant: 17),
            message.trailingAnchor.constraint(lessThanOrEqualTo: notice.trailingAnchor, constant: -17),
            message.centerYAnchor.constraint(equalTo: notice.centerYAnchor),
        ])
        panel.initialFirstResponder = field
    }

    private func makeMaterialMask(radius: CGFloat) -> NSImage {
        let side = 2 * radius + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { bounds in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        return mask
    }

    private func configureResultsTable() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("application"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.style = .inset
        table.backgroundColor = .clear
        table.rowHeight = 40
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.allowsMultipleSelection = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(openClickedResult)
        table.setAccessibilityLabel("应用搜索结果")

        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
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

    @objc private func openFromMenu() {
        // Let AppKit finish tracking the status menu before the panel takes keyboard focus.
        DispatchQueue.main.async { [weak self] in self?.present() }
    }

    @objc private func openShortcutRecorderFromMenu() {
        DispatchQueue.main.async { [weak self] in self?.openShortcutRecorder() }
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
        NSApp.activate()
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
        updateShortcutMenu()
        shortcutRecorder?.update(current: hotKey.desired, status: status)
    }

    private func updateShortcutMenu() {
        switch hotKey.status {
        case .active(let shortcut):
            shortcutMenuItem?.title = "快捷键：\(shortcut.label)…"
            statusItem?.button?.toolTip = "\(title)（\(shortcut.label)）"
        case .needsInputMonitoring(let shortcut):
            shortcutMenuItem?.title = "快捷键：\(shortcut.label)（待授权）…"
            statusItem?.button?.toolTip = "\(title)（\(shortcut.label)，需要输入监控权限）"
        case .failed:
            shortcutMenuItem?.title = "快捷键：未设置…"
            statusItem?.button?.toolTip = "\(title)（快捷键未注册，请在菜单中设置）"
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
            NSApp.activate()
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
        if !panel.isVisible {
            searchSession += 1
            openingSession = nil
            field.stringValue = ""
            request = SearchRequest("")
            updateResults()
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
                let visible = screen.visibleFrame
                let width = min(Self.panelWidth, visible.width - 32)
                let top = visible.maxY - min(145, visible.height / 5)
                panel.setFrame(
                    NSRect(x: visible.midX - width / 2, y: top - Self.searchHeight,
                           width: width, height: Self.searchHeight),
                    display: false
                )
            }
        }
        waitingForActivation = !NSApp.isActive
        activationTimeout?.cancel()
        if waitingForActivation {
            NSApp.activate()
            activationTimeout = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self else { return }
                self.waitingForActivation = false
                self.activationTimeout = nil
            }
        } else {
            activationTimeout = nil
        }
        showKeyPanel()
        refreshApps()
    }

    private func showKeyPanel() {
        panel.makeKeyAndOrderFront(nil)
        focusSearchField()
    }

    private func focusSearchField() {
        if let editor = field.currentEditor(), panel.firstResponder === editor { return }
        panel.makeFirstResponder(field)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        focusSearchField()
    }

    func windowDidResignKey(_ notification: Notification) {
        if !waitingForActivation { dismiss() }
    }

    private func dismiss() {
        activationTimeout?.cancel()
        activationTimeout = nil
        waitingForActivation = false
        openingSession = nil
        guard panel.isVisible else { return }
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
            if self.panel.isVisible { self.updateResults(preserveSelection: true) }
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        request = SearchRequest(field.stringValue)
        updateResults()
    }

    private func updateResults(preserveSelection: Bool = false) {
        let selectedID: String? = if preserveSelection, rows.indices.contains(table.selectedRow) {
            rows[table.selectedRow].id
        } else {
            nil
        }

        rows = Array(ranked(apps, for: request, history: history, rememberKeywords: rememberKeywords).prefix(30))
        var titleCounts: [String: Int] = [:]
        for entry in rows {
            titleCounts[entry.title, default: 0] += 1
        }
        duplicateTitles = Set(titleCounts.compactMap { $0.value > 1 ? $0.key : nil })

        let emptyMessage: String?
        if request.tokens.isEmpty || !rows.isEmpty {
            emptyMessage = nil
        } else {
            emptyMessage = catalogTime == nil ? "正在查找应用…" : "未找到匹配的应用"
        }
        table.reloadData()
        resizeResults(message: emptyMessage)
        if !rows.isEmpty {
            let targetRow = selectedID.flatMap { id in rows.firstIndex { $0.id == id } } ?? 0
            selectRow(targetRow)
        }
    }

    private func resizeResults(message text: String?) {
        message.stringValue = text ?? ""
        notice.isHidden = text == nil
        scroll.isHidden = rows.isEmpty
        noticeHeight.constant = text == nil ? 0 : 42
        let rowHeight = table.rowHeight + table.intercellSpacing.height
        let resultsHeight = rows.isEmpty ? 0 : CGFloat(min(rows.count, 7)) * rowHeight + 8
        let height = Self.searchHeight + resultsHeight + noticeHeight.constant
        divider.isHidden = height == Self.searchHeight

        var frame = panel.frame
        guard frame.height != height else { return }
        var originY = frame.maxY - height
        if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame {
            originY = max(visible.minY + 16, min(originY, visible.maxY - height))
        }
        frame.origin.y = originY
        frame.size.height = height
        panel.setFrame(frame, display: panel.isVisible)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        ResultRow()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("resultCell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? ResultCell ?? ResultCell()
        cell.identifier = identifier
        let entry = rows[row]
        let cachedIcon = icons.object(forKey: entry.url as NSURL)
        if cachedIcon == nil {
            requestIcon(for: entry.url)
        }
        let shortcut = row < 9 ? "⌘\(row + 1)" : nil
        cell.configure(
            name: entry.title,
            detail: disambiguationDetail(for: entry),
            shortcut: shortcut,
            icon: cachedIcon,
            url: entry.url
        )
        return cell
    }

    private func disambiguationDetail(for entry: AppEntry) -> String? {
        guard duplicateTitles.contains(entry.title) else { return nil }
        let filename = entry.url.deletingPathExtension().lastPathComponent
        let sameTitleRows = rows.filter { $0.title == entry.title }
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
        let visibleRows = table.rows(in: table.visibleRect)
        guard visibleRows.length > 0 else { return }
        for row in visibleRows.location..<(visibleRows.location + visibleRows.length) {
            if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? ResultCell,
               cell.representedURL == url {
                cell.updateIcon(image)
            }
        }
    }

    private func selectRow(_ index: Int) {
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    private func stepSelection(by delta: Int) {
        guard !rows.isEmpty else { return }
        let current = max(0, table.selectedRow)
        selectRow((current + delta + rows.count) % rows.count)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() { return false }
        let pressed = event.modifierFlags.intersection(modifiers)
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
            if !rows.isEmpty { selectRow(0) }
        case UInt16(kVK_DownArrow) where pressed == .command:
            if !rows.isEmpty { selectRow(rows.count - 1) }
        case UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter):
            guard pressed.isEmpty || pressed == .command else { return false }
            if !event.isARepeat { open(row: table.selectedRow, reveal: pressed == .command) }
        default:
            if pressed == .command, let index = Self.quickOpenKeyCodes.firstIndex(of: event.keyCode) {
                if !event.isARepeat { open(row: index, reveal: false) }
                return true
            }
            return false
        }
        return true
    }

    @objc private func openClickedResult() {
        let reveal = NSApp.currentEvent?.modifierFlags.contains(.command) == true
        open(row: table.clickedRow, reveal: reveal)
    }

    private func open(row: Int, reveal: Bool) {
        guard rows.indices.contains(row) else { return }
        let entry = rows[row]
        let request = self.request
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
        workspace.openApplication(at: entry.url, configuration: .init()) { [weak self] _, error in
            Task { @MainActor [weak self] in
                if let error {
                    logger.error("Unable to open \(entry.title, privacy: .public): \(error.localizedDescription, privacy: .private)")
                    NSSound.beep()
                    return
                }
                self?.didOpen(entry, request: request, rememberKeywords: remember)
            }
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
                logger.error("Unable to save search history: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    private func showFailure(_ description: String) {
        resizeResults(message: description)
        NSSound.beep()
    }
}

private final class SearchPanel: NSPanel {
    var handleKey: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && handleKey?(event) == true { return }
        super.sendEvent(event)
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
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        }
    }
}

private final class NonFocusingTableView: NSTableView {
    override var acceptsFirstResponder: Bool { false }
}

private final class ResultRow: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let highlight = bounds.insetBy(dx: 3, dy: 2)
        NSColor.systemOrange.withAlphaComponent(0.15).setFill()
        NSBezierPath(roundedRect: highlight, xRadius: 8, yRadius: 8).fill()
        NSColor.systemOrange.setFill()
        let marker = NSRect(x: highlight.minX + 2, y: highlight.midY - 7, width: 2, height: 14)
        NSBezierPath(roundedRect: marker, xRadius: 1, yRadius: 1).fill()
    }
}

private final class ResultCell: NSTableCellView {
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let shortcutLabel = NSTextField(labelWithString: "")
    private let spacer = NSView()
    private(set) var representedURL: URL?

    init() {
        super.init(frame: .zero)

        name.font = .systemFont(ofSize: 15, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        name.setContentHuggingPriority(.defaultLow + 1, for: .horizontal)
        name.setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)

        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.isHidden = true

        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        shortcutLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        shortcutLabel.textColor = .tertiaryLabelColor
        shortcutLabel.alignment = .right
        shortcutLabel.setContentHuggingPriority(.required, for: .horizontal)
        shortcutLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        shortcutLabel.isHidden = true

        let row = NSStackView(views: [icon, name, detailLabel, spacer, shortcutLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.setCustomSpacing(10, after: icon)
        row.setCustomSpacing(6, after: name)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        imageView = icon
        textField = name
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 27),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(name title: String, detail: String?, shortcut: String?, icon image: NSImage?, url: URL) {
        representedURL = url
        icon.image = image
        name.stringValue = title
        detailLabel.stringValue = detail ?? ""
        detailLabel.isHidden = detail == nil
        shortcutLabel.stringValue = shortcut ?? ""
        shortcutLabel.isHidden = shortcut == nil
    }

    func updateIcon(_ image: NSImage) {
        icon.image = image
    }
}
