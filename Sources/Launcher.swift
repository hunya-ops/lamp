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
    private let title = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Lamp"
    private let log = Logger(subsystem: "local.frequent-search", category: "launcher")
    private let fileSearch = FileSearch()
    private let panel = SearchPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 450),
                                    styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
    private let field = NSTextField(string: "")
    private let table = NSTableView()
    private let message = NSTextField(labelWithString: "")
    private let help = NSTextField(labelWithString: "")
    private let icons = NSCache<NSURL, NSImage>()
    private let modifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    private let historyURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.frequent-search", isDirectory: true)
        .appendingPathComponent("usage.json")
    private lazy var mode = NSSegmentedControl(labels: ["应用", "文件", "内容"], trackingMode: .selectOne,
                                               target: self, action: #selector(changeMode))
    private lazy var hotKey = GlobalHotKey { [weak self] in self?.toggle() }
    private var statusItem: NSStatusItem?
    private var shortcutItems: [NSMenuItem] = []
    private var history = UsageHistory()
    private var apps: [SearchEntry] = []
    private var candidates: [SearchEntry] = []
    private var rows: [SearchEntry] = []
    private var appLoad: Task<Void, Never>?
    private var catalogTime: Date?
    private var request = SearchRequest("")
    private var searchSession = 0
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

    func applicationWillTerminate(_ notification: Notification) {
        hotKey.uninstall()
    }

    private func configurePanel() {
        panel.title = title
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        panel.handleKey = { [weak self] event in self?.handleKey(event) ?? false }

        mode.selectedSegment = 0
        mode.setAccessibilityLabel("搜索范围")
        mode.setContentHuggingPriority(.required, for: .vertical)

        field.delegate = self
        field.font = .systemFont(ofSize: 21, weight: .medium)
        field.usesSingleLineMode = true
        field.bezelStyle = .roundedBezel
        field.setAccessibilityLabel("搜索")

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("result"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.style = .inset
        table.rowHeight = 38
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.allowsMultipleSelection = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openClickedResult)
        table.setAccessibilityLabel("搜索结果")

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let results = NSView()
        results.addSubview(scroll)
        message.font = .systemFont(ofSize: 13)
        message.textColor = .secondaryLabelColor
        message.translatesAutoresizingMaskIntoConstraints = false
        results.addSubview(message)

        help.font = .systemFont(ofSize: 11)
        help.textColor = .secondaryLabelColor
        help.setContentHuggingPriority(.required, for: .vertical)

        let stack = NSStackView(views: [mode, field, results, help])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        panel.contentView = content
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -13),
            field.widthAnchor.constraint(equalTo: stack.widthAnchor),
            field.heightAnchor.constraint(equalToConstant: 38),
            results.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.leadingAnchor.constraint(equalTo: results.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: results.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: results.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: results.bottomAnchor),
            message.centerXAnchor.constraint(equalTo: results.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: results.centerYAnchor),
        ])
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
        item.button?.image = NSImage(systemSymbolName: "lamp.desk", accessibilityDescription: title)
            ?? NSImage(systemSymbolName: "magnifyingglass.circle", accessibilityDescription: title)
        item.button?.setAccessibilityLabel(title)
        item.button?.toolTip = title
        let menu = NSMenu()
        menu.addItem(withTitle: "打开 \(title)", action: #selector(present), keyEquivalent: "").target = self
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
        if panel.isVisible { showCandidates() }
    }

    private func toggle() {
        if panel.isVisible { dismiss() } else { present() }
    }

    @objc private func present() {
        if !panel.isVisible {
            searchSession += 1
            field.stringValue = ""
            updateResults()
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
                let visible = screen.visibleFrame
                panel.setFrameOrigin(NSPoint(x: visible.midX - panel.frame.width / 2,
                                             y: max(visible.minY, visible.maxY - panel.frame.height - 108)))
            }
        }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        refreshApps()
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
            if self.panel.isVisible && self.request.mode == .apps {
                self.candidates = apps
                self.showCandidates()
            }
        }
    }

    private func dismiss() {
        fileSearch.cancel()
        panel.orderOut(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        dismiss()
        return false
    }

    func windowDidResignKey(_ notification: Notification) {
        if panel.isVisible { dismiss() }
    }

    @objc private func changeMode() {
        let prefix = ["", " ", "in "][mode.selectedSegment]
        field.stringValue = prefix + SearchRequest(field.stringValue).term
        panel.makeFirstResponder(field)
        if let editor = field.currentEditor() as? NSTextView {
            editor.setSelectedRange(NSRange(location: field.stringValue.utf16.count, length: 0))
        }
        updateResults()
    }

    func controlTextDidChange(_ notification: Notification) {
        updateResults()
    }

    private func updateResults() {
        request = SearchRequest(field.stringValue)
        switch request.mode {
        case .apps:
            fileSearch.cancel()
            mode.selectedSegment = 0
            field.placeholderString = "搜索应用名称或首字母"
            candidates = apps
        case .files, .reveal:
            mode.selectedSegment = 1
            field.placeholderString = "搜索文件名"
            candidates = []
        case .contents:
            mode.selectedSegment = 2
            field.placeholderString = "搜索文件内容"
            candidates = []
        }
        help.stringValue = request.mode == .reveal ? "↑↓ 选择    ↩ 在访达中显示    esc 关闭"
            : "↑↓ 选择    ↩ 打开    ⌘↩ 在访达中显示    esc 关闭"
        if request.mode == .apps {
            showCandidates(message: catalogTime == nil ? "正在查找应用…" : nil)
        } else if request.term.isEmpty {
            fileSearch.cancel()
            showCandidates(message: request.mode == .contents ? "输入内容关键词" : "输入文件名")
        } else {
            showCandidates(message: "正在搜索…")
            fileSearch.run(request) { [weak self] result in
                self?.candidates = result.entries
                self?.showCandidates(message: result.message)
            }
        }
    }

    private func showCandidates(message emptyText: String? = nil) {
        rows = Array(ranked(candidates, for: request, history: history, rememberKeywords: rememberKeywords).prefix(30))
        table.reloadData()
        message.stringValue = emptyText ?? "没有匹配的结果"
        message.isHidden = !rows.isEmpty
        if !rows.isEmpty { selectRow(0) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("searchResult")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? ResultCell ?? ResultCell()
        cell.identifier = identifier
        let row = rows[row]
        let icon: NSImage
        if let cached = icons.object(forKey: row.url as NSURL) {
            icon = cached
        } else {
            icon = NSWorkspace.shared.icon(forFile: row.url.path)
            icons.setObject(icon, forKey: row.url as NSURL)
        }
        cell.configure(row, icon: icon)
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
            if !event.isARepeat { open(row: table.selectedRow, reveal: pressed == .command || request.mode == .reveal) }
        default:
            return false
        }
        return true
    }

    @objc private func openClickedResult() {
        open(row: table.clickedRow, reveal: request.mode == .reveal)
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
            workspace.activateFileViewerSelecting([entry.url])
            didOpen(entry, request: request)
            dismiss()
        } else if entry.isApp {
            let session = searchSession
            isOpening = true
            workspace.openApplication(at: entry.url, configuration: .init()) { [weak self] _, error in
                Task { @MainActor in
                    guard let self else { return }
                    self.isOpening = false
                    if error == nil { self.didOpen(entry, request: request) }
                    guard self.searchSession == session else { return }
                    if error == nil { self.dismiss() } else { self.showFailure("无法打开「\(entry.title)」") }
                }
            }
        } else if workspace.open(entry.url) {
            didOpen(entry, request: request)
            dismiss()
        } else {
            showFailure("无法打开「\(entry.title)」")
        }
    }

    private func didOpen(_ entry: SearchEntry, request: SearchRequest) {
        history.record(entry.id, for: request, rememberKeywords: rememberKeywords)
        do {
            try history.save(to: historyURL)
        } catch {
            log.error("Unable to save search history: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func showFailure(_ description: String) {
        help.stringValue = description
        NSSound.beep()
    }
}

private final class SearchPanel: NSPanel {
    var handleKey: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && handleKey?(event) == true { return }
        super.sendEvent(event)
    }
}

private final class ResultCell: NSTableCellView {
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let path = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        name.font = .systemFont(ofSize: 14, weight: .medium)
        path.font = .systemFont(ofSize: 10)
        path.textColor = .secondaryLabelColor
        for label in [name, path] {
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let labels = NSStackView(views: [name, path])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1
        let row = NSStackView(views: [icon, labels])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        imageView = icon
        textField = name
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 26),
            icon.heightAnchor.constraint(equalToConstant: 26),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ entry: SearchEntry, icon image: NSImage) {
        icon.image = image
        name.stringValue = entry.title
        path.stringValue = entry.pathHint ?? ""
        path.isHidden = entry.pathHint == nil
        toolTip = entry.pathHint.map { _ in entry.url.path }
    }
}
