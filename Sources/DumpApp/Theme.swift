import AppKit

/// Fixed brand colors. Used for annotation palettes and Beautify gradients, which must not
/// change when the UI theme changes.
enum Swatch {
    static let pink   = NSColor(srgbRed: 1.00, green: 0.24, blue: 0.62, alpha: 1)
    static let cyan   = NSColor(srgbRed: 0.10, green: 0.90, blue: 1.00, alpha: 1)
    static let purple = NSColor(srgbRed: 0.66, green: 0.45, blue: 1.00, alpha: 1)
    static let yellow = NSColor(srgbRed: 1.00, green: 0.84, blue: 0.25, alpha: 1)
    static let lime   = NSColor(srgbRed: 0.30, green: 0.98, blue: 0.60, alpha: 1)
    static let red    = NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1)
    static let blue   = NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1)
    static let ink    = NSColor(srgbRed: 0.07, green: 0.06, blue: 0.10, alpha: 1)
    static let black  = NSColor(white: 0, alpha: 1)
    static let white  = NSColor(white: 1, alpha: 1)
}

/// UI themes. Neon Vice: dusk purple with neon glow. Midnight: pure black and white, crisp, no glow.
enum AppTheme: String, CaseIterable {
    case neon, midnight

    static let didChange = Notification.Name("DumpAppThemeDidChange")

    var title: String { self == .neon ? "Neon Vice" : "Midnight" }

    static var current: AppTheme {
        get {
            #if DEBUG
            if let forced = ProcessInfo.processInfo.environment["DUMPAPP_THEME"].flatMap(AppTheme.init(rawValue:)) { return forced }
            #endif
            return AppTheme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .neon
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "theme")
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }
}

/// Theme tokens, floating-surface components and HUDs. The names come from the neon theme;
/// in Midnight every accent resolves to white and glows switch off.
enum Neon {
    private static var midnight: Bool { AppTheme.current == .midnight }

    // Accents
    static var pink: NSColor   { midnight ? .white : Swatch.pink }
    static var cyan: NSColor   { midnight ? .white : Swatch.cyan }
    static var purple: NSColor { midnight ? NSColor(white: 0.62, alpha: 1) : Swatch.purple }
    static var yellow: NSColor { midnight ? .white : Swatch.yellow }
    static var lime: NSColor   { midnight ? .white : Swatch.lime }
    /// Text/icon color on top of a solid accent.
    static var ink: NSColor    { midnight ? Swatch.black : Swatch.ink }

    // Surfaces
    static var bgTop: NSColor    { midnight ? NSColor(white: 0.055, alpha: 1) : NSColor(srgbRed: 0.085, green: 0.062, blue: 0.135, alpha: 1) }
    static var bgBottom: NSColor { midnight ? NSColor(white: 0, alpha: 1) : NSColor(srgbRed: 0.035, green: 0.030, blue: 0.060, alpha: 1) }
    static var surface: NSColor  { midnight ? NSColor(white: 0.085, alpha: 0.97) : NSColor(srgbRed: 0.125, green: 0.105, blue: 0.180, alpha: 0.94) }
    static var hairline: NSColor { NSColor(white: 1, alpha: midnight ? 0.16 : 0.09) }
    static var text: NSColor     { NSColor(white: 1, alpha: midnight ? 0.96 : 0.88) }
    static var dimText: NSColor  { NSColor(white: 1, alpha: midnight ? 0.56 : 0.50) }

    /// Midnight shows the active tool as a solid white chip with a black icon.
    static var solidActive: Bool { midnight }
    static var glowScale: CGFloat { midnight ? 0 : 1 }

    /// Annotation colors (keys 1–7).
    static var palette: [NSColor] {
        midnight
            ? [Swatch.white, Swatch.black, Swatch.red, Swatch.yellow, Swatch.blue, Swatch.lime, NSColor(white: 0.55, alpha: 1)]
            : [Swatch.pink, Swatch.cyan, Swatch.yellow, Swatch.lime, Swatch.purple, Swatch.white, Swatch.ink]
    }
    /// Starting annotation color: pink in Neon, red in Midnight (white would vanish on light screenshots).
    static var defaultMark: NSColor { midnight ? Swatch.red : Swatch.pink }

