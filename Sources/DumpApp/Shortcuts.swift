import AppKit

// MARK: - Hover tips

/// Styled hover tip for toolbar buttons: the action's name plus its shortcut as key caps.
/// Replaces the slow plain system tooltip.
@MainActor
final class HoverTip {
    static let shared = HoverTip()
    private var panel: NSPanel?
    private var pending: DispatchWorkItem?

    /// "Arrow  (A)" → ("Arrow", ["A"]); "Redo (⇧⌘Z)" → ("Redo", ["⇧", "⌘", "Z"]).
    static func parse(_ tip: String) -> (title: String, keys: [String]) {
        guard tip.hasSuffix(")"), let open = tip.lastIndex(of: "(") else { return (tip, []) }
        let title = tip[..<open].trimmingCharacters(in: .whitespaces)
        let inner = String(tip[tip.index(after: open)..<tip.index(before: tip.endIndex)])
        // Only treat short, shortcut-looking text as keys ("Enter", "⌫", "1–7", "Space").
        guard !title.isEmpty, inner.count <= 12 else { return (tip, []) }
        var keys: [String] = []
        var rest = Substring(inner)
        while let c = rest.first, "⌃⌥⇧⌘".contains(c) {
            keys.append(String(c))
            rest = rest.dropFirst()
        }
        if !rest.isEmpty { keys.append(String(rest)) }
        return (title, keys)
    }

    func schedule(for view: NSView, tip: String) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self, weak view] in
            guard let view else { return }
            self?.show(for: view, tip: tip)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    /// The visible tip window, if any (used by the debug preview).
    var currentPanel: NSPanel? { panel?.isVisible == true ? panel : nil }

    func hide() {
        pending?.cancel()
        pending = nil
        panel?.orderOut(nil)
    }

    private func show(for view: NSView, tip: String) {
        guard let window = view.window, window.isVisible else { return }
        let (title, keys) = Self.parse(tip)
        let content = TipView(title: title, keys: keys)
        let size = content.fittingSize
        let anchor = window.convertToScreen(view.convert(view.bounds, to: nil))
        let screen = window.screen?.visibleFrame ?? NSScreen.screens[0].visibleFrame

        // Below the button; to the left for buttons near the window's right edge; above near the bottom.
        var origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.minY - size.height - 4)
        if anchor.maxX > window.frame.maxX - 90 {
            origin = NSPoint(x: anchor.minX - size.width - 4, y: anchor.midY - size.height / 2)
        } else if origin.y < screen.minY + 4 {
            origin.y = anchor.maxY + 4
        }
        origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - size.width - 4)

        let p = panel ?? makePanel()
        panel = p
        p.contentView = content
        p.setFrame(NSRect(origin: origin, size: size), display: true)
        p.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            p.animator().alphaValue = 1
        }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.transient, .fullScreenAuxiliary]
        return p
    }
}

/// Draws a shortcut as rounded key caps.
enum KeyCaps {
    static let font = Neon.font(11, .bold)

    static func width(_ keys: [String]) -> CGFloat {
        keys.reduce(0) { $0 + capWidth($1) + 3 } - (keys.isEmpty ? 0 : 3)
    }

    static func capWidth(_ key: String) -> CGFloat {
        max(20, ceil((key as NSString).size(withAttributes: [.font: font]).width) + 10)
    }

    /// Draws caps left to right starting at `origin` (bottom-left of the first cap), height 20.
    static func draw(_ keys: [String], at origin: NSPoint) {
        var x = origin.x
        for k in keys {
            let w = capWidth(k)
            let r = NSRect(x: x, y: origin.y, width: w, height: 20)
            let path = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
            NSColor(white: 1, alpha: 0.12).setFill()
            path.fill()
            // Bottom edge gives the cap a little depth.
            NSColor(white: 1, alpha: 0.22).setStroke()
            path.lineWidth = 1
            path.stroke()
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Neon.text]
            let s = (k as NSString).size(withAttributes: attrs)
            (k as NSString).draw(at: NSPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2), withAttributes: attrs)
            x += w + 3
        }
    }
}

