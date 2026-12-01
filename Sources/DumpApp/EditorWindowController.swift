import AppKit
import UniformTypeIdentifiers

/// Image + editable annotations. Value type, so undo is a stack of snapshots.
struct Doc {
    var base: CGImage
    var annotations: [Annotation] = []
    var nextNumber = 1
}

@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate, NSPopoverDelegate {
    var onClose: ((EditorWindowController) -> Void)?

    private(set) var doc: Doc { didSet { canvas.needsDisplay = true; updateStatus() } }
    let scale: CGFloat
    private var fileURL: URL
    private var undoStack: [Doc] = []
    private var redoStack: [Doc] = []
    private var dirty = false

    let canvas = CanvasView()
    private(set) var tool: Tool = .arrow
    private(set) var selectedID: UUID?
    private var liveID: UUID?

    // Current style, used for new annotations and applied to the selected one.
    private(set) var color: NSColor = Neon.defaultMark
    private var size: CGFloat = 4
    private var fill: Annotation.Fill = .stroke
    private var arrowStyle: Annotation.ArrowStyle = .single
    private var censorMode: Annotation.CensorMode = .pixelate
    private var neonShape: Annotation.NeonShape = .box
    private var bold = true
    private var textBackground = false
    private var stamp = "🔥"
    private var customColors: [NSColor] = []

    // UI
    private var toolButtons: [Tool: ToolButton] = [:]
    private let dock = FloatingPill(orientation: .horizontal)
    private let actions = FloatingPill(orientation: .vertical)
    private let inspector = FloatingPill(orientation: .horizontal)
    private let statusLabel = NSTextField(labelWithString: "")
    private var undoButton: ToolButton!
    private var redoButton: ToolButton!
    private var beautifyPopover: NSPopover?
    private var beautifyApplied = false

    // Censor caches for the current base image.
    private var cacheBase: CGImage?
    private var cachePixelated: CGImage?
    private var cacheBlurred: CGImage?

    init(image: CGImage, scale: CGFloat, fileURL: URL) {
        self.doc = Doc(base: image)
        self.scale = max(scale, 1)
        self.fileURL = fileURL
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 980, height: 620)
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Neon.bgBottom
        super.init(window: window)
        window.delegate = self
        canvas.editor = self
        buildLayout()
        sizeWindowToImage()
        setTool(.arrow)
        updateTitle()
        updateStatus()
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: AppTheme.didChange, object: nil)
    }

    private static func accent(for t: Tool) -> NSColor {
        t == .enhance ? Neon.yellow : (t == .censor ? Neon.cyan : Neon.pink)
    }

    @objc private func themeChanged() {
        window?.backgroundColor = Neon.bgBottom
        for (t, b) in toolButtons { b.accent = Self.accent(for: t) }
        for case let b as ToolButton in actions.stack.arrangedSubviews { b.accent = Neon.cyan }
        statusLabel.textColor = Neon.dimText
        if !Neon.palette.contains(where: { $0.hexString == color.hexString }) { color = Neon.defaultMark }
        rebuildInspector()
        window?.contentView?.markNeedsDisplayRecursively()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present() {
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(canvas)
    }

    // MARK: Layout

    private func buildLayout() {
        guard let content = window?.contentView else { return }

        let groups: [[Tool]] = [
            [.select, .crop],
            [.arrow, .line, .rect, .ellipse, .pencil, .marker, .text, .number, .stamp],
            [.censor, .spotlight, .neon, .enhance],
            [.loupe, .measure, .picker],
        ]
        for (i, group) in groups.enumerated() {
            if i > 0 { dock.stack.addArrangedSubview(FloatingPill.divider(vertical: true)) }
            for t in group {
                let b = ToolButton(symbol: t.symbol, tip: "\(t.title)  (\(t.key.uppercased()))", target: self, action: #selector(toolClicked(_:)))
                b.identifier = NSUserInterfaceItemIdentifier(t.rawValue)
                b.accent = Self.accent(for: t)
                toolButtons[t] = b
                dock.stack.addArrangedSubview(b)
            }
        }
        for group in groups.dropFirst() {
            if let last = group.last, let b = toolButtons[last] { dock.stack.setCustomSpacing(6, after: b) }
        }

        func action(_ symbol: String, _ tip: String, _ sel: Selector, accent: NSColor = Neon.cyan) -> ToolButton {
            let b = ToolButton(symbol: symbol, tip: tip, target: self, action: sel)
            b.accent = accent
            return b
        }
        undoButton = action("arrow.uturn.backward", "Undo (⌘Z)", #selector(undo))
        redoButton = action("arrow.uturn.forward", "Redo (⇧⌘Z)", #selector(redo))
        for v in [
            undoButton!, redoButton!,
            FloatingPill.divider(vertical: false),
            action("text.viewfinder", "Recognize text & QR codes", #selector(recognizeText)),
            action("wand.and.stars", "Auto-redact…", #selector(showRedactMenu(_:))),
            action("slider.horizontal.3", "Adjust & transform…", #selector(showAdjustMenu(_:))),
            action("photo.artframe", "Beautify", #selector(showBeautify(_:))),
            FloatingPill.divider(vertical: false),
            action("pin", "Pin to screen", #selector(pinImage)),
            action("doc.on.doc", "Copy (⌘C)", #selector(copyImage)),
            action("square.and.arrow.down", "Save (⌘S)", #selector(save)),
            FloatingPill.divider(vertical: false),
            action("keyboard", "Keyboard shortcuts (?)", #selector(showShortcuts)),
        ] as [NSView] {
            actions.stack.addArrangedSubview(v)
        }
        actions.radius = 20

        statusLabel.font = Neon.mono(11)
        statusLabel.textColor = Neon.dimText

        for v in [canvas, dock, actions, inspector, statusLabel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            canvas.topAnchor.constraint(equalTo: content.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            dock.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            dock.centerXAnchor.constraint(equalTo: content.centerXAnchor),

            actions.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            actions.centerYAnchor.constraint(equalTo: content.centerYAnchor, constant: 10),

            inspector.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            inspector.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            inspector.heightAnchor.constraint(equalToConstant: 40),

            statusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            statusLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -26),
        ])
    }

    private func sizeWindowToImage() {
        guard let window else { return }
        let visible = (NSScreen.underMouse ?? NSScreen.screens[0]).visibleFrame
        let pts = NSSize(width: CGFloat(doc.base.width) / scale, height: CGFloat(doc.base.height) / scale)
        let size = NSSize(width: min(visible.width * 0.9, max(window.minSize.width, pts.width + 140)),
                          height: min(visible.height * 0.9, max(window.minSize.height, pts.height + 150)))
        window.setContentSize(size)
        let frame = window.frame
        window.setFrameOrigin(NSPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2))
    }

    private func updateTitle() {
        window?.title = fileURL.lastPathComponent + (dirty ? " — Edited" : "")
        window?.isDocumentEdited = dirty
    }

    private func updateStatus() {
        statusLabel.stringValue = "\(doc.base.width) × \(doc.base.height)  ·  \(canvas.effectiveZoomPercent)%"
        undoButton?.isEnabled = !undoStack.isEmpty
        redoButton?.isEnabled = !redoStack.isEmpty
    }

    func zoomChanged() { updateStatus() }
    func canvasSelectionChanged() { if tool == .crop { rebuildInspector() } }

    // MARK: Inspector

    /// The kind whose style controls are shown: the selected annotation's, or the tool's.
    private var styleKind: Annotation.Kind? { selectedAnnotation?.kind ?? tool.kind }

    private func rebuildInspector() {
        inspector.stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var views: [NSView] = []

        switch tool {
        case .crop:
            views.append(FloatingPill.label("Aspect"))
            for (label, value) in [("Free", nil), ("1:1", 1.0), ("4:3", 4.0 / 3), ("16:9", 16.0 / 9), ("9:16", 9.0 / 16)] as [(String, CGFloat?)] {
                let b = PillButton(label, accent: Neon.cyan, primary: false, target: self, action: #selector(aspectClicked(_:)))
                b.isOn = canvas.cropAspect == value
                b.tag = Int((value ?? 0) * 1000)
                views.append(b)
            }
            views.append(FloatingPill.divider(vertical: true))
            let apply = PillButton("Crop  ↩", accent: Neon.cyan, target: self, action: #selector(applyCrop))
            apply.isEnabled = canvas.selection != nil
            views.append(apply)
            inspector.stack.setViews(views, in: .leading)
            return
        case .enhance:
            views.append(FloatingPill.label("Drag over an area to lift it out"))
            views.append(FloatingPill.divider(vertical: true))
            views += colorSwatches()
            inspector.stack.setViews(views, in: .leading)
            return
        case .picker:
            views.append(FloatingPill.label("Click to pick a color · hex is copied"))
            views.append(FloatingPill.divider(vertical: true))
            views += colorSwatches()
            inspector.stack.setViews(views, in: .leading)
            return
        case .select where selectedAnnotation == nil:
            views.append(FloatingPill.label("Click an annotation to edit it · ⌥-drag or scroll to pan when zoomed"))
            inspector.stack.setViews(views, in: .leading)
            return
        default:
            break
        }

        guard let kind = styleKind else { return }
        if kind != .image && !(kind == .censor && censorModeForUI != .solid) && kind != .stamp {
            views += colorSwatches()
        }
        if [.arrow, .line, .rect, .ellipse, .pencil, .marker, .text, .number, .stamp, .neon, .loupe, .measure].contains(kind) {
            views.append(FloatingPill.divider(vertical: true))
            let slider = NSSlider(value: Double(sizeForUI), minValue: 1, maxValue: 12, target: self, action: #selector(sizeChanged(_:)))
            slider.controlSize = .small
            slider.trackFillColor = color
            slider.widthAnchor.constraint(equalToConstant: 96).isActive = true
            slider.toolTip = "Size"
            views.append(slider)
        }

        func styleButtons<T: RawRepresentable>(_ items: [(String, String, T)], current: T, sel: Selector) -> [NSView] where T.RawValue == Int {
            items.map { symbol, tip, value in
                let b = ToolButton(symbol: symbol, tip: tip, target: self, action: sel)
                b.side = 30
                b.tag = value.rawValue
                b.isOn = value.rawValue == current.rawValue
                b.accent = Neon.cyan
                return b
            }
        }

        let sel = selectedAnnotation
        switch kind {
        case .arrow:
            views.append(FloatingPill.divider(vertical: true))
            views += styleButtons([("arrow.right", "Arrow", Annotation.ArrowStyle.single),
                                   ("arrow.left.and.right", "Double arrow", .double),
                                   ("chevron.right", "Open arrow", .open),
                                   ("arrowshape.right.fill", "Bold arrow", .thick)],
                                  current: sel?.arrowStyle ?? arrowStyle, sel: #selector(arrowStyleClicked(_:)))
        case .rect, .ellipse:
            views.append(FloatingPill.divider(vertical: true))
            let shape = kind == .rect ? "square" : "circle"
            views += styleButtons([(shape, "Outline", Annotation.Fill.stroke),
                                   ("\(shape).lefthalf.filled", "Outline + tint", .both),
                                   ("\(shape).fill", "Filled", .fill)],
                                  current: sel?.fill ?? fill, sel: #selector(fillClicked(_:)))
        case .censor:
            views.append(FloatingPill.divider(vertical: true))
            views += styleButtons([("square.grid.3x3.fill", "Pixelate", Annotation.CensorMode.pixelate),
                                   ("drop.fill", "Blur", .blur),
                                   ("square.fill", "Solid fill", .solid)],
                                  current: censorModeForUI, sel: #selector(censorClicked(_:)))
        case .neon:
            views.append(FloatingPill.divider(vertical: true))
            views += styleButtons([("square.dashed", "Neon box", Annotation.NeonShape.box),
                                   ("circle.dashed", "Neon ring", .ring)],
                                  current: sel?.neon ?? neonShape, sel: #selector(neonClicked(_:)))
        case .text:
            views.append(FloatingPill.divider(vertical: true))
            let b = ToolButton(symbol: "bold", tip: "Bold", target: self, action: #selector(toggleBold))
            b.side = 30; b.isOn = sel?.bold ?? bold; b.accent = Neon.cyan
            let bg = ToolButton(symbol: "character.textbox", tip: "Background", target: self, action: #selector(toggleTextBackground))
            bg.side = 30; bg.isOn = sel?.textBackground ?? textBackground; bg.accent = Neon.cyan
            views += [b, bg]
        case .stamp:
            views.append(FloatingPill.divider(vertical: true))
            let b = ToolButton(symbol: "face.smiling", tip: "Choose emoji or image", target: self, action: #selector(showStampPicker(_:)))
            b.glyph = sel?.stamp ?? stamp
            b.side = 34
            views.append(b)
        default:
            break
        }

        if sel != nil {
            views.append(FloatingPill.divider(vertical: true))
            let del = ToolButton(symbol: "trash", tip: "Delete (⌫)", target: self, action: #selector(deleteSelected))
            del.side = 30
            views.append(del)
        }
        inspector.stack.setViews(views, in: .leading)
    }

    private var sizeForUI: CGFloat { selectedAnnotation?.size ?? size }
    private var censorModeForUI: Annotation.CensorMode { selectedAnnotation?.censor ?? censorMode }

    private func colorSwatches() -> [NSView] {
        let current = selectedAnnotation?.color ?? color
        var colors = Neon.palette
        colors += customColors.filter { c in !colors.contains { $0.hexString == c.hexString } }
        return colors.enumerated().map { i, c in
            let name = i < Neon.paletteNames.count ? "\(Neon.paletteNames[i]) (\(i + 1))" : c.hexString
            let s = SwatchButton(color: c, tip: name, target: self, action: #selector(swatchClicked(_:)))
            s.isSelected = c.hexString == current.hexString
            return s
        }
    }

    // MARK: Inspector actions

    @objc private func toolClicked(_ sender: ToolButton) {
        guard let raw = sender.identifier?.rawValue, let t = Tool(rawValue: raw) else { return }
        setTool(t)
    }

    func setTool(_ t: Tool) {
        canvas.commitText()
        tool = t
        if t != .select { selectedID = nil }
        if t != .crop && t != .enhance { canvas.selection = nil }
        for (k, b) in toolButtons { b.isOn = k == t }
        rebuildInspector()
        window?.invalidateCursorRects(for: canvas)
        canvas.needsDisplay = true
    }

    @objc private func swatchClicked(_ sender: SwatchButton) { selectColor(sender.color) }

    func selectColor(_ c: NSColor) {
        color = c
        restyleSelected { $0.color = c }
        rebuildInspector()
    }

    @objc private func sizeChanged(_ sender: NSSlider) {
        size = CGFloat(sender.doubleValue.rounded())
        if let id = selectedID, let i = index(of: id) {
            // Slider drags would flood the undo stack; snapshot once, when the drag starts.
            if NSApp.currentEvent?.type == .leftMouseDown { pushUndo() }
            doc.annotations[i].size = size
        }
    }

    @objc private func arrowStyleClicked(_ sender: NSButton) {
        arrowStyle = Annotation.ArrowStyle(rawValue: sender.tag) ?? .single
        restyleSelected { $0.arrowStyle = self.arrowStyle }
        rebuildInspector()
    }

    @objc private func fillClicked(_ sender: NSButton) {
        fill = Annotation.Fill(rawValue: sender.tag) ?? .stroke
        restyleSelected { $0.fill = self.fill }
        rebuildInspector()
    }

    @objc private func censorClicked(_ sender: NSButton) {
        censorMode = Annotation.CensorMode(rawValue: sender.tag) ?? .pixelate
        restyleSelected { $0.censor = self.censorMode }
        rebuildInspector()
    }

    @objc private func neonClicked(_ sender: NSButton) {
        neonShape = Annotation.NeonShape(rawValue: sender.tag) ?? .box
        restyleSelected { $0.neon = self.neonShape }
        rebuildInspector()
    }

    @objc private func toggleBold() {
        bold = !(selectedAnnotation?.bold ?? bold)
        restyleSelected { $0.bold = self.bold }
        rebuildInspector()
    }

    @objc private func toggleTextBackground() {
        textBackground = !(selectedAnnotation?.textBackground ?? textBackground)
        restyleSelected { $0.textBackground = self.textBackground }
        rebuildInspector()
    }

    @objc private func aspectClicked(_ sender: NSButton) {
        canvas.cropAspect = sender.tag == 0 ? nil : CGFloat(sender.tag) / 1000
        if let a = canvas.cropAspect, let s = canvas.selection {
            // Re-shape the existing selection around its center.
            var r = s
            if r.width / r.height > a { r.size.width = r.height * a } else { r.size.height = r.width / a }
            r.origin = CGPoint(x: s.midX - r.width / 2, y: s.midY - r.height / 2)
            canvas.selection = r.integral
        }
        rebuildInspector()
    }

    @objc private func showStampPicker(_ sender: NSView) {
        let picker = StampPicker { [weak self] choice in
            guard let self else { return }
            switch choice {
            case .emoji(let e):
                self.stamp = e
                self.restyleSelected { $0.stamp = e }
                self.rebuildInspector()
            case .image:
                self.chooseImageLayer()
            }
        }
        picker.show(relativeTo: sender)
    }

    // MARK: Document model

    var selectedAnnotation: Annotation? { selectedID.flatMap { id in doc.annotations.first { $0.id == id } } }

    private func index(of id: UUID) -> Int? { doc.annotations.firstIndex { $0.id == id } }

    var env: RenderEnv {
        if doc.annotations.contains(where: { $0.kind == .censor }) && cacheBase !== doc.base {
            cacheBase = doc.base
            cachePixelated = ImageOps.pixelated(doc.base, scale: scale)
            cacheBlurred = ImageOps.blurred(doc.base, scale: scale)
        }
        let fresh = cacheBase === doc.base
        return RenderEnv(base: doc.base, scale: scale, pixelated: fresh ? cachePixelated : nil, blurred: fresh ? cacheBlurred : nil)
    }

    func flattened() -> CGImage { Renderer.flatten(doc.annotations, env: env) ?? doc.base }

    func makeAnnotation(_ kind: Annotation.Kind, points: [CGPoint]) -> Annotation {
        var a = Annotation(kind: kind, points: points)
        a.color = color
        a.size = size
        a.fill = fill
        a.arrowStyle = arrowStyle
        a.censor = censorMode
        a.neon = neonShape
        a.bold = bold
        a.textBackground = textBackground
        a.stamp = stamp
        if kind == .spotlight { a.color = .white }
        if kind == .loupe && color.hexString == Swatch.ink.hexString { a.color = .white }
        return a
    }

    private func pushUndo() {
        undoStack.append(doc)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
        dirty = true
        updateTitle()
        updateStatus()
    }

    func beginChange() { pushUndo() }
    func endChange() { rebuildInspector() }

    /// Edits an annotation on a copy, then writes it back. Mutating `doc.annotations[i]` in
    /// place would hold exclusive access to `doc` while the closure runs, so any closure that
    /// reads the document (directly or through the canvas) would crash.
    private func modify(_ id: UUID, _ f: (inout Annotation) -> Void) {
        guard let i = index(of: id) else { return }
        var a = doc.annotations[i]
        f(&a)
        doc.annotations[i] = a
    }

    private func restyleSelected(_ f: (inout Annotation) -> Void) {
        guard let id = selectedID, index(of: id) != nil else { return }
        pushUndo()
        modify(id, f)
    }

    func updateSelected(_ f: (inout Annotation) -> Void) {
        guard let id = selectedID else { return }
        modify(id, f)
    }

    func insertLive(_ a: Annotation) {
        doc.annotations.append(a)
        liveID = a.id
        selectedID = a.id
    }

    func updateLive(_ f: (inout Annotation) -> Void) {
        guard let id = liveID else { return }
        modify(id, f)
    }

    func finishLive() {
        defer { liveID = nil }
        guard let id = liveID, let i = index(of: id) else { return }
        if doc.annotations[i].isDegenerate(scale) {
            doc.annotations.remove(at: i)
            selectedID = nil
            if let prev = undoStack.popLast() { doc = prev }
            updateStatus()
            return
        }
        selectedID = id
        rebuildInspector()
    }

    func select(_ id: UUID?) {
        selectedID = id
        if let a = selectedAnnotation { syncStyle(from: a) }
        rebuildInspector()
        canvas.needsDisplay = true
    }

    /// Picking an annotation makes its style the current style.
    private func syncStyle(from a: Annotation) {
        color = a.color
        size = a.size
        switch a.kind {
        case .arrow: arrowStyle = a.arrowStyle
        case .rect, .ellipse: fill = a.fill
        case .censor: censorMode = a.censor
        case .neon: neonShape = a.neon
        case .text: bold = a.bold; textBackground = a.textBackground
        case .stamp: stamp = a.stamp
        default: break
        }
    }

    func hitAnnotation(at p: CGPoint) -> Annotation? {
        doc.annotations.last { $0.hit(p, scale) }
    }

    func placeAnnotation(at p: CGPoint) {
        guard let kind = tool.kind else { return }
        pushUndo()
        var a = makeAnnotation(kind, points: [p])
        if kind == .number {
            a.number = doc.nextNumber
            doc.nextNumber += 1
        }
        doc.annotations.append(a)
        selectedID = a.id
        rebuildInspector()
    }

    func commitText(_ text: String, editing id: UUID?, anchor: CGPoint) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id, let i = index(of: id) {
            guard doc.annotations[i].text != text else { return }
            pushUndo()
            if trimmed.isEmpty { doc.annotations.remove(at: i); selectedID = nil }
            else { doc.annotations[i].text = text }
        } else if !trimmed.isEmpty {
            pushUndo()
            var a = makeAnnotation(.text, points: [anchor])
            a.text = text
            doc.annotations.append(a)
            selectedID = a.id
        }
        rebuildInspector()
    }

    @objc func deleteSelected() {
        guard let id = selectedID, let i = index(of: id) else { NSSound.beep(); return }
        pushUndo()
        doc.annotations.remove(at: i)
        selectedID = nil
        rebuildInspector()
    }

    @objc func duplicateSelected() {
        guard var copy = selectedAnnotation else { return }
        pushUndo()
        copy = Annotation(copying: copy)
        copy.move(by: CGVector(dx: 16 * scale, dy: 16 * scale))
        doc.annotations.append(copy)
        selectedID = copy.id
        rebuildInspector()
    }

    @objc func bringToFront() {
        guard let id = selectedID, let i = index(of: id) else { return }
        pushUndo()
        doc.annotations.append(doc.annotations.remove(at: i))
    }

    @objc func sendToBack() {
        guard let id = selectedID, let i = index(of: id) else { return }
        pushUndo()
        doc.annotations.insert(doc.annotations.remove(at: i), at: 0)
    }

    func nudgeSelected(_ d: CGVector) {
        guard let id = selectedID, let i = index(of: id) else { return }
        pushUndo()
        doc.annotations[i].move(by: d)
    }

    // MARK: Undo

    @objc func undo() {
        guard let prev = undoStack.popLast() else { NSSound.beep(); return }
        redoStack.append(doc)
        doc = prev
        afterHistoryJump()
    }

    @objc func redo() {
        guard let next = redoStack.popLast() else { NSSound.beep(); return }
        undoStack.append(doc)
        doc = next
        afterHistoryJump()
    }

    private func afterHistoryJump() {
        if let id = selectedID, index(of: id) == nil { selectedID = nil }
        canvas.selection = nil
        dirty = true
        updateTitle()
        updateStatus()
        rebuildInspector()
    }

    // MARK: Raster operations (burn annotations in, then transform)

    private func bake(_ op: (CGImage) -> CGImage?) {
        guard let out = op(flattened()) else { NSSound.beep(); return }
        replaceBase(out)
    }

    private func replaceBase(_ image: CGImage) {
        pushUndo()
        doc = Doc(base: image, annotations: [], nextNumber: doc.nextNumber)
        selectedID = nil
        canvas.selection = nil
        canvas.resetZoom()
        rebuildInspector()
    }

    @objc func applyCrop() {
        guard let sel = canvas.selection else { NSSound.beep(); return }
        bake { ImageOps.crop($0, to: sel) }
        setTool(.select)
    }

    func applyEnhance(_ rect: CGRect) {
        let idx = Neon.palette.firstIndex { $0.hexString == color.hexString } ?? 0
        let rim = Neon.palette[(idx + 1) % 5]
        let glowColor = color
        bake { ImageOps.enhance($0, region: rect, scale: scale, glow: glowColor.cgColor, rim: rim.cgColor) }
    }

    func pickColor(at p: CGPoint) {
        guard let c = ImageOps.sampleColor(flattened(), at: p) else { return }
        if !customColors.contains(where: { $0.hexString == c.hexString }) {
            customColors.insert(c, at: 0)
            customColors = Array(customColors.prefix(3))
        }
        copyHex(c)
        color = c
        rebuildInspector()
    }

    @objc func copyHexFromMenu(_ sender: NSMenuItem) {
        if let c = sender.representedObject as? NSColor { copyHex(c) }
    }

    private func copyHex(_ c: NSColor) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(c.hexString, forType: .string)
        HUD.show("\(c.hexString) copied", symbol: "eyedropper", in: window)
    }

    /// Return key: crop when a crop area exists, otherwise copy and close.
    func confirm() {
        if tool == .crop, canvas.selection != nil { applyCrop() } else { closeAndCopy() }
    }

    // MARK: Adjust menu

    @objc private func showAdjustMenu(_ sender: NSView) {
        let menu = NSMenu()
        let presets = NSMenuItem(title: "Filters", action: nil, keyEquivalent: "")
        presets.isEnabled = false
        menu.addItem(presets)
        for p in ImageOps.Adjust.allCases where p != .invert {
            let item = menu.addItem(withTitle: p.title, action: #selector(adjustClicked(_:)), keyEquivalent: "")
            item.representedObject = p.rawValue
            item.target = self
        }
        menu.addItem(.separator())
        let invert = menu.addItem(withTitle: "Invert Colors", action: #selector(adjustClicked(_:)), keyEquivalent: "")
        invert.representedObject = ImageOps.Adjust.invert.rawValue
        invert.target = self
        menu.addItem(withTitle: "Flip Horizontal", action: #selector(flipH), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Flip Vertical", action: #selector(flipV), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Remove Background", action: #selector(removeBackground), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: -8, y: sender.bounds.height), in: sender)
    }

    @objc private func adjustClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let p = ImageOps.Adjust(rawValue: raw) else { return }
        bake { ImageOps.adjust($0, p) }
    }

    @objc private func flipH() { bake { ImageOps.flipped($0, horizontal: true) } }
    @objc private func flipV() { bake { ImageOps.flipped($0, horizontal: false) } }

    @objc private func removeBackground() {
        let input = flattened()
        HUD.show("Removing background…", symbol: "wand.and.stars", in: window)
        Task {
            if let out = await VisionOps.removeBackground(input) { replaceBase(out) }
            else { HUD.show("No subject found", symbol: "exclamationmark.triangle.fill", in: window) }
        }
    }

    // MARK: OCR & redaction

    @objc func recognizeText() {
        var input = flattened()
        if let sel = canvas.selection, let cropped = ImageOps.crop(input, to: sel) { input = cropped }
        Task {
            let result = await VisionOps.recognize(input)
            if result.text.isEmpty && result.codes.isEmpty {
                HUD.show("No text found", symbol: "text.magnifyingglass", in: window)
                return
            }
            let copy = result.text.isEmpty ? result.codes.joined(separator: "\n") : result.text
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(copy, forType: .string)
            TextResultPanel.show(result)
        }
    }

    @objc private func showRedactMenu(_ sender: NSView) {
        let menu = NSMenu()
        for (title, raw) in [("Personal info & secrets", VisionOps.RedactKinds.personal.rawValue),
                             ("Faces", VisionOps.RedactKinds.faces.rawValue),
                             ("Personal info + faces", VisionOps.RedactKinds([.personal, .faces]).rawValue),
                             ("All text", VisionOps.RedactKinds.allText.rawValue)] {
            let item = menu.addItem(withTitle: title, action: #selector(redactClicked(_:)), keyEquivalent: "")
            item.tag = raw
            item.target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: -8, y: sender.bounds.height), in: sender)
    }

    @objc private func redactClicked(_ sender: NSMenuItem) {
        let input = doc.base
        let kinds = VisionOps.RedactKinds(rawValue: sender.tag)
        Task {
            let rects = await VisionOps.redactionRects(input, kinds: kinds)
            guard !rects.isEmpty else {
                HUD.show("Nothing to redact found", symbol: "checkmark.shield.fill", in: window)
                return
            }
            pushUndo()
            for r in rects {
                var a = makeAnnotation(.censor, points: [r.origin, CGPoint(x: r.maxX, y: r.maxY)])
                a.censor = .pixelate
                doc.annotations.append(a)
            }
            HUD.show("Redacted \(rects.count) area\(rects.count == 1 ? "" : "s") · editable", symbol: "checkmark.shield.fill", in: window)
            setTool(.select)
        }
    }

    // MARK: Beautify

    @objc private func showBeautify(_ sender: NSView) {
        let flat = flattened()
        let controller = BeautifyController { [weak self] style in
            guard let self else { return }
            self.canvas.previewImage = ImageOps.beautify(flat, style: style, scale: self.scale)
        } onApply: { [weak self] style in
            guard let self, let out = ImageOps.beautify(flat, style: style, scale: self.scale) else { return }
            self.beautifyApplied = true
            self.beautifyPopover?.close()
            self.canvas.previewImage = nil
            self.replaceBase(out)
        }
        let pop = NSPopover()
        pop.contentViewController = controller
        pop.behavior = .transient
        pop.appearance = NSAppearance(named: .darkAqua)
        pop.delegate = self
        beautifyApplied = false
        beautifyPopover = pop
        canvas.previewImage = ImageOps.beautify(flat, style: controller.style, scale: scale)
        pop.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minX)
    }

    func cancelBeautify() {
        beautifyPopover?.close()
        canvas.previewImage = nil
    }

    func popoverDidClose(_ notification: Notification) {
        if !beautifyApplied { canvas.previewImage = nil }
        beautifyPopover = nil
    }

    // MARK: Layers from outside

    func paste() {
        let pb = NSPasteboard.general
        guard let img = NSImage(pasteboard: pb)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { NSSound.beep(); return }
        addImageLayer(img)
    }

    private func chooseImageLayer() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url,
                  let img = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            self?.addImageLayer(img)
        }
    }

    private func addImageLayer(_ img: CGImage) {
        let W = CGFloat(doc.base.width), H = CGFloat(doc.base.height)
        let f = min(1, W * 0.6 / CGFloat(img.width), H * 0.6 / CGFloat(img.height))
        let w = CGFloat(img.width) * f, h = CGFloat(img.height) * f
        let origin = CGPoint(x: (W - w) / 2, y: (H - h) / 2)
        pushUndo()
        var a = makeAnnotation(.image, points: [origin, CGPoint(x: origin.x + w, y: origin.y + h)])
        a.image = img
        doc.annotations.append(a)
        setTool(.select)
        select(a.id)
    }

    @objc func showShortcuts() { ShortcutSheet.toggle(.image, in: window) }

    // MARK: Output

    @objc func copyImage() {
        Storage.copyToPasteboard(flattened())
        HUD.show("Copied", symbol: "doc.on.doc.fill", in: window)
    }

    @objc func pinImage() {
        PinManager.shared.pin(flattened(), scale: scale, sourceURL: fileURL)
    }

    @objc func save() {
        do {
            try Storage.write(flattened(), to: fileURL, scale: scale)
            dirty = false
            updateTitle()
            HUD.show("Saved \(fileURL.lastPathComponent)", symbol: "checkmark.circle.fill", in: window)
        } catch {
            presentError(error)
        }
    }

    @objc func saveAs() {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic]
        panel.directoryURL = fileURL.deletingLastPathComponent()
        panel.nameFieldStringValue = fileURL.lastPathComponent
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            self.fileURL = url
            self.save()
        }
    }

    /// Esc: copy to clipboard and close.
    func closeAndCopy() {
        Storage.copyToPasteboard(flattened())
        window?.performClose(nil)
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        canvas.commitText()
        if dirty { try? Storage.write(flattened(), to: fileURL, scale: scale) }   // keep edits in the screenshots folder
        onClose?(self)
    }
}

extension Annotation {
    /// Same content, new identity.
    init(copying other: Annotation) {
        self.init(kind: other.kind, points: other.points)
        color = other.color; size = other.size; fill = other.fill; arrowStyle = other.arrowStyle
        censor = other.censor; neon = other.neon; text = other.text; bold = other.bold
        textBackground = other.textBackground; number = other.number; stamp = other.stamp; image = other.image
    }
}