    static var paletteNames: [String] {
        midnight ? ["White", "Black", "Red", "Yellow", "Blue", "Green", "Gray"]
                 : ["Pink", "Cyan", "Yellow", "Lime", "Violet", "White", "Ink"]
    }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .semibold) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if let d = base.fontDescriptor.withDesign(.rounded), let f = NSFont(descriptor: d, size: size) { return f }
        return base
    }

    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .medium) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func glow(_ color: NSColor, radius: CGFloat, alpha: CGFloat = 0.9) -> NSShadow {
        let s = NSShadow()
        s.shadowColor = color.withAlphaComponent(alpha * glowScale)
        s.shadowBlurRadius = radius * glowScale
        s.shadowOffset = .zero
        return s
    }

    /// Calm dusk backdrop with two soft neon blooms (Midnight: flat black with a faint top light).
    /// Expects a flipped view.
    static func drawBackdrop(in b: CGRect) {
        NSGradient(starting: bgTop, ending: bgBottom)!.draw(in: b, angle: 90)
        if midnight { return }
        func bloom(_ c: NSColor, _ p: NSPoint, _ r: CGFloat) {
            NSGradient(colors: [c, c.withAlphaComponent(0)])!
                .draw(fromCenter: p, radius: 0, toCenter: p, radius: r, options: [])
        }
        let m = max(b.width, b.height)
        bloom(pink.withAlphaComponent(0.12), NSPoint(x: b.minX + b.width * 0.10, y: b.minY + b.height * 0.06), m * 0.55)
        bloom(cyan.withAlphaComponent(0.08), NSPoint(x: b.maxX - b.width * 0.08, y: b.maxY - b.height * 0.04), m * 0.50)
    }

    static func symbol(_ name: String, size: CGFloat = 14, weight: NSFont.Weight = .medium, color: NSColor) -> NSImage? {
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(.init(paletteColors: [color]))
        return img.withSymbolConfiguration(config)
    }
}

extension NSColor {
    var isLight: Bool {
        guard let c = usingColorSpace(.sRGB) else { return true }
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.6
    }

    var hexString: String {
        guard let c = usingColorSpace(.sRGB) else { return "#000000" }
        return String(format: "#%02X%02X%02X", Int(round(c.redComponent * 255)),
                      Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }
}

extension NSView {
    func markNeedsDisplayRecursively() {
        needsDisplay = true
        subviews.forEach { $0.markNeedsDisplayRecursively() }
    }
}

// MARK: - Floating surfaces

/// A soft, floating capsule that hosts a stack of controls.
final class FloatingPill: NSView {
    let stack: NSStackView
    var radius: CGFloat?   // nil = full capsule

    init(orientation: NSUserInterfaceLayoutOrientation, views: [NSView] = []) {
        stack = NSStackView(views: views)
        stack.orientation = orientation
        stack.spacing = 2
        stack.alignment = .centerY
        if orientation == .vertical { stack.alignment = .centerX }
        stack.edgeInsets = orientation == .horizontal
            ? NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
            : NSEdgeInsets(top: 8, left: 5, bottom: 8, right: 5)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.55
        layer?.shadowRadius = 18
        layer?.shadowOffset = CGSize(width: 0, height: -8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var cornerRadius: CGFloat { radius ?? min(bounds.width, bounds.height) / 2 }

    override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = cornerRadius
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: r, yRadius: r)
        Neon.surface.setFill()
        path.fill()
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        NSGradient(starting: NSColor(white: 1, alpha: 0.07), ending: NSColor(white: 1, alpha: 0))!
            .draw(in: NSRect(x: 0, y: bounds.midY, width: bounds.width, height: bounds.height / 2), angle: -90)
        NSGraphicsContext.restoreGraphicsState()
        path.lineWidth = 1
        Neon.hairline.setStroke()
        path.stroke()
    }

    static func divider(vertical: Bool) -> NSView {
        let v = NSBox()
        v.boxType = .custom
        v.borderWidth = 0
        v.fillColor = Neon.hairline
        v.translatesAutoresizingMaskIntoConstraints = false
        if vertical {
            v.widthAnchor.constraint(equalToConstant: 1).isActive = true
            v.heightAnchor.constraint(equalToConstant: 18).isActive = true
        } else {
            v.heightAnchor.constraint(equalToConstant: 1).isActive = true
            v.widthAnchor.constraint(equalToConstant: 18).isActive = true
        }
        return v
    }

    static func label(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = Neon.font(12, .medium)
        l.textColor = Neon.dimText
        return l
    }
}

// MARK: - Buttons

/// Icon button with hover, pressed and active states plus trackpad haptics.
class ToolButton: NSButton {
    var accent: NSColor = Neon.cyan { didSet { needsDisplay = true } }
    var isOn = false { didSet { needsDisplay = true } }
    var side: CGFloat = 32 { didSet { invalidateIntrinsicContentSize() } }
    /// Draw this text (e.g. an emoji) instead of the symbol.
    var glyph: String? { didSet { needsDisplay = true } }
    private(set) var symbolName: String
    private var hovering = false { didSet { needsDisplay = true } }

    /// Shown in the styled hover tip ("Name (Shortcut)").
    var tipText: String