private final class TipView: NSView {
    private let title: String
    private let keys: [String]
    private let attrs: [NSAttributedString.Key: Any] = [.font: Neon.font(12, .semibold), .foregroundColor: Neon.text]

    init(title: String, keys: [String]) {
        self.title = title
        self.keys = keys
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var fittingSize: NSSize {
        let t = (title as NSString).size(withAttributes: attrs)
        let k = keys.isEmpty ? 0 : KeyCaps.width(keys) + 10
        return NSSize(width: ceil(t.width) + k + 24 + 16, height: 32 + 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 8, dy: 8)
        let path = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = NSColor.black.withAlphaComponent(0.5)
        sh.shadowBlurRadius = 8
        sh.shadowOffset = NSSize(width: 0, height: -2)
        sh.set()
        Neon.surface.withAlphaComponent(0.98).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        Neon.hairline.setStroke()
        path.stroke()
        let t = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(at: NSPoint(x: r.minX + 12, y: r.midY - t.height / 2), withAttributes: attrs)
        if !keys.isEmpty { KeyCaps.draw(keys, at: NSPoint(x: r.minX + 12 + ceil(t.width) + 10, y: r.midY - 10)) }
    }
}

// MARK: - Shortcut cheat sheet

/// "?" overlay listing every shortcut for the current editor plus the global ones.
@MainActor
enum ShortcutSheet {
    enum Context { case image, studio, gif }

    typealias Item = (keys: [String], label: String)
    typealias Section = (title: String, items: [Item])

    private static var panel: NSPanel?

    static func toggle(_ context: Context, in window: NSWindow?) {
        if dismiss() { return }
        guard let window else { return }
        let view = SheetView(sections: sections(context))
        let size = view.fittingSize
        let frame = NSRect(x: window.frame.midX - size.width / 2, y: window.frame.midY - size.height / 2, width: size.width, height: size.height)
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.contentView = view
        window.addChildWindow(p, ordered: .above)
        p.alphaValue = 0
        p.orderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            p.animator().alphaValue = 1
        }
        panel = p
    }

    /// Closes the sheet if it is open; returns whether it was.
    @discardableResult
    static func dismiss() -> Bool {
        guard let p = panel else { return false }
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
        panel = nil
        return true
    }

    private static func sections(_ context: Context) -> [Section] {
        let global: Section = ("Anywhere", [
            (["⌘", "⇧", "1"], "Capture full screen"), (["⌘", "⇧", "2"], "Capture area or window"),
            (["⌘", "⇧", "7"], "Copy text from screen"), (["⌘", "⇧", "8"], "History"),
            (["⌘", "⇧", "9"], "Record / stop"),
        ])
        switch context {
        case .image:
            let tools: Section = ("Tools", Tool.allCases.map { ([$0.key.uppercased()], $0.title) })
            return [tools, ("Editing", [
                (["1–7"], "Pick a color"), (["⇧"], "Straight lines, squares (while dragging)"),
                (["⌫"], "Delete selected"), (["←→↑↓"], "Nudge (⇧ for 10 px)"),
                (["⌘", "D"], "Duplicate"), (["⌘", "V"], "Paste image as layer"),
                (["⌘", "Z"], "Undo"), (["⇧", "⌘", "Z"], "Redo"),
                (["⌘", "+"], "Zoom in"), (["⌘", "−"], "Zoom out"), (["⌘", "0"], "Fit"), (["⌘", "1"], "Actual size"),
            ]), ("Output", [
                (["⌘", "C"], "Copy"), (["⌘", "S"], "Save"), (["⇧", "⌘", "S"], "Save as"),
                (["↩"], "Crop (with a crop area) or copy & close"), (["esc"], "Copy & close"),
                (["?"], "Show / hide this sheet"),
            ]), global]
        case .studio:
            return [("Playback", [
                (["Space"], "Play / pause"), (["←", "→"], "Step one frame"), (["⇧", "←→"], "Step one second"),
            ]), ("Editing", [
                (["S"], "Split at playhead"), (["⌫"], "Delete selected part or zoom"),
                (["I"], "Trim start to playhead"), (["O"], "Trim end to playhead"),
                (["Z"], "Add zoom at playhead"), (["M"], "Mute / unmute"),
                (["⌘", "Z"], "Undo"), (["⇧", "⌘", "Z"], "Redo"),
            ]), ("Output", [
                (["⌘", "S"], "Export MP4"), (["esc"], "Deselect"), (["?"], "Show / hide this sheet"),
            ]), global]
        case .gif:
            return [("Frames", [
                (["Space"], "Play / pause"), (["←", "→"], "Previous / next frame"),
                (["⇧", "←→"], "Extend selection"), (["⌘", "A"], "Select all"),
                (["⌫"], "Delete selected frames"), (["⌘", "D"], "Duplicate selected frames"),
                (["⌘", "Z"], "Undo"), (["⇧", "⌘", "Z"], "Redo"),
            ]), ("Output", [
                (["⌘", "S"], "Save GIF"), (["⇧", "⌘", "S"], "Save as"), (["⌘", "C"], "Copy GIF"),
                (["esc"], "Clear selection"), (["?"], "Show / hide this sheet"),
            ]), global]
        }
    }

