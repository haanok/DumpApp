import AppKit

/// Floating preview in the screen corner after a capture: quick actions, drag the image
/// into any app, and it slides away on its own.
@MainActor
final class ThumbnailPanel: NSPanel {
    private static var current: ThumbnailPanel?

    let image: CGImage
    let scale: CGFloat
    let fileURL: URL
    private var dismissWork: DispatchWorkItem?

    static func show(image: CGImage, scale: CGFloat, fileURL: URL) {
        current?.dismiss(animated: false)
        let panel = ThumbnailPanel(image: image, scale: scale, fileURL: fileURL)
        current = panel
        panel.present()
    }

    private init(image: CGImage, scale: CGFloat, fileURL: URL) {
        self.image = image
        self.scale = scale
        self.fileURL = fileURL
        let width: CGFloat = 260
        let height = min(220, max(110, width * CGFloat(image.height) / CGFloat(image.width)))
        super.init(contentRect: NSRect(x: 0, y: 0, width: width + 24, height: height + 24),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = ThumbnailView(panel: self)
    }

    private func present() {
        let screen = (NSScreen.underMouse ?? NSScreen.screens[0]).visibleFrame
        let final = NSPoint(x: screen.maxX - frame.width - 8, y: screen.minY + 8)
        setFrameOrigin(NSPoint(x: final.x + 40, y: final.y))
        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrameOrigin(final)
            animator().alphaValue = 1
        }
        scheduleDismiss()
    }

    func scheduleDismiss() {
        dismissWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.dismiss(animated: true) }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    func holdOpen() { dismissWork?.cancel() }

    func dismiss(animated: Bool) {
        dismissWork?.cancel()
        if Self.current === self { Self.current = nil }
        guard animated else { orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            animator().alphaValue = 0
            animator().setFrameOrigin(NSPoint(x: frame.minX + 40, y: frame.minY))
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.orderOut(nil) }
        })
    }

    // Actions
    @objc func copyImage() { Storage.copyToPasteboard(image); HUD.show("Copied"); dismiss(animated: true) }
    @objc func edit() { AppDelegate.shared?.openEditor(image: image, scale: scale, url: fileURL); dismiss(animated: false) }
    @objc func pin() { PinManager.shared.pin(image, scale: scale, sourceURL: fileURL); dismiss(animated: false) }
    @objc func reveal() { NSWorkspace.shared.activateFileViewerSelecting([fileURL]); dismiss(animated: true) }
    @objc func close_() { dismiss(animated: true) }
}

private final class ThumbnailView: NSView, NSDraggingSource {
    private unowned let panel: ThumbnailPanel
    private let bar: FloatingPill
    private var hovering = false { didSet { bar.isHidden = !hovering; needsDisplay = true } }
    private var downPoint: NSPoint?

    init(panel: ThumbnailPanel) {
        self.panel = panel
        func b(_ symbol: String, _ tip: String, _ sel: Selector) -> ToolButton {
            let x = ToolButton(symbol: symbol, tip: tip, target: panel, action: sel)
            x.side = 28
            return x
        }
        bar = FloatingPill(orientation: .horizontal, views: [
            b("doc.on.doc", "Copy", #selector(ThumbnailPanel.copyImage)),
            b("pencil.tip.crop.circle", "Edit", #selector(ThumbnailPanel.edit)),
            b("pin", "Pin", #selector(ThumbnailPanel.pin)),
            b("folder", "Show in Finder", #selector(ThumbnailPanel.reveal)),
            b("xmark", "Dismiss", #selector(ThumbnailPanel.close_)),
        ])
        super.init(frame: .zero)
        bar.isHidden = true
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([
            bar.centerXAnchor.constraint(equalTo: centerXAnchor),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; panel.holdOpen() }
    override func mouseExited(with event: NSEvent) { hovering = false; panel.scheduleDismiss() }

    private var card: NSRect { bounds.insetBy(dx: 12, dy: 12) }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: card, xRadius: 12, yRadius: 12)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = NSColor.black.withAlphaComponent(0.55)
        sh.shadowBlurRadius = 12
        sh.shadowOffset = NSSize(width: 0, height: -4)
        sh.set()
        Neon.surface.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        let img = NSImage(cgImage: panel.image, size: .zero)
        let iw = CGFloat(panel.image.width), ih = CGFloat(panel.image.height)
        let f = max(card.width / iw, card.height / ih)    // aspect fill
        let r = NSRect(x: card.midX - iw * f / 2, y: card.midY - ih * f / 2, width: iw * f, height: ih * f)
        NSGraphicsContext.current?.imageInterpolation = .high
        img.draw(in: r)
        if hovering {
            NSColor.black.withAlphaComponent(0.25).setFill()
            card.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        path.lineWidth = 1
        (hovering ? Neon.pink.withAlphaComponent(0.8) : Neon.hairline).setStroke()
        path.stroke()
    }

    override func mouseDown(with event: NSEvent) { downPoint = event.locationInWindow }

    override func mouseUp(with event: NSEvent) {
        if event.clickCount == 2 { panel.edit() }
        downPoint = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4 else { return }
        downPoint = nil
        let item = NSDraggingItem(pasteboardWriter: panel.fileURL as NSURL)
        item.setDraggingFrame(card, contents: NSImage(cgImage: panel.image, size: card.size))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation != [] { panel.dismiss(animated: true) }
    }
}