    init(symbol: String, tip: String, target: AnyObject?, action: Selector?) {
        symbolName = symbol
        tipText = tip
        super.init(frame: .zero)
        title = ""
        setAccessibilityLabel(HoverTip.parse(tip).title)
        self.target = target
        self.action = action
        isBordered = false
        refusesFirstResponder = true
        setButtonType(.momentaryChange)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setSymbol(_ name: String) { symbolName = name; needsDisplay = true }

    override var intrinsicContentSize: NSSize { NSSize(width: side, height: side) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        if !tipText.isEmpty { HoverTip.shared.schedule(for: self, tip: tipText) }
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        HoverTip.shared.hide()
    }

    override func mouseDown(with event: NSEvent) {
        HoverTip.shared.hide()
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        super.mouseDown(with: event)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil && hovering { HoverTip.shared.hide() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func draw(_ dirtyRect: NSRect) {
        let pressed = isHighlighted
        var r = bounds.insetBy(dx: 2, dy: 2)
        if pressed { r = r.insetBy(dx: 1, dy: 1) }
        let path = NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9)
        if isOn && Neon.solidActive {
            accent.withAlphaComponent(pressed ? 0.8 : 1).setFill()
            path.fill()
        } else if isOn {
            NSGraphicsContext.saveGraphicsState()
            Neon.glow(accent, radius: 10, alpha: 0.45).set()
            accent.withAlphaComponent(pressed ? 0.30 : 0.20).setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
            path.lineWidth = 1
            accent.withAlphaComponent(0.55).setStroke()
            path.stroke()
        } else if hovering || pressed {
            NSColor(white: 1, alpha: pressed ? 0.13 : 0.07).setFill()
            path.fill()
        }

        var tint: NSColor = isOn ? (Neon.solidActive ? Neon.ink : accent) : (hovering ? .white : Neon.text.withAlphaComponent(0.72))
        if !isEnabled { tint = tint.withAlphaComponent(0.3) }

        if let glyph {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 16)]
            let s = (glyph as NSString).size(withAttributes: attrs)
            (glyph as NSString).draw(at: NSPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2), withAttributes: attrs)
        } else if let img = Neon.symbol(symbolName, size: 14, color: tint) {
            let s = img.size
            let k = min(18 / s.width, 18 / s.height, 1)
            let ir = NSRect(x: r.midX - s.width * k / 2, y: r.midY - s.height * k / 2, width: s.width * k, height: s.height * k)
            img.draw(in: ir, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

/// Round color chip.
final class SwatchButton: NSButton {
    let color: NSColor
    var isSelected = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }

    init(color: NSColor, tip: String, target: AnyObject?, action: Selector) {
        self.color = color
        super.init(frame: .zero)
        title = ""
        toolTip = tip
        self.target = target
        self.action = action
        isBordered = false
        refusesFirstResponder = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: 24, height: 30) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        super.mouseDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let d: CGFloat = isSelected ? 16 : (hovering ? 15 : 13)
        let dot = NSRect(x: bounds.midX - d / 2, y: bounds.midY - d / 2, width: d, height: d)
        NSGraphicsContext.saveGraphicsState()
        if isSelected { Neon.glow(color, radius: 8, alpha: 0.7).set() }
        color.setFill()
        NSBezierPath(ovalIn: dot).fill()
        NSGraphicsContext.restoreGraphicsState()
        let edge = NSBezierPath(ovalIn: dot.insetBy(dx: 0.5, dy: 0.5))
        edge.lineWidth = 1
        NSColor(white: 1, alpha: 0.18).setStroke()
        edge.stroke()
        if isSelected {
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: -3.5, dy: -3.5))
            ring.lineWidth = 1.5
            NSColor.white.withAlphaComponent(0.85).setStroke()
            ring.stroke()
        }
    }
}

/// Small text button: filled accent ("primary") or quiet chip.
final class PillButton: NSButton {
    var accent: NSColor { didSet { needsDisplay = true } }
    var isOn = false { didSet { needsDisplay = true } }
    private let label: String
    private let primary: Bool
    private var hovering = false { didSet { needsDisplay = true } }

