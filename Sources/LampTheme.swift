import AppKit

extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}

@MainActor
enum LampTheme {
    static let accent = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 0.96, green: 0.72, blue: 0.34, alpha: 1)
            : NSColor(srgbRed: 0.85, green: 0.47, blue: 0.02, alpha: 1)
    }

    static let matchHighlightText = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 1.0, green: 0.82, blue: 0.52, alpha: 1)
            : NSColor(srgbRed: 0.66, green: 0.31, blue: 0.0, alpha: 1)
    }

    static let selectionFill = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 1.0, green: 0.78, blue: 0.45, alpha: 0.16)
            : NSColor(srgbRed: 0.85, green: 0.47, blue: 0.02, alpha: 0.12)
    }

    static let hoverFill = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.06)
            : NSColor.black.withAlphaComponent(0.045)
    }

    static let runningDot = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 1.0, green: 0.80, blue: 0.49, alpha: 0.92)
            : NSColor(srgbRed: 0.85, green: 0.47, blue: 0.02, alpha: 0.85)
    }

    static let badgeBackground = NSColor(srgbRed: 0.16, green: 0.19, blue: 0.25, alpha: 1)
    static let badgeGlyph = NSColor(srgbRed: 1, green: 0.79, blue: 0.49, alpha: 1)

    static let badgeBorder = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.14)
            : NSColor.black.withAlphaComponent(0.08)
    }

    static let calculatorBadgeFill = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 1.0, green: 0.78, blue: 0.45, alpha: 0.16)
            : NSColor(srgbRed: 0.85, green: 0.47, blue: 0.02, alpha: 0.12)
    }

    static let calculatorBadgeBorder = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 0.96, green: 0.72, blue: 0.34, alpha: 0.32)
            : NSColor(srgbRed: 0.85, green: 0.47, blue: 0.02, alpha: 0.26)
    }

    static let panelBorder = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.14)
            : NSColor.black.withAlphaComponent(0.10)
    }

    static let iconPlaceholderFill = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.07)
            : NSColor.black.withAlphaComponent(0.05)
    }

    static let recorderIdleFill = NSColor.controlBackgroundColor

    static let recorderHoverFill = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.07)
            : NSColor.black.withAlphaComponent(0.03)
    }

    static let recorderIdleBorder = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.14)
            : NSColor.black.withAlphaComponent(0.14)
    }

    static let recorderHoverBorder = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.24)
            : NSColor.black.withAlphaComponent(0.24)
    }

    static let recorderActiveFill = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 1.0, green: 0.78, blue: 0.45, alpha: 0.12)
            : NSColor(srgbRed: 0.85, green: 0.47, blue: 0.02, alpha: 0.09)
    }

    static let recorderActiveBorder = accent

    private static let keycapMutedFill = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.05)
            : NSColor.black.withAlphaComponent(0.04)
    }

    private static let keycapMutedBorder = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.10)
            : NSColor.black.withAlphaComponent(0.09)
    }

    private static let keycapProminentFill = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.10)
            : NSColor.black.withAlphaComponent(0.06)
    }

    private static let keycapProminentBorder = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.white.withAlphaComponent(0.18)
            : NSColor.black.withAlphaComponent(0.14)
    }

    private static let keycapAccentFill = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 1.0, green: 0.78, blue: 0.45, alpha: 0.20)
            : NSColor(srgbRed: 0.85, green: 0.47, blue: 0.02, alpha: 0.14)
    }

    private static let keycapAccentBorder = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 0.96, green: 0.72, blue: 0.34, alpha: 0.55)
            : NSColor(srgbRed: 0.85, green: 0.47, blue: 0.02, alpha: 0.55)
    }

    static func keycapColors(for style: KeycapView.Style) -> (fill: NSColor, border: NSColor, text: NSColor) {
        switch style {
        case .muted:
            (keycapMutedFill, keycapMutedBorder, .tertiaryLabelColor)
        case .prominent:
            (keycapProminentFill, keycapProminentBorder, .labelColor)
        case .accent:
            (keycapAccentFill, keycapAccentBorder, matchHighlightText)
        }
    }
}

@MainActor
final class KeycapView: NSView {
    enum Style: Sendable {
        case muted
        case prominent
        case accent
    }

    enum Size: Sendable {
        case compact
        case regular
    }

    private let label = NSTextField(labelWithString: "")
    private let size: Size
    private var style: Style = .muted

    init(size: Size) {
        self.size = size
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = size == .compact ? 5 : 6
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        label.font = size == .compact
            ? .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            : .systemFont(ofSize: 13, weight: .medium)
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(label)

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)

        let height: CGFloat = size == .compact ? 20 : 26
        let minWidth: CGFloat = size == .compact ? 22 : 28
        let horizontalPadding: CGFloat = size == .compact ? 6 : 8
        let widthHug = widthAnchor.constraint(equalToConstant: minWidth)
        widthHug.priority = .defaultHigh

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth),
            widthHug,
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: horizontalPadding),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -horizontalPadding),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    func configure(text: String, style: Style) {
        label.stringValue = text
        self.style = style
        updateAppearance()
    }

    private func updateAppearance() {
        let colors = LampTheme.keycapColors(for: style)
        label.textColor = colors.text
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = colors.fill.cgColor
            layer?.borderColor = colors.border.cgColor
        }
    }
}
