import AppKit

final class SearchFieldEditor: NSTextView {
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

final class SearchPanel: NSPanel {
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

final class PanelContainerView: NSView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

final class PanelShadowView: NSView {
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

final class PanelSurfaceView: NSVisualEffectView {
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

final class BadgeView: NSView {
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

final class NonFocusingTableView: NSTableView {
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

final class SectionHeaderRow: NSTableRowView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        selectionHighlightStyle = .none
    }

    required init?(coder: NSCoder) { nil }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {}
}

final class SectionHeaderCell: NSTableCellView {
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
protocol SelectableResultCell: AnyObject {
    func setSelected(_ selected: Bool)
    func setCommandHeld(_ held: Bool)
}

final class ResultRow: NSTableRowView {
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

final class ResultCell: NSTableCellView, SelectableResultCell {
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

final class CalculatorCell: NSTableCellView, SelectableResultCell {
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
