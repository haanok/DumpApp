import AppKit

// MARK: - Beautify popover

final class BeautifyController: NSViewController {
    private(set) var style = ImageOps.BeautifyStyle()
    private let onChange: (ImageOps.BeautifyStyle) -> Void
    private let onApply: (ImageOps.BeautifyStyle) -> Void
    private var swatches: [GradientSwatch] = []

    init(onChange: @escaping (ImageOps.BeautifyStyle) -> Void, onApply: @escaping (ImageOps.BeautifyStyle) -> Void) {
        self.onChange = onChange
        self.onApply = onApply
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let title = NSTextField(labelWithString: "Beautify")
        title.font = Neon.font(14, .bold)
        title.textColor = Neon.text

        let grid = NSGridView()
        grid.rowSpacing = 6
        grid.columnSpacing = 6
        var row: [NSView] = []
        for (i, g) in ImageOps.gradients.enumerated() {
            let s = GradientSwatch(colors: g.colors, tip: g.name, target: self, action: #selector(gradientClicked(_:)))
            s.tag = i
            s.isSelected = i == style.gradient
            swatches.append(s)
            row.append(s)
            if row.count == 5 { grid.addRow(with: row); row = [] }
        }
        if !row.isEmpty { grid.addRow(with: row) }

        func slider(_ label: String, _ value: Double, _ max: Double, _ sel: Selector) -> NSView {
            let l = FloatingPill.label(label)
            l.widthAnchor.constraint(equalToConstant: 64).isActive = true
            let s = NSSlider(value: value, minValue: 0, maxValue: max, target: self, action: sel)
            s.controlSize = .small
            s.trackFillColor = Neon.pink
            s.widthAnchor.constraint(equalToConstant: 150).isActive = true
            let h = NSStackView(views: [l, s])
            h.spacing = 8
            return h
        }

        let shadow = NSButton(checkboxWithTitle: "Shadow", target: self, action: #selector(shadowToggled(_:)))
        shadow.state = style.shadow ? .on : .off
        let frame = NSButton(checkboxWithTitle: "Window frame", target: self, action: #selector(frameToggled(_:)))
        frame.state = style.windowFrame ? .on : .off
        let checks = NSStackView(views: [shadow, frame])
        checks.spacing = 14

        let apply = PillButton("Apply", accent: Neon.pink, target: self, action: #selector(applyClicked))

        let stack = NSStackView(views: [
            title, grid,
            slider("Padding", Double(style.padding), 160, #selector(paddingChanged(_:))),
            slider("Corners", Double(style.radius), 40, #selector(radiusChanged(_:))),
            checks, apply,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.setCustomSpacing(16, after: checks)
        view = stack
    }

    @objc private func gradientClicked(_ sender: NSButton) {
        style.gradient = sender.tag
        swatches.forEach { $0.isSelected = $0.tag == sender.tag }
        onChange(style)
    }

    @objc private func paddingChanged(_ sender: NSSlider) { style.padding = CGFloat(sender.doubleValue); onChange(style) }
    @objc private func radiusChanged(_ sender: NSSlider) { style.radius = CGFloat(sender.doubleValue); onChange(style) }
    @objc private func shadowToggled(_ sender: NSButton) { style.shadow = sender.state == .on; onChange(style) }
    @objc private func frameToggled(_ sender: NSButton) { style.windowFrame = sender.state == .on; onChange(style) }
    @objc private func applyClicked() { onApply(style) }
}

final class GradientSwatch: NSButton {
    private let colors: [NSColor]
    var isSelected = false { didSet { needsDisplay = true } }

    init(colors: [NSColor], tip: String, target: AnyObject?, action: Selector) {
        self.colors = colors
        super.init(frame: .zero)
        title = ""
        toolTip = tip
        self.target = target
        self.action = action
        isBordered = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: 38, height: 30) }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 3, dy: 3)
        let path = NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7)
        if colors.count >= 2 {
            NSGradient(colors: colors)?.draw(in: path, angle: -45)
        } else {
            // "Clear": checkerboard hint.
            NSColor(white: 0.25, alpha: 1).setFill()
            path.fill()
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            NSColor(white: 0.4, alpha: 1).setFill()
            for y in stride(from: r.minY, to: r.maxY, by: 6) {
                for x in stride(from: r.minX, to: r.maxX, by: 6) where Int((x - r.minX) / 6 + (y - r.minY) / 6) % 2 == 0 {
                    NSRect(x: x, y: y, width: 6, height: 6).fill()
                }
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        path.lineWidth = isSelected ? 2 : 1
        (isSelected ? NSColor.white : NSColor(white: 1, alpha: 0.15)).setStroke()
        path.stroke()
    }
}

// MARK: - Stamp picker

@MainActor
final class StampPicker: NSObject {
    enum Choice { case emoji(String), image }

    static let emojis: [String] = [
        "🔥", "👍", "👎", "✅", "❌", "⚠️", "⭐️", "💡", "❤️", "🎉", "👀", "🚀",
        "💯", "🐛", "🔒", "🔑", "📌", "📎", "💬", "❓", "❗️", "➡️", "⬅️", "⬆️",
        "⬇️", "👉", "👈", "👆", "👇", "🙌", "👏", "🤔", "😂", "😍", "😎", "🤯",
        "😱", "🥳", "😅", "🙈", "💀", "🤖", "👾", "🌴", "🌅", "🌈", "⚡️", "💎",
        "🎯", "🏁", "🧪", "🛠️", "📈", "📉", "🕒", "📷", "🎬", "🔊", "🔇", "🆕",
    ]

    private static var active: StampPicker?
    private let onPick: (Choice) -> Void
    private var popover: NSPopover?

    init(onPick: @escaping (Choice) -> Void) {
        self.onPick = onPick
    }

    func show(relativeTo view: NSView) {
        let grid = NSGridView()
        grid.rowSpacing = 2
        grid.columnSpacing = 2
        var row: [NSView] = []
        for (i, e) in Self.emojis.enumerated() {
            let b = ToolButton(symbol: "", tip: e, target: self, action: #selector(emojiClicked(_:)))
            b.glyph = e
            b.tag = i
            row.append(b)
            if row.count == 12 { grid.addRow(with: row); row = [] }
        }
        if !row.isEmpty { grid.addRow(with: row) }
        let image = PillButton("Use an image…", accent: Neon.cyan, primary: false, target: self, action: #selector(imageClicked))
        let stack = NSStackView(views: [grid, image])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        let vc = NSViewController()
        vc.view = stack
        let pop = NSPopover()
        pop.contentViewController = vc
        pop.behavior = .transient
        pop.appearance = NSAppearance(named: .darkAqua)
        popover = pop
        Self.active = self   // keep alive while shown
        pop.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }

    @objc private func emojiClicked(_ sender: NSButton) {
        onPick(.emoji(Self.emojis[sender.tag]))
        popover?.close()
    }

    @objc private func imageClicked() {
        popover?.close()
        onPick(.image)
    }
}

// MARK: - OCR result panel

@MainActor
final class TextResultPanel: NSObject {
    private static var current: TextResultPanel?
    private let panel: NSPanel
    private let textView = NSTextView()
    private let codes: [String]

    static func show(_ result: VisionOps.TextResult) {
        current?.panel.close()
        let p = TextResultPanel(result)
        current = p
        p.panel.center()
        p.panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        HUD.show("Text copied to clipboard", symbol: "text.viewfinder")
    }

    private init(_ result: VisionOps.TextResult) {
        codes = result.codes
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 380),
                        styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        panel.title = "Recognized Text"
        panel.titlebarAppearsTransparent = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = Neon.bgTop
        panel.isReleasedWhenClosed = false
        panel.level = .floating

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        textView.isRichText = false
        textView.font = Neon.mono(13, .regular)
        textView.textColor = Neon.text
        textView.backgroundColor = .clear
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.string = result.text
        scroll.documentView = textView

        var buttons: [NSView] = [PillButton("Copy", accent: Neon.pink, target: self, action: #selector(copyText))]
        for (i, code) in codes.enumerated() {
            let isURL = URL(string: code)?.scheme?.hasPrefix("http") == true
            let b = PillButton(isURL ? "Open QR link" : "Copy QR: \(code.prefix(24))", accent: Neon.cyan, primary: false,
                               target: self, action: isURL ? #selector(openCode(_:)) : #selector(copyCode(_:)))
            b.tag = i
            b.toolTip = code
            buttons.append(b)
        }
        let row = NSStackView(views: buttons)
        row.spacing = 8

        let stack = NSStackView(views: [scroll, row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 34, left: 16, bottom: 16, right: 16)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        panel.contentView = stack
    }

    @objc private func copyText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(textView.string, forType: .string)
        HUD.show("Copied", in: panel)
    }

    @objc private func openCode(_ sender: NSButton) {
        if let url = URL(string: codes[sender.tag]) { NSWorkspace.shared.open(url) }
    }

    @objc private func copyCode(_ sender: NSButton) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(codes[sender.tag], forType: .string)
        HUD.show("Copied", in: panel)
    }
}
