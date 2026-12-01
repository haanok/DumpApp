import AppKit

/// Shows the image with its annotations and turns mouse/keyboard input into editor actions.
/// All editor state lives in EditorWindowController; this view only maps coordinates.
final class CanvasView: NSView, NSTextFieldDelegate {
    weak var editor: EditorWindowController?

    /// Replaces the normal display (used by the Beautify preview).
    var previewImage: CGImage? { didSet { needsDisplay = true } }
    /// Rectangle being dragged by the crop / enhance tools (pixels).
    var selection: CGRect? { didSet { needsDisplay = true; editor?.canvasSelectionChanged() } }
    var cropAspect: CGFloat?

    private(set) var zoom: CGFloat = 1
    private var pan = CGPoint.zero

    private enum Drag { case none, selecting(CGPoint), creating, moving(CGPoint), handle(Int), panning(CGPoint) }
    private var drag = Drag.none

    private var textField: NSTextField?
    private var textEditID: UUID?          // existing annotation being edited
    private var textAnchor = CGPoint.zero  // where a new text goes
    private(set) var hiddenID: UUID?       // annotation hidden while its text is edited

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Geometry

    private var shownImage: CGImage? { previewImage ?? editor?.doc.base }

    /// Room kept free for the floating toolbars.
    private var available: CGRect {
        CGRect(x: 64, y: 68, width: max(10, bounds.width - 128), height: max(10, bounds.height - 68 - 72))
    }

    var imageRect: CGRect {
        guard let img = shownImage, let ed = editor else { return .zero }
        let pts = CGSize(width: CGFloat(img.width) / ed.scale, height: CGFloat(img.height) / ed.scale)
        guard pts.width > 0, pts.height > 0 else { return .zero }
        let avail = available
        let fit = min(1, avail.width / pts.width, avail.height / pts.height)
        let size = CGSize(width: pts.width * fit * zoom, height: pts.height * fit * zoom)
        return CGRect(x: avail.midX - size.width / 2 + pan.x, y: avail.midY - size.height / 2 + pan.y,
                      width: size.width, height: size.height)
    }

    /// Image pixels per view point.
    private var k: CGFloat {
        let r = imageRect
        guard let img = shownImage, r.width > 0 else { return 1 }
        return CGFloat(img.width) / r.width
    }

    /// Zoom relative to actual pixels (100% = one image point per screen point).
    var effectiveZoomPercent: Int {
        guard let ed = editor else { return 100 }
        return Int((ed.scale / k * 100).rounded())
    }

    func toPixel(_ v: CGPoint, clamp: Bool = false) -> CGPoint {
        let r = imageRect
        var p = CGPoint(x: (v.x - r.minX) * k, y: (v.y - r.minY) * k)
        if clamp, let img = shownImage {
            p.x = min(max(p.x, 0), CGFloat(img.width))
            p.y = min(max(p.y, 0), CGFloat(img.height))
        }
        return p
    }

    func toView(_ p: CGPoint) -> CGPoint {
        let r = imageRect
        return CGPoint(x: r.minX + p.x / k, y: r.minY + p.y / k)
    }

    func toView(_ rect: CGRect) -> CGRect {
        let o = toView(rect.origin)
        return CGRect(x: o.x, y: o.y, width: rect.width / k, height: rect.height / k)
    }

    // MARK: Zoom

    func setZoom(_ z: CGFloat, around v: CGPoint? = nil) {
        let newZoom = min(max(z, 0.25), 16)
        let anchor = v ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let before = toPixel(anchor)
        zoom = newZoom
        if newZoom <= 1 { pan = .zero }
        // Keep the pixel under the anchor in place.
        let after = toView(before)
        if newZoom > 1 { pan.x += anchor.x - after.x; pan.y += anchor.y - after.y }
        needsDisplay = true
        editor?.zoomChanged()
    }

    func resetZoom() { zoom = 1; pan = .zero; needsDisplay = true; editor?.zoomChanged() }

