import AppKit

enum StatusStyle: String {
    case ready
    case listening
    case working
    case done
    case problem
    case info

    var symbol: String {
        switch self {
        case .ready: return "mic"
        case .listening: return "mic.fill"
        case .working: return "waveform"
        case .done: return "checkmark.circle.fill"
        case .problem: return "exclamationmark.triangle.fill"
        case .info: return "xmark.circle"
        }
    }

    var tint: NSColor {
        switch self {
        case .ready, .info: return .secondaryLabelColor
        case .listening: return .systemRed
        case .working: return .systemBlue
        case .done: return .systemGreen
        case .problem: return .systemOrange
        }
    }
}

final class StatusRowView: NSView {
    private let badge = NSView()
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: RecentTranscriptView.menuWidth, height: 56))
        autoresizingMask = [.width]

        badge.wantsLayer = true
        badge.layer?.cornerRadius = 16
        icon.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        icon.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(icon)

        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.maximumNumberOfLines = 2
        spinner.style = .spinning
        spinner.controlSize = .small

        let text = NSStackView(views: [title, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1

        let row = NSStackView(views: [badge, text, spinner])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 32),
            badge.heightAnchor.constraint(equalToConstant: 32),
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: RecentTranscriptView.menuWidth - 100),
        ])
        show(.ready, title: "Starting", detail: "")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ style: StatusStyle, title text: String, detail note: String) {
        icon.image = NSImage(systemSymbolName: style.symbol, accessibilityDescription: text)
        icon.contentTintColor = style.tint
        paintBadge(style.tint)
        title.stringValue = text
        detail.stringValue = note
        detail.isHidden = note.isEmpty
        if style == .working {
            spinner.isHidden = false
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
            spinner.isHidden = true
        }
        let tall = note.count > 48
        setFrameSize(NSSize(width: frame.width, height: tall ? 68 : 56))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let tint = icon.contentTintColor { paintBadge(tint) }
    }

    private func paintBadge(_ tint: NSColor) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            badge.layer?.backgroundColor = tint.withAlphaComponent(0.16).cgColor
        }
    }
}

final class RecentTranscriptView: NSView {
    static let menuWidth: CGFloat = 340
    private let lines: [String]

    init(text: String) {
        // 2-line wrapping + ellipsis computed in pure Faber!
        lines = Cleanup.preview_lines(text, 46)
        let height = Self.height(lineCount: max(1, lines.count))
        super.init(frame: NSRect(x: 0, y: 0, width: Self.menuWidth, height: height))
        autoresizingMask = [.width]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseUp(with event: NSEvent) {
        guard let item = enclosingMenuItem, let menu = item.menu else { return }
        let index = menu.index(of: item)
        guard index >= 0 else { return }
        menu.cancelTracking()
        menu.performActionForItem(at: index)
    }

    override func draw(_ dirtyRect: NSRect) {
        let highlighted = enclosingMenuItem?.isHighlighted == true
        if highlighted {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 6, yRadius: 6).fill()
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byClipping
        paragraph.lineSpacing = 2
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: highlighted ? NSColor.selectedMenuItemTextColor : NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
        var textRect = bounds.insetBy(dx: 16, dy: 7)
        textRect.size.width -= 22
        lines.joined(separator: "\n").draw(in: textRect, withAttributes: attributes)
        if highlighted, let copy = Self.copyIcon {
            let size = copy.size
            let origin = NSPoint(x: bounds.maxX - 16 - size.width, y: bounds.midY - size.height / 2)
            copy.draw(in: NSRect(origin: origin, size: size))
        }
    }

    private static let copyIcon: NSImage? = {
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
            .applying(.init(paletteColors: [.selectedMenuItemTextColor]))
        return NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy")?
            .withSymbolConfiguration(config)
    }()

    private static func height(lineCount: Int) -> CGFloat {
        14 + CGFloat(lineCount) * 18
    }
}
