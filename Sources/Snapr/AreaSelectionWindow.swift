import AppKit

final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// What the area picker is for; changes the hint text.
enum SelectionPurpose {
    case capture, ocr, record, scroll

    var hint: String {
        switch self {
        case .capture: "Drag to capture · click a window · F full screen · Tab snap · Esc"
        case .ocr: "Drag over text to copy it · click a window · Esc"
        case .record: "Drag the area to record · click a window · F full screen · Esc"
        case .scroll: "Drag the area to scroll-capture · click a window · Esc"
        }
    }
}

struct SelectionResult {
    let capture: DisplayCapture
    let rect: NSRect      // screen-local points, bottom-left origin
    let image: CGImage    // the frozen pixels inside `rect`
}

/// Shows the frozen capture of every display; the user drags a rectangle or clicks a window.
@MainActor
final class AreaSelectionController {
    private var windows: [OverlayWindow] = []
    private let onFinish: (SelectionResult?) -> Void
    private var finished = false

    init(captures: [DisplayCapture], purpose: SelectionPurpose, onFinish: @escaping (SelectionResult?) -> Void) {
        self.onFinish = onFinish
        let windowRects = Self.onScreenWindows()   // read before our overlays exist
        for capture in captures {
            let window = OverlayWindow(contentRect: capture.screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .screenSaver
            window.isOpaque = true
            window.backgroundColor = .black
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.acceptsMouseMovedEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let origin = capture.screen.frame.origin
            let local = windowRects.compactMap { r -> NSRect? in
                let l = r.offsetBy(dx: -origin.x, dy: -origin.y)
                return l.intersects(NSRect(origin: .zero, size: capture.screen.frame.size)) ? l : nil
            }
            let view = SelectionView(capture: capture, windows: local, hint: purpose.hint)
            view.onComplete = { [weak self] rect, image in
                self?.finish(SelectionResult(capture: capture, rect: rect, image: image))
            }
            view.onCancel = { [weak self] in self?.finish(nil) }
            window.contentView = view
            window.setFrame(capture.screen.frame, display: false)
            windows.append(window)
        }
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        let mouse = NSEvent.mouseLocation
        windows.forEach { $0.orderFrontRegardless() }
        let key = windows.first { NSMouseInRect(mouse, $0.frame, false) } ?? windows.first
        key?.makeKeyAndOrderFront(nil)
        if let key, let view = key.contentView { key.makeFirstResponder(view) }
        NSCursor.crosshair.set()
    }

    private func finish(_ result: SelectionResult?) {
        guard !finished else { return }
        finished = true
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        NSCursor.arrow.set()
        onFinish(result)
    }

    /// Normal app windows on screen, front to back, in Cocoa global coordinates.
    private static func onScreenWindows() -> [NSRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let me = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != me,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: dict),
                  r.width >= 40, r.height >= 40 else { return nil }
            return NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
        }
    }
}

final class SelectionView: NSView {
    var onComplete: ((NSRect, CGImage) -> Void)?
    var onCancel: (() -> Void)?

    private let capture: DisplayCapture
    private let nsImage: NSImage
    private let windowRects: [NSRect]
    private let hint: String
    private var snap = Prefs.windowSnap
    private var start: NSPoint?
    private var current: NSPoint?
    private var hoverWindow: NSRect?

    init(capture: DisplayCapture, windows: [NSRect], hint: String) {
        self.capture = capture
        self.nsImage = NSImage(cgImage: capture.image, size: capture.screen.frame.size)
        self.windowRects = windows
        self.hint = hint
        super.init(frame: NSRect(origin: .zero, size: capture.screen.frame.size))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    private var dragRect: NSRect? {
        guard let s = start, let c = current else { return nil }
        let r = NSRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(s.x - c.x), height: abs(s.y - c.y))
        return r.width >= 3 || r.height >= 3 ? r : nil
    }

