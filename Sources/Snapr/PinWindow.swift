import AppKit

/// Keeps pinned screenshots alive.
@MainActor
final class PinManager {
    static let shared = PinManager()
    private var pins: [PinWindow] = []

    func pin(_ image: CGImage, scale: CGFloat, sourceURL: URL?) {
        let w = PinWindow(image: image, scale: scale, sourceURL: sourceURL)
        w.onClose = { [weak self] closed in self?.pins.removeAll { $0 === closed } }
        pins.append(w)
        w.orderFrontRegardless()
        w.makeKey()
    }
}

/// Floating, always-on-top screenshot. Drag to move, pinch or ⌘+/⌘- to resize,
/// scroll to change opacity, double-click or Esc to close, right-click for more.
final class PinWindow: NSPanel {
    var onClose: ((PinWindow) -> Void)?
    let image: CGImage
    let scale: CGFloat
    let sourceURL: URL?
    private let aspect: CGFloat

    init(image: CGImage, scale: CGFloat, sourceURL: URL?) {
        self.image = image
        self.scale = scale
        self.sourceURL = sourceURL
        aspect = CGFloat(image.width) / CGFloat(image.height)
        let screen = (NSScreen.underMouse ?? NSScreen.screens[0]).visibleFrame
        var size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let f = min(1, screen.width * 0.5 / size.width, screen.height * 0.5 / size.height)
        size = NSSize(width: size.width * f, height: size.height * f)
        let frame = NSRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = PinView(window: self)
    }

    override var canBecomeKey: Bool { true }

    func resize(by factor: CGFloat) {
        let old = frame
        let w = min(max(old.width * factor, 80), 4000)
        let h = w / aspect
        setFrame(NSRect(x: old.midX - w / 2, y: old.midY - h / 2, width: w, height: h), display: true, animate: false)
    }

    override func close() {
        super.close()
        onClose?(self)
    }
}

private final class PinView: NSView {
    private unowned let pin: PinWindow
    private var dragStart: NSPoint?
    private var hovering = false { didSet { needsDisplay = true } }

    init(window: PinWindow) {
        pin = window
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        NSGraphicsContext.current?.imageInterpolation = .high
        NSImage(cgImage: pin.image, size: .zero).draw(in: bounds)
        NSGraphicsContext.restoreGraphicsState()
        path.lineWidth = hovering ? 2 : 1
        (hovering ? Neon.pink.withAlphaComponent(0.9) : NSColor(white: 1, alpha: 0.15)).setStroke()
        path.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { pin.close(); return }
        dragStart = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let p = NSEvent.mouseLocation
        pin.setFrameOrigin(NSPoint(x: p.x - start.x, y: p.y - start.y))
    }

    override func scrollWheel(with event: NSEvent) {
        pin.alphaValue = min(1, max(0.2, pin.alphaValue + event.scrollingDeltaY * 0.01))
    }

    override func magnify(with event: NSEvent) { pin.resize(by: 1 + event.magnification) }

    override func keyDown(with event: NSEvent) {
        let key = event.charactersIgnoringModifiers ?? ""
        if event.keyCode == 53 || (event.modifierFlags.contains(.command) && key == "w") { pin.close() }
        else if event.modifierFlags.contains(.command) && (key == "=" || key == "+") { pin.resize(by: 1.2) }
        else if event.modifierFlags.contains(.command) && key == "-" { pin.resize(by: 1 / 1.2) }
        else if event.modifierFlags.contains(.command) && key == "c" { copyImage() }
        else { super.keyDown(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copyImage), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open in Editor", action: #selector(openEditor), keyEquivalent: "").target = self
        let opacity = NSMenuItem(title: "Opacity", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for pct in [100, 80, 60, 40] {
            let item = sub.addItem(withTitle: "\(pct)%", action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.tag = pct
            item.target = self
            item.state = Int((pin.alphaValue * 100).rounded()) == pct ? .on : .off
        }
        opacity.submenu = sub
        menu.addItem(opacity)
        menu.addItem(withTitle: "Actual Size", action: #selector(actualSize), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Close", action: #selector(closePin), keyEquivalent: "").target = self
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func copyImage() {
        Storage.copyToPasteboard(pin.image)
        HUD.show("Copied")
    }

    @objc private func openEditor() {
        AppDelegate.shared?.openEditor(image: pin.image, scale: pin.scale, url: pin.sourceURL ?? Storage.newFileURL())
        pin.close()
    }

    @objc private func setOpacity(_ sender: NSMenuItem) { pin.alphaValue = CGFloat(sender.tag) / 100 }

    @objc private func actualSize() {
        let w = CGFloat(pin.image.width) / pin.scale
        pin.resize(by: w / pin.frame.width)
    }

    @objc private func closePin() { pin.close() }
}
