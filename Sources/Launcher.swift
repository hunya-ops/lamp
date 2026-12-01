import AppKit
import Carbon
import OSLog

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

@MainActor
private final class Launcher: NSObject, NSApplicationDelegate, NSWindowDelegate,
        NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static let panelWidth: CGFloat = 560
    private static let searchHeight: CGFloat = 64

    private let title = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Lamp"
    private let log = Logger(subsystem: "local.frequent-search", category: "launcher")
    private let panel = SearchPanel(
        contentRect: NSRect(x: 0, y: 0, width: Launcher.panelWidth, height: Launcher.searchHeight),
        styleMask: [.borderless], backing: .buffered, defer: false
    )
    private let field = NSTextField(string: "")
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let divider = NSBox()
    private let notice = NSView()
    private let message = NSTextField(labelWithString: "")
    private lazy var noticeHeight = notice.heightAnchor.constraint(equalToConstant: 0)
    private let icons = NSCache<NSURL, NSImage>()
    private let modifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    private let historyURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.frequent-search", isDirectory: true)
        .appendingPathComponent("usage.json")
    private lazy var hotKey = GlobalHotKey { [weak self] in self?.toggle() }
    private var statusItem: NSStatusItem?
    private var shortcutItems: [NSMenuItem] = []
    private var history = UsageHistory()
    private var apps: [AppEntry] = []
    private var rows: [AppEntry] = []
    private var appLoad: Task<Void, Never>?
    private var catalogTime: Date?
    private var request = SearchRequest("")
    private var searchSession = 0
    private var waitingForActivation = false
    private var isOpening = false

    private var rememberKeywords: Bool { UserDefaults.standard.object(forKey: "rememberKeywords") as? Bool ?? true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        history = UsageHistory.load(from: historyURL)
        installEditMenu()
        configurePanel()
        configureStatusMenu()
        present()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        present()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard waitingForActivation else { return }
        waitingForActivation = false
        showKeyPanel()
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKey.uninstall()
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

        let surface = NSVisualEffectView()
        surface.material = .popover
        surface.state = .active
        surface.blendingMode = .behindWindow
        let cornerRadius: CGFloat = 17
        surface.maskImage = makeMaterialMask(radius: cornerRadius)
        surface.wantsLayer = true
        surface.layer?.cornerRadius = cornerRadius
        surface.layer?.masksToBounds = true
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
        table.doubleAction = #selector(openClickedResult)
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
        menu.addItem(withTitle: "打开 \(title)", action: #selector(openFromMenu), keyEquivalent: "").target = self
        let shortcut = menu.addItem(withTitle: "全局快捷键", action: nil, keyEquivalent: "")
        let choices = NSMenu()
        for key in Shortcut.allCases {
            let option = choices.addItem(withTitle: key.label, action: #selector(changeShortcut(_:)), keyEquivalent: "")
            option.target = self
            option.tag = key.rawValue
            shortcutItems.append(option)
        }
        shortcut.submenu = choices
        let preferences = menu.addItem(withTitle: "记住关键词选择", action: #selector(toggleLearning(_:)), keyEquivalent: "")
        preferences.target = self
        preferences.state = rememberKeywords ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 \(title)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
            .target = NSApp
        item.menu = menu
        statusItem = item

        let saved = Shortcut(rawValue: UserDefaults.standard.integer(forKey: "shortcut")) ?? .optionSpace
        if !hotKey.register(saved) { _ = hotKey.register(.optionShiftSpace) }
        updateShortcutMenu()
    }

    @objc private func openFromMenu() {
        // Let AppKit finish tracking the status menu before the panel takes keyboard focus.
        DispatchQueue.main.async { [weak self] in self?.present() }
    }

    @objc private func changeShortcut(_ sender: NSMenuItem) {
        guard let key = Shortcut(rawValue: sender.tag) else { return }
        if hotKey.register(key) {
            UserDefaults.standard.set(key.rawValue, forKey: "shortcut")
            updateShortcutMenu()
        } else {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "无法使用 \(key.label)"
            alert.informativeText = "请在系统设置的「键盘快捷键」中释放此组合键，或选用另一个快捷键。"
            alert.runModal()
        }
    }

    private func updateShortcutMenu() {
        for option in shortcutItems {
            option.state = option.tag == hotKey.current?.rawValue ? .on : .off
        }
        statusItem?.button?.toolTip = hotKey.current.map { "\(title)（\($0.label)）" } ?? title
    }

    @objc private func toggleLearning(_ sender: NSMenuItem) {
        let enabled = !rememberKeywords
        UserDefaults.standard.set(enabled, forKey: "rememberKeywords")
        sender.state = enabled ? .on : .off
        if panel.isVisible { updateResults() }
    }

    private func toggle() {
        if panel.isVisible { dismiss() } else { present() }
    }

    private func present() {
        if !panel.isVisible {
            searchSession += 1
            field.stringValue = ""
            request = SearchRequest("")
            updateResults()
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
                let visible = screen.visibleFrame
                let width = min(Self.panelWidth, visible.width - 32)
                let top = visible.maxY - min(145, visible.height / 5)
                panel.setFrame(NSRect(x: visible.midX - width / 2, y: top - Self.searchHeight,
                                      width: width, height: Self.searchHeight), display: false)
            }
        }
        waitingForActivation = !NSApp.isActive
        if waitingForActivation { NSApp.activate() }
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
        waitingForActivation = false
        guard panel.isVisible else { return }
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
    }

    private func refreshApps() {
        if appLoad != nil || catalogTime.map({ Date.now.timeIntervalSince($0) < 20 }) == true { return }
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleURL)
        let ownID = Bundle.main.bundleIdentifier
        let scan = Task.detached(priority: .userInitiated) { AppCatalog.load(running: running, excluding: ownID) }
        appLoad = Task { [weak self] in
            let apps = await scan.value
            guard let self else { return }
            self.apps = apps
            self.catalogTime = .now
            self.appLoad = nil
            if self.panel.isVisible { self.updateResults() }
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        request = SearchRequest(field.stringValue)
        updateResults()
    }

    private func updateResults() {
        rows = Array(ranked(apps, for: request, history: history, rememberKeywords: rememberKeywords).prefix(30))
        let emptyMessage: String?
        if request.term.isEmpty || !rows.isEmpty {
            emptyMessage = nil
        } else {
            emptyMessage = catalogTime == nil ? "正在查找应用…" : "未找到匹配的应用"
        }
        table.reloadData()
        resizeResults(message: emptyMessage)
        if !rows.isEmpty { selectRow(0) }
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
        frame.origin.y = frame.maxY - height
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
        let icon: NSImage
        if let cached = icons.object(forKey: entry.url as NSURL) {
            icon = cached
        } else {
            icon = NSWorkspace.shared.icon(forFile: entry.url.path)
            icons.setObject(icon, forKey: entry.url as NSURL)
        }
        cell.configure(name: entry.title, icon: icon)
        return cell
    }

    private func selectRow(_ index: Int) {
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() { return false }
        let pressed = event.modifierFlags.intersection(modifiers)
        switch event.keyCode {
        case UInt16(kVK_Escape) where pressed.isEmpty:
            dismiss()
        case UInt16(kVK_UpArrow) where pressed.isEmpty, UInt16(kVK_DownArrow) where pressed.isEmpty:
            if !rows.isEmpty {
                let step = event.keyCode == UInt16(kVK_UpArrow) ? -1 : 1
                let current = max(0, table.selectedRow)
                selectRow((current + step + rows.count) % rows.count)
            }
        case UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter):
            guard pressed.isEmpty || pressed == .command else { return false }
            if !event.isARepeat { open(row: table.selectedRow, reveal: pressed == .command) }
        default:
            return false
        }
        return true
    }

    @objc private func openClickedResult() {
        open(row: table.clickedRow, reveal: false)
    }

    private func open(row: Int, reveal: Bool) {
        guard rows.indices.contains(row), !isOpening else { return }
        let entry = rows[row]
        let request = self.request
        guard FileManager.default.fileExists(atPath: entry.url.path) else {
            showFailure("找不到「\(entry.title)」")
            return
        }
        let workspace = NSWorkspace.shared
        if reveal {
            didOpen(entry, request: request)
            dismiss()
            workspace.activateFileViewerSelecting([entry.url])
            return
        }

        let session = searchSession
        isOpening = true
        workspace.openApplication(at: entry.url, configuration: .init()) { [weak self] _, error in
            Task { @MainActor in
                guard let self else { return }
                self.isOpening = false
                if error == nil { self.didOpen(entry, request: request) }
                guard self.searchSession == session && self.panel.isVisible else { return }
                if error == nil { self.dismiss() } else { self.showFailure("无法打开「\(entry.title)」") }
            }
        }
    }

    private func didOpen(_ entry: AppEntry, request: SearchRequest) {
        history.record(entry.id, for: request, rememberKeywords: rememberKeywords)
        do {
            try history.save(to: historyURL)
        } catch {
            log.error("Unable to save search history: \(error.localizedDescription, privacy: .private)")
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

private final class ResultRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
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

    init() {
        super.init(frame: .zero)
        name.font = .systemFont(ofSize: 15, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [icon, name])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        imageView = icon
        textField = name
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 27),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(name title: String, icon image: NSImage) {
        icon.image = image
        name.stringValue = title
    }
}