    private func clamp(_ p: NSPoint) -> NSPoint {
        NSPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    private func updateHover(_ p: NSPoint) {
        let w = snap ? windowRects.first { $0.contains(p) }.map { $0.intersection(bounds) } : nil
        if w != hoverWindow { hoverWindow = w; needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        nsImage.draw(in: bounds)
        let focus = dragRect ?? (start == nil ? hoverWindow : nil)

        let dim = NSBezierPath(rect: bounds)
        if let focus { dim.append(NSBezierPath(rect: focus)); dim.windingRule = .evenOdd }
        Neon.bgTop.withAlphaComponent(0.5).setFill()
        dim.fill()

        if let focus {
            NSGraphicsContext.saveGraphicsState()
            Neon.glow(Neon.cyan, radius: 10, alpha: 0.8).set()
            let border = NSBezierPath(roundedRect: focus.insetBy(dx: -1, dy: -1), xRadius: dragRect == nil ? 8 : 2, yRadius: dragRect == nil ? 8 : 2)
            border.lineWidth = dragRect == nil ? 2 : 1.5
            Neon.cyan.withAlphaComponent(0.95).setStroke()
            border.stroke()
            NSGraphicsContext.restoreGraphicsState()
            drawSizePill(for: focus)
        }
        drawHint()
    }

    private func drawSizePill(for r: NSRect) {
        let text = "\(Int((r.width * capture.scale).rounded())) × \(Int((r.height * capture.scale).rounded()))" as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: Neon.mono(12, .semibold), .foregroundColor: Neon.text]
        let s = text.size(withAttributes: attrs)
        var origin = NSPoint(x: r.minX, y: r.minY - s.height - 16)
        if origin.y < 4 { origin = NSPoint(x: r.minX + 8, y: r.minY + 8) }
        origin.x = min(max(origin.x, 4), bounds.width - s.width - 24)
        let bg = NSRect(x: origin.x, y: origin.y, width: s.width + 20, height: s.height + 10)
        let pill = NSBezierPath(roundedRect: bg, xRadius: bg.height / 2, yRadius: bg.height / 2)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = NSColor.black.withAlphaComponent(0.5)
        sh.shadowBlurRadius = 10
        sh.shadowOffset = NSSize(width: 0, height: -3)
        sh.set()
        Neon.surface.setFill()
        pill.fill()
        NSGraphicsContext.restoreGraphicsState()
        Neon.hairline.setStroke()
        pill.stroke()
        text.draw(at: NSPoint(x: bg.minX + 10, y: bg.minY + 5), withAttributes: attrs)
    }

    private func drawHint() {
        guard window?.isKeyWindow == true else { return }
        var text = hint
        if !snap { text = text.replacingOccurrences(of: "Tab snap", with: "Tab snap (off)") }
        let attrs: [NSAttributedString.Key: Any] = [.font: Neon.font(12, .medium), .foregroundColor: Neon.text]
        let t = text as NSString
        let s = t.size(withAttributes: attrs)
        let bg = NSRect(x: bounds.midX - s.width / 2 - 16, y: bounds.maxY - 64, width: s.width + 32, height: s.height + 14)
        let pill = NSBezierPath(roundedRect: bg, xRadius: bg.height / 2, yRadius: bg.height / 2)
        Neon.surface.setFill()
        pill.fill()
        Neon.hairline.setStroke()
        pill.stroke()
        t.draw(at: NSPoint(x: bg.minX + 16, y: bg.minY + 7), withAttributes: attrs)
    }

    // MARK: Events

    override func mouseMoved(with event: NSEvent) {
        guard start == nil else { return }
        updateHover(convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        start = clamp(convert(event.locationInWindow, from: nil))
        current = start
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current = clamp(convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        current = clamp(convert(event.locationInWindow, from: nil))
        if let r = dragRect, r.width >= 3, r.height >= 3 {
            complete(r)
        } else if let w = hoverWindow {
            complete(w)                 // plain click on a highlighted window
        } else {
            start = nil; current = nil
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onCancel?()                                       // Esc
        case 48:                                                   // Tab
            snap.toggle()
            Prefs.windowSnap = snap
            updateHover(convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
            needsDisplay = true
        default:
            if event.charactersIgnoringModifiers?.lowercased() == "f" { complete(bounds) }
            else { super.keyDown(with: event) }
        }
    }

    private func complete(_ sel: NSRect) {
        let sx = CGFloat(capture.image.width) / bounds.width
        let sy = CGFloat(capture.image.height) / bounds.height
        // View is bottom-left origin; CGImage cropping is top-left.
        let pixelRect = CGRect(x: sel.minX * sx, y: (bounds.height - sel.maxY) * sy,
                               width: sel.width * sx, height: sel.height * sy).integral
        if let cropped = capture.image.cropping(to: pixelRect) {
            onComplete?(sel, cropped)
        } else {
            onCancel?()
        }
    }
}