    override func magnify(with event: NSEvent) {
        setZoom(zoom * (1 + event.magnification), around: convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            setZoom(zoom * (1 + event.scrollingDeltaY * 0.01), around: convert(event.locationInWindow, from: nil))
            return
        }
        guard zoom > 1 else { return }
        pan.x += event.scrollingDeltaX
        pan.y += event.scrollingDeltaY
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        Neon.drawBackdrop(in: bounds)
        guard let ed = editor, let img = shownImage, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = imageRect
        let card = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)

        // Floating card: deep soft shadow plus a faint neon bloom.
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.6)
        shadow.shadowBlurRadius = 36
        shadow.shadowOffset = NSSize(width: 0, height: -16)
        shadow.set()
        Neon.bgBottom.setFill()
        card.fill()
        NSGraphicsContext.restoreGraphicsState()

        ctx.saveGState()
        card.addClip()
        ctx.translateBy(x: r.minX, y: r.minY)
        ctx.scaleBy(x: 1 / k, y: 1 / k)
        ctx.interpolationQuality = effectiveZoomPercent >= 300 ? .none : .high
        let px = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        Renderer.drawImage(img, in: px, ctx: ctx)
        if previewImage == nil {
            Renderer.draw(ed.doc.annotations.filter { $0.id != hiddenID }, env: ed.env, in: ctx)
        }
        ctx.restoreGState()

        NSColor(white: 1, alpha: 0.08).setStroke()
        card.lineWidth = 1
        card.stroke()

        guard previewImage == nil else { return }
        if let sel = ed.selectedAnnotation, sel.id != hiddenID { drawSelectionChrome(sel) }
        if let selection, selection.width > 0, selection.height > 0 { drawRegion(toView(selection), in: r, crop: ed.tool == .crop) }
    }

    private func drawSelectionChrome(_ ann: Annotation) {
        guard let ed = editor else { return }
        let b = toView(ann.bounds(ed.scale)).insetBy(dx: -4, dy: -4)
        let path = NSBezierPath(roundedRect: b, xRadius: 6, yRadius: 6)
        path.lineWidth = 1
        path.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.white.withAlphaComponent(0.7).setStroke()
        path.stroke()
        guard ann.hasHandles else { return }
        for p in [ann.a, ann.b] {
            let c = toView(p)
            let h = NSRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10)
            NSGraphicsContext.saveGraphicsState()
            Neon.glow(Neon.cyan, radius: 6, alpha: 0.7).set()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: h).fill()
            NSGraphicsContext.restoreGraphicsState()
            Neon.cyan.setStroke()
            let ring = NSBezierPath(ovalIn: h)
            ring.lineWidth = 2
            ring.stroke()
        }
    }

    private func drawRegion(_ v: CGRect, in r: CGRect, crop: Bool) {
        let dim = NSBezierPath(rect: r)
        dim.append(NSBezierPath(rect: v))
        dim.windingRule = .evenOdd
        Neon.bgBottom.withAlphaComponent(0.6).setFill()
        dim.fill()

        if crop {
            let thirds = NSBezierPath()
            for i in 1...2 {
                let x = v.minX + v.width * CGFloat(i) / 3, y = v.minY + v.height * CGFloat(i) / 3
                thirds.move(to: NSPoint(x: x, y: v.minY)); thirds.line(to: NSPoint(x: x, y: v.maxY))
                thirds.move(to: NSPoint(x: v.minX, y: y)); thirds.line(to: NSPoint(x: v.maxX, y: y))
            }
            thirds.lineWidth = 1
            NSColor.white.withAlphaComponent(0.25).setStroke()
            thirds.stroke()
        }

        NSGraphicsContext.saveGraphicsState()
        Neon.glow(Neon.cyan, radius: 8, alpha: 0.8).set()
        let border = NSBezierPath(rect: v.insetBy(dx: -0.5, dy: -0.5))
        border.lineWidth = 1.5
        Neon.cyan.setStroke()
        border.stroke()
        NSGraphicsContext.restoreGraphicsState()

        if let sel = selection {
            let text = "\(Int(sel.width)) × \(Int(sel.height))" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: Neon.mono(11, .semibold), .foregroundColor: Neon.ink]
            let s = text.size(withAttributes: attrs)
            var pill = NSRect(x: v.minX, y: v.minY - s.height - 12, width: s.width + 14, height: s.height + 6)
            if pill.minY < r.minY + 2 { pill.origin.y = v.minY + 6; pill.origin.x = v.minX + 6 }
            NSColor.white.withAlphaComponent(0.92).setFill()
            NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
            text.draw(at: NSPoint(x: pill.minX + 7, y: pill.minY + 3), withAttributes: attrs)
        }
    }

    // MARK: Cursor

    override func resetCursorRects() {
        guard let ed = editor else { return }
        let cursor: NSCursor
        switch ed.tool {
        case .select: cursor = .arrow
        case .text: cursor = .iBeam
        default: cursor = .crosshair
        }
        addCursorRect(imageRect, cursor: cursor)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        commitText()
        guard let ed = editor, previewImage == nil else { return }
        let v = convert(event.locationInWindow, from: nil)
        let p = toPixel(v)
        let inside = imageRect.contains(v)

        // Space or middle-drag style panning when zoomed: hold Option.
        if event.modifierFlags.contains(.option) && zoom > 1 { drag = .panning(v); return }

        switch ed.tool {
        case .select:
            if let sel = ed.selectedAnnotation, sel.hasHandles, let h = handle(at: v, for: sel) {
                ed.beginChange()
                drag = .handle(h)
            } else if let hit = ed.hitAnnotation(at: p) {
                ed.select(hit.id)
                if event.clickCount == 2 && hit.kind == .text {
                    beginTextEdit(existing: hit)
                    return
                }
                ed.beginChange()
                drag = .moving(p)
            } else {
                ed.select(nil)
                drag = zoom > 1 ? .panning(v) : .none
            }

        case .crop, .enhance:
            guard inside else { return }
            selection = nil
            drag = .selecting(toPixel(v, clamp: true))

        case .text:
            if let hit = ed.hitAnnotation(at: p), hit.kind == .text {
                ed.select(hit.id)
                beginTextEdit(existing: hit)
            } else if inside {
                textAnchor = p
                beginTextEdit(existing: nil)
            }

        case .number, .stamp:
            guard inside else { return }
            ed.placeAnnotation(at: p)

        case .picker:
            guard inside else { return }
            ed.pickColor(at: p)

        default:
            guard inside, let kind = ed.tool.kind else { return }
            ed.beginChange()
            ed.insertLive(ed.makeAnnotation(kind, points: [p, p]))
            drag = .creating
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let ed = editor else { return }
        let v = convert(event.locationInWindow, from: nil)
        let p = toPixel(v)
        let shift = event.modifierFlags.contains(.shift)

        switch drag {
        case .none:
            break
        case .selecting(let start):
            let c = toPixel(v, clamp: true)
            var w = c.x - start.x, h = c.y - start.y
            let aspect = cropAspect ?? (shift ? 1 : nil)
            if let aspect, ed.tool == .crop || shift {
                if abs(w) / aspect > abs(h) { h = (h < 0 ? -1 : 1) * abs(w) / aspect } else { w = (w < 0 ? -1 : 1) * abs(h) * aspect }
            }
            selection = CGRect(x: min(start.x, start.x + w), y: min(start.y, start.y + h), width: abs(w), height: abs(h))
                .integral.intersection(CGRect(x: 0, y: 0, width: ed.doc.base.width, height: ed.doc.base.height))
        case .creating:
            let minStep = 1.5 * k   // read before updating: k looks at the document
            ed.updateLive { ann in
                switch ann.kind {
                case .pencil, .marker:
                    if let last = ann.points.last, hypot(p.x - last.x, p.y - last.y) >= minStep {
                        ann.points.append(p)
                    }
                default:
                    ann.points[ann.points.count - 1] = shift ? self.constrained(ann.kind, from: ann.a, to: p) : p
                }
            }
        case .moving(let last):
            ed.updateSelected { $0.move(by: CGVector(dx: p.x - last.x, dy: p.y - last.y)) }
            drag = .moving(p)
        case .handle(let i):
            ed.updateSelected { ann in
                let idx = i == 0 ? 0 : ann.points.count - 1
                let other = i == 0 ? ann.b : ann.a
                ann.points[idx] = shift ? self.constrained(ann.kind, from: other, to: p) : p
            }
        case .panning(let start):
            pan.x += v.x - start.x
            pan.y += v.y - start.y
            drag = .panning(v)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let ed = editor else { return }
        switch drag {
        case .selecting:
            if let s = selection, s.width < 3 || s.height < 3 { selection = nil }
            if ed.tool == .enhance, let s = selection { ed.applyEnhance(s) }
        case .creating:
            ed.finishLive()
        case .moving, .handle:
            ed.endChange()
        default:
            break
        }
        drag = .none
        window?.invalidateCursorRects(for: self)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let ed = editor else { return }
        let p = toPixel(convert(event.locationInWindow, from: nil))
        if let hit = ed.hitAnnotation(at: p) {
            ed.select(hit.id)
            let menu = NSMenu()
            menu.addItem(withTitle: "Duplicate", action: #selector(EditorWindowController.duplicateSelected), keyEquivalent: "d").target = ed
            menu.addItem(withTitle: "Bring to Front", action: #selector(EditorWindowController.bringToFront), keyEquivalent: "").target = ed
            menu.addItem(withTitle: "Send to Back", action: #selector(EditorWindowController.sendToBack), keyEquivalent: "").target = ed
            menu.addItem(.separator())
            menu.addItem(withTitle: "Delete", action: #selector(EditorWindowController.deleteSelected), keyEquivalent: "").target = ed
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        } else if let color = ImageOps.sampleColor(ed.flattened(), at: p) {
            let menu = NSMenu()
            menu.addItem(withTitle: "Copy Color \(color.hexString)", action: #selector(EditorWindowController.copyHexFromMenu(_:)), keyEquivalent: "")
                .representedObject = color
            menu.items.first?.target = ed
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
    }

    private func handle(at v: CGPoint, for ann: Annotation) -> Int? {
        for (i, p) in [ann.a, ann.b].enumerated() where hypot(toView(p).x - v.x, toView(p).y - v.y) <= 9 {
            return i
        }
        return nil
    }

    /// Shift: lines snap to 45°, boxes become squares.
    private func constrained(_ kind: Annotation.Kind, from a: CGPoint, to p: CGPoint) -> CGPoint {
        let dx = p.x - a.x, dy = p.y - a.y
        switch kind {
        case .arrow, .line, .measure:
            let len = hypot(dx, dy)
            let ang = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            return CGPoint(x: a.x + cos(ang) * len, y: a.y + sin(ang) * len)
        default:
            let m = max(abs(dx), abs(dy))
            return CGPoint(x: a.x + (dx < 0 ? -m : m), y: a.y + (dy < 0 ? -m : m))
        }
    }

    // MARK: Text editing

    func beginTextEdit(existing: Annotation?) {
        guard let ed = editor else { return }
        commitText()
        let template = existing ?? ed.makeAnnotation(.text, points: [textAnchor])
        textEditID = existing?.id
        hiddenID = existing?.id
        textAnchor = template.a

        let field = NSTextField(string: template.text)
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = NSColor.black.withAlphaComponent(0.35)
        field.focusRingType = .none
        field.font = Neon.font(template.fontSize(ed.scale) / k, template.bold ? .bold : .medium)
        field.textColor = template.textBackground ? (template.color.isLight ? Neon.ink : .white) : template.color
        if template.textBackground { field.backgroundColor = template.color }
        field.delegate = self
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.placeholderString = "Type…"
        let origin = toView(template.a)
        field.frame = NSRect(x: origin.x - 2, y: origin.y - 1, width: 160, height: ceil(field.intrinsicContentSize.height) + 2)
        fitTextField(field)
        addSubview(field)
        textField = field
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.count, length: 0)
        needsDisplay = true
    }

    private func fitTextField(_ field: NSTextField) {
        let w = max(60, field.attributedStringValue.size().width + 24)
        field.frame.size.width = min(w, bounds.width - field.frame.minX - 8)
    }

    func controlTextDidChange(_ obj: Notification) {
        if let field = textField { fitTextField(field) }
    }

    func controlTextDidEndEditing(_ obj: Notification) { commitText() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            cancelText()
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            commitText()
            return true
        }
        return false
    }

    func commitText() {
        guard let field = textField else { return }
        textField = nil
        let text = field.stringValue
        field.delegate = nil
        field.removeFromSuperview()
        editor?.commitText(text, editing: textEditID, anchor: textAnchor)
        textEditID = nil
        hiddenID = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private func cancelText() {
        guard let field = textField else { return }
        textField = nil
        field.delegate = nil
        field.removeFromSuperview()
        textEditID = nil
        hiddenID = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    var isEditingText: Bool { textField != nil }

    // MARK: Keyboard

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, let ed = editor, !isEditingText else { return super.performKeyEquivalent(with: event) }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (mods, key) {
        case ([.command], "s"): ed.save()
        case ([.command, .shift], "s"): ed.saveAs()
        case ([.command], "c"): ed.copyImage()
        case ([.command], "z"): ed.undo()
        case ([.command, .shift], "z"): ed.redo()
        case ([.command], "v"): ed.paste()
        case ([.command], "d"): ed.duplicateSelected()
        case ([.command], "w"): ed.window?.performClose(nil)
        case ([.command], "a"): ed.setTool(.crop); selection = CGRect(x: 0, y: 0, width: ed.doc.base.width, height: ed.doc.base.height)
        case ([.command], "="), ([.command], "+"), ([.command, .shift], "="): setZoom(zoom * 1.25)
        case ([.command], "-"): setZoom(zoom / 1.25)
        case ([.command], "0"): resetZoom()
        case ([.command], "1"): setZoom(zoom * k / ed.scale)   // 100%: one image point per screen point
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard let ed = editor else { return super.keyDown(with: event) }
        if previewImage != nil {
            if event.keyCode == 53 { ed.cancelBeautify() }
            return
        }
        let shift = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 36, 76:                                   // Return
            ed.confirm()
        case 53:                                       // Esc
            if ShortcutSheet.dismiss() { return }
            if selection != nil { selection = nil }
            else if ed.selectedAnnotation != nil { ed.select(nil) }
            else { ed.closeAndCopy() }
        case 51, 117:                                  // Delete
            ed.deleteSelected()
        case 123, 124, 125, 126:                       // Arrows
            let step: CGFloat = (shift ? 10 : 1) * ed.scale
            var d = CGVector.zero
            switch event.keyCode {
            case 123: d.dx = -step
            case 124: d.dx = step
            case 125: d.dy = step
            default: d.dy = -step
            }
            if ed.selectedAnnotation != nil { ed.nudgeSelected(d) }
            else if var s = selection { s.origin.x += d.dx; s.origin.y += d.dy; selection = s }
        default:
            guard let ch = event.charactersIgnoringModifiers?.lowercased().first,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
                return super.keyDown(with: event)
            }
            if ch == "?" || ch == "/" {
                ed.showShortcuts()
            } else if let n = ch.wholeNumberValue, (1...Neon.palette.count).contains(n) {
                ed.selectColor(Neon.palette[n - 1])
            } else if let tool = Tool.allCases.first(where: { $0.key == ch }) {
                ed.setTool(tool)
            } else {
                super.keyDown(with: event)
            }
        }
    }
}