    private final class SheetView: NSView {
        private let sections: [Section]
        private let rowH: CGFloat = 26
        private let colW: CGFloat = 300
        private let headerH: CGFloat = 30

        init(sections: [Section]) {
            self.sections = sections
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var isFlipped: Bool { true }

        /// Sections flow into columns of at most `maxRows` rows.
        private var columns: [[Section]] {
            let maxRows = 14
            var cols: [[Section]] = [[]]
            var rows = 0
            for s in sections {
                let need = s.items.count + 2
                if rows > 0 && rows + need > maxRows { cols.append([]); rows = 0 }
                cols[cols.count - 1].append(s)
                rows += need
            }
            return cols
        }

        private func height(of col: [Section]) -> CGFloat {
            col.reduce(0) { $0 + headerH + CGFloat($1.items.count) * rowH + 10 }
        }

        override var fittingSize: NSSize {
            let cols = columns
            let h = cols.map(height).max() ?? 0
            return NSSize(width: CGFloat(cols.count) * colW + 48 + 40, height: h + 70 + 40)
        }

        override func draw(_ dirtyRect: NSRect) {
            let card = bounds.insetBy(dx: 20, dy: 20)
            let path = NSBezierPath(roundedRect: card, xRadius: 18, yRadius: 18)
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow()
            sh.shadowColor = NSColor.black.withAlphaComponent(0.6)
            sh.shadowBlurRadius = 24
            sh.shadowOffset = NSSize(width: 0, height: -8)
            sh.set()
            Neon.surface.withAlphaComponent(0.98).setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
            Neon.hairline.setStroke()
            path.stroke()

            let title = "Keyboard shortcuts" as NSString
            title.draw(at: NSPoint(x: card.minX + 24, y: card.minY + 18), withAttributes: [.font: Neon.font(16, .bold), .foregroundColor: Neon.text])
            ("press ? or esc to close" as NSString).draw(at: NSPoint(x: card.maxX - 170, y: card.minY + 22),
                                                         withAttributes: [.font: Neon.font(11, .medium), .foregroundColor: Neon.dimText])

            let headAttrs: [NSAttributedString.Key: Any] = [.font: Neon.font(11, .bold), .foregroundColor: Neon.pink, .kern: 0.8]
            let rowAttrs: [NSAttributedString.Key: Any] = [.font: Neon.font(12, .medium), .foregroundColor: Neon.text]
            for (ci, col) in columns.enumerated() {
                var y = card.minY + 56
                let x0 = card.minX + 24 + CGFloat(ci) * colW
                for s in col {
                    (s.title.uppercased() as NSString).draw(at: NSPoint(x: x0, y: y + 8), withAttributes: headAttrs)
                    y += headerH
                    for item in s.items {
                        // Flipped view: key caps draw from their top-left here.
                        KeyCaps.draw(item.keys, at: NSPoint(x: x0, y: y + 2))
                        (item.label as NSString).draw(at: NSPoint(x: x0 + 92, y: y + 4), withAttributes: rowAttrs)
                        y += rowH
                    }
                    y += 10
                }
            }
        }

        override func mouseDown(with event: NSEvent) { ShortcutSheet.dismiss() }
    }
}
