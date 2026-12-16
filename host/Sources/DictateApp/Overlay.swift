import AppKit

final class Overlay {
    var onClose: (() -> Void)?
    private let panel: NSPanel
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let meter = LevelMeter()
    private let spinner = NSProgressIndicator()
    private let closeButton = NSButton()
    private var hideWork: DispatchWorkItem?
    private var presentation: UInt = 0

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 230, height: 44),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false

        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 22
        background.layer?.masksToBounds = true
        panel.contentView = background

        icon.symbolConfiguration = .init(pointSize: 16, weight: .semibold)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        spinner.style = .spinning
        spinner.controlSize = .small
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Cancel")
        closeButton.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.isBordered = false
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.toolTip = "Cancel"

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [icon, label, meter, spinner, spacer, closeButton])
        row.orientation = .horizontal
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        row.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            row.centerYAnchor.constraint(equalTo: background.centerYAnchor),
            meter.widthAnchor.constraint(equalToConstant: 44),
            meter.heightAnchor.constraint(equalToConstant: 18),
        ])
    }

    func show(mode: String, text: String) {
        switch mode {
        case "listening":
            present(symbol: "mic.fill", tint: .systemRed, text: text.isEmpty ? "Listening" : text)
            meter.isHidden = false
            meter.level = 0
        case "locked":
            present(symbol: "lock.fill", tint: .systemRed, text: text.isEmpty ? "Locked" : text)
            meter.isHidden = false
        case "working":
            present(symbol: "waveform", tint: .secondaryLabelColor, text: text.isEmpty ? "Transcribing" : text)
            spinner.isHidden = false
            spinner.startAnimation(nil)
        case "done":
            present(symbol: "checkmark.circle.fill", tint: .systemGreen, text: text)
            hide(after: 0.4)
        case "notice":
            present(symbol: "mic.slash", tint: .secondaryLabelColor, text: text)
            hide(after: 0.8)
        default:
            present(symbol: "exclamationmark.triangle.fill", tint: .systemOrange, text: text)
            hide(after: 2.0)
        }
    }

    func dismiss() {
        presentation &+= 1
        hideWork?.cancel()
        hideWork = nil
        panel.orderOut(nil)
    }

    @objc private func closeClicked() {
        onClose?()
    }

    func level(_ value: Double) {
        meter.level = Float(value)
    }

    private func present(symbol: String, tint: NSColor, text: String) {
        presentation &+= 1
        hideWork?.cancel()
        hideWork = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: text)
        icon.contentTintColor = tint
        label.stringValue = text
        meter.isHidden = true
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        if !panel.isVisible {
            place()
            panel.orderFrontRegardless()
        }
    }

    private func hide(after delay: TimeInterval) {
        let current = presentation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.presentation == current else { return }
            let panel = self.panel
            NSAnimationContext.runAnimationGroup(
                { context in
                    context.duration = 0.2
                    panel.animator().alphaValue = 0
                },
                completionHandler: { [weak self] in
                    guard self?.presentation == current else { return }
                    panel.orderOut(nil)
                })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func place() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.minY + 80))
    }
}

private final class LevelMeter: NSView {
    private static let weights: [CGFloat] = [0.5, 0.8, 1.0, 0.8, 0.5]

    var level: Float = 0 {
        didSet {
            let target = CGFloat(max(0, min(1, level)))
            shown = target > shown ? target : shown * 0.85 + target * 0.15
            needsDisplay = true
        }
    }

    private var shown: CGFloat = 0

    override func draw(_ dirtyRect: NSRect) {
        let count = CGFloat(Self.weights.count)
        let gap: CGFloat = 4
        let width = (bounds.width - gap * (count - 1)) / count
        NSColor.systemRed.setFill()
        for (index, weight) in Self.weights.enumerated() {
            let height = max(3, bounds.height * shown * weight)
            let x = CGFloat(index) * (width + gap)
            let rect = NSRect(x: x, y: (bounds.height - height) / 2, width: width, height: height)
            NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
        }
    }
}