    init(_ label: String, accent: NSColor = Neon.pink, primary: Bool = true, target: AnyObject?, action: Selector?) {
        self.label = label
        self.accent = accent
        self.primary = primary
        super.init(frame: .zero)
        title = label
        self.target = target
        self.action = action
        isBordered = false
        refusesFirstResponder = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var attrs: [NSAttributedString.Key: Any] {
        let color: NSColor = primary ? Neon.ink : (isOn ? accent : Neon.text)
        return [.font: Neon.font(12, primary ? .bold : .semibold), .foregroundColor: color]
    }

    override var intrinsicContentSize: NSSize {
        let s = (label as NSString).size(withAttributes: attrs)
        return NSSize(width: ceil(s.width) + 24, height: 26)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        super.mouseDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        var r = bounds.insetBy(dx: 1, dy: 1)
        if isHighlighted { r = r.insetBy(dx: 1, dy: 1) }
        let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        if primary {
            NSGraphicsContext.saveGraphicsState()
            Neon.glow(accent, radius: hovering ? 10 : 6, alpha: 0.6).set()
            accent.withAlphaComponent(hovering ? 1 : 0.88).setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
        } else {
            (isOn ? accent.withAlphaComponent(0.18) : NSColor(white: 1, alpha: hovering ? 0.10 : 0.05)).setFill()
            path.fill()
            if isOn {
                path.lineWidth = 1
                accent.withAlphaComponent(0.5).setStroke()
                path.stroke()
            }
        }
        let s = (label as NSString).size(withAttributes: attrs)
        (label as NSString).draw(at: NSPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2), withAttributes: attrs)
    }
}

// MARK: - HUD

/// Short floating messages ("Copied", countdowns) that never take focus.
@MainActor
enum HUD {
    private static var panels: [NSPanel] = []

    static func show(_ text: String, symbol: String? = "checkmark.circle.fill", in window: NSWindow? = nil,
                     duration: TimeInterval = 1.6) {
        let view = HUDView(text: text, symbol: symbol)
        let size = view.fittingSize
        let anchor: NSRect = window?.frame ?? (NSScreen.underMouse ?? NSScreen.screens[0]).visibleFrame
        let origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.maxY - size.height - (window == nil ? 40 : 70))
        let panel = makePanel(NSRect(origin: origin, size: size), view)
        present(panel, duration: duration)
    }

    /// Big countdown in the middle of the screen, then `done`.
    static func countdown(_ seconds: Int, done: @escaping @MainActor () -> Void) {
        let view = CountdownView()
        let screen = NSScreen.underMouse ?? NSScreen.screens[0]
        let size = NSSize(width: 150, height: 150)
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2,
                           width: size.width, height: size.height)
        let panel = makePanel(frame, view)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        var remaining = seconds
        view.value = remaining
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
            MainActor.assumeIsolated {
                remaining -= 1
                if remaining <= 0 {
                    timer.invalidate()
                    panel.orderOut(nil)
                    panels.removeAll { $0 === panel }
                    // Give the window server a moment so the HUD is not in the shot.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { done() }
                } else {
                    view.value = remaining
                    NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                }
            }
        }
    }

    private static func makePanel(_ frame: NSRect, _ view: NSView) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = view
        panel.isReleasedWhenClosed = false
        panels.append(panel)
        return panel
    }

    private static func present(_ panel: NSPanel, duration: TimeInterval) {
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                panel.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated {
                    panel.orderOut(nil)
                    panels.removeAll { $0 === panel }
                }
            })
        }
    }
}

private final class HUDView: NSView {
    private let text: String
    private let symbol: String?
    private var attrs: [NSAttributedString.Key: Any] { [.font: Neon.font(13, .semibold), .foregroundColor: Neon.text] }

    init(text: String, symbol: String?) {
        self.text = text
        self.symbol = symbol
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var fittingSize: NSSize {
        let s = (text as NSString).size(withAttributes: attrs)
        return NSSize(width: ceil(s.width) + (symbol == nil ? 36 : 58) + 24, height: 40 + 24)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 12, dy: 12)
        let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = NSColor.black.withAlphaComponent(0.5)
        sh.shadowBlurRadius = 10
        sh.shadowOffset = NSSize(width: 0, height: -3)
        sh.set()
        Neon.surface.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        Neon.hairline.setStroke()
        path.stroke()
        var x = r.minX + 18
        if let symbol, let img = Neon.symbol(symbol, size: 14, weight: .semibold, color: Neon.lime) {
            img.draw(in: NSRect(x: x, y: r.midY - 8, width: 16, height: 16))
            x += 24
        }
        let s = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: NSPoint(x: x, y: r.midY - s.height / 2), withAttributes: attrs)
    }
}

private final class CountdownView: NSView {
    var value = 0 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 15, dy: 15)
        let path = NSBezierPath(ovalIn: r)
        Neon.surface.setFill()
        path.fill()
        NSGraphicsContext.saveGraphicsState()
        Neon.glow(Neon.pink, radius: 14, alpha: 0.8).set()
        path.lineWidth = 2
        Neon.pink.setStroke()
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let text = "\(value)" as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: Neon.font(54, .heavy), .foregroundColor: NSColor.white]
        let s = text.size(withAttributes: attrs)
        text.draw(at: NSPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2), withAttributes: attrs)
    }
}
