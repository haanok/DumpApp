import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Frames + per-frame delays of an animated GIF.
struct GIFDoc {
    var frames: [CGImage]
    var delays: [Double]
    var loopCount = 0   // 0 = forever

    var totalDuration: Double { delays.reduce(0, +) }

    static func load(_ url: URL) -> GIFDoc? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(src)
        guard count > 0 else { return nil }
        var frames: [CGImage] = []
        var delays: [Double] = []
        for i in 0..<count {
            guard let img = CGImageSourceCreateImageAtIndex(src, i, nil) else { continue }
            let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
            let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            var d = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
            if d < 0.02 { d = 0.1 }   // browsers treat tiny delays as 0.1 s
            frames.append(img)
            delays.append(d)
        }
        let container = CGImageSourceCopyProperties(src, nil) as? [CFString: Any]
        let loop = (container?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFLoopCount] as? Int ?? 0
        return GIFDoc(frames: frames, delays: delays, loopCount: loop)
    }

    /// Writes the GIF, optionally scaled down to `maxWidth` (0 = original size).
    func write(to url: URL, maxWidth: CGFloat = 0) throws {
        var out = frames
        if maxWidth > 0, let w = frames.first?.width, CGFloat(w) > maxWidth {
            let factor = CGFloat(w) / maxWidth
            out = frames.compactMap { ImageOps.downscaled($0, by: factor) }
        }
        try GIFExporter.write(out, delays: delays, loopCount: loopCount, to: url)
    }
}

/// Frame-by-frame GIF editor: play, select frames, delete / duplicate / keep selection,
/// reverse, boomerang, per-frame timing, loop and export size.
@MainActor
final class GIFEditorWindowController: NSWindowController, NSWindowDelegate {
    var onClose: ((NSWindowController) -> Void)?

    private var doc: GIFDoc { didSet { refresh() } }
    private var fileURL: URL
    private var undoStack: [GIFDoc] = []
    private var redoStack: [GIFDoc] = []
    private var dirty = false
    private var current = 0
    private var selection: Set<Int> = []
    private var timer: Timer?
    private var exportWidth: CGFloat = 0

    private let preview = GIFPreviewView()
    private let strip = FrameStripView()
    private let scroll = NSScrollView()
    private let counter = NSTextField(labelWithString: "")
    private let delayLabel = NSTextField(labelWithString: "")
    private var delaySlider: NSSlider!
    private var playButton: ToolButton!
    private var loopButtons: [PillButton] = []
    private var widthButtons: [PillButton] = []

    static func open(_ url: URL) -> GIFEditorWindowController? {
        guard let doc = GIFDoc.load(url) else { return nil }
        let c = GIFEditorWindowController(doc: doc, url: url, dirty: false)
        c.present()
        return c
    }

    init(doc: GIFDoc, url: URL, dirty: Bool) {
        self.doc = doc
        self.fileURL = url
        self.dirty = dirty
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 900, height: 600)
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Neon.bgBottom
        super.init(window: window)
        window.delegate = self
        buildLayout()
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present() {
        window?.center()
        window?.contentView?.layoutSubtreeIfNeeded()
        strip.layoutFrames()
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(strip)
        play()
    }

    // MARK: Layout

    private func buildLayout() {
        guard let content = window?.contentView else { return }
        let backdrop = BackdropFill()

        func tool(_ symbol: String, _ tip: String, _ sel: Selector) -> ToolButton {
            let b = ToolButton(symbol: symbol, tip: tip, target: self, action: sel)
            b.accent = Neon.cyan
            return b
        }
        playButton = tool("pause.fill", "Play / pause (Space)", #selector(togglePlay))
        counter.font = Neon.mono(12)
        counter.textColor = Neon.text

        let dock = FloatingPill(orientation: .horizontal, views: [
            playButton, counter,
            FloatingPill.divider(vertical: true),
            tool("trash", "Delete selected frames (⌫)", #selector(deleteFrames)),
            tool("plus.square.on.square", "Duplicate selected frames (⌘D)", #selector(duplicateFrames)),
            tool("scissors", "Keep only the selected frames", #selector(keepSelection)),
            FloatingPill.divider(vertical: true),
            tool("arrow.left.arrow.right", "Reverse", #selector(reverse)),
            tool("arrow.triangle.2.circlepath", "Boomerang (play forward, then back)", #selector(boomerang)),
            tool("hare", "Faster (halve delays)", #selector(faster)),
            tool("tortoise", "Slower (double delays)", #selector(slower)),
            FloatingPill.divider(vertical: true),
            tool("arrow.uturn.backward", "Undo (⌘Z)", #selector(undo)),
            tool("arrow.uturn.forward", "Redo (⇧⌘Z)", #selector(redo)),
        ])
        dock.stack.setCustomSpacing(12, after: counter)

        delaySlider = NSSlider(value: 0.1, minValue: 0.02, maxValue: 1.0, target: self, action: #selector(delayChanged(_:)))
        delaySlider.controlSize = .small
        delaySlider.trackFillColor = Neon.pink
        delaySlider.widthAnchor.constraint(equalToConstant: 120).isActive = true
        delayLabel.font = Neon.mono(11)
        delayLabel.textColor = Neon.text
        delayLabel.widthAnchor.constraint(equalToConstant: 92).isActive = true
        loopButtons = [("∞ Loop", 0), ("Once", 1)].map { label, value in
            let b = PillButton(label, accent: Neon.cyan, primary: false, target: self, action: #selector(loopClicked(_:)))
            b.tag = value
            return b
        }
        widthButtons = [("Original", 0), ("800", 800), ("640", 640), ("480", 480)].map { label, value in
            let b = PillButton(label, accent: Neon.cyan, primary: false, target: self, action: #selector(widthClicked(_:)))
            b.tag = value
            b.isOn = value == 0
            return b
        }
        let inspector = FloatingPill(orientation: .horizontal, views: [
            FloatingPill.label("Delay"), delaySlider, delayLabel,
            FloatingPill.divider(vertical: true),
        ] + loopButtons + [
            FloatingPill.divider(vertical: true),
            FloatingPill.label("Width"),
        ] + widthButtons)
        inspector.stack.spacing = 6

        let actions = FloatingPill(orientation: .vertical, views: [
            tool("square.and.arrow.down", "Save GIF (⌘S)", #selector(save)),
            tool("square.and.arrow.down.on.square", "Save As… (⇧⌘S)", #selector(saveAs)),
            tool("doc.on.doc", "Copy GIF", #selector(copyGIF)),
            FloatingPill.divider(vertical: false),
            tool("folder", "Show in Finder", #selector(reveal)),
            tool("keyboard", "Keyboard shortcuts (?)", #selector(showShortcuts)),
        ])
        actions.radius = 20

        scroll.documentView = strip
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = false
        scroll.horizontalScrollElasticity = .allowed
        let stripPill = FloatingPill(orientation: .horizontal, views: [scroll])
        stripPill.radius = 16
        stripPill.stack.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)

        for v in [backdrop, preview, dock, inspector, actions, stripPill] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: content.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            dock.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            dock.centerXAnchor.constraint(equalTo: content.centerXAnchor),

            actions.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            actions.centerYAnchor.constraint(equalTo: preview.centerYAnchor),

            stripPill.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stripPill.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stripPill.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            stripPill.heightAnchor.constraint(equalToConstant: 112),

            inspector.bottomAnchor.constraint(equalTo: stripPill.topAnchor, constant: -12),
            inspector.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            inspector.heightAnchor.constraint(equalToConstant: 40),

            preview.topAnchor.constraint(equalTo: dock.bottomAnchor, constant: 12),
            preview.bottomAnchor.constraint(equalTo: inspector.topAnchor, constant: -12),
            preview.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 70),
            preview.trailingAnchor.constraint(equalTo: actions.leadingAnchor, constant: -20),
        ])

        // The strip's height follows its scroll area, which is only known after layout.
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.strip.layoutFrames() }
        }
        strip.onClick = { [weak self] i, mods in self?.clickFrame(i, mods) }
        strip.onKey = { [weak self] e in self?.handleKey(e) ?? false }
    }

    private func refresh() {
        current = min(current, max(0, doc.frames.count - 1))
        selection = selection.filter { $0 < doc.frames.count }
        preview.image = doc.frames.isEmpty ? nil : doc.frames[current]
        strip.frames = doc.frames
        strip.delays = doc.delays
        strip.current = current
        strip.selection = selection
        strip.layoutFrames()
        counter.stringValue = String(format: "%d / %d  ·  %.1f s", current + 1, doc.frames.count, doc.totalDuration)
        let target = selectionOrAll
        let avg = target.isEmpty ? 0.1 : target.map { doc.delays[$0] }.reduce(0, +) / Double(target.count)
        delaySlider?.doubleValue = avg
        delayLabel.stringValue = String(format: "%.2f s %@", avg, selection.isEmpty ? "all" : "sel")
        loopButtons.forEach { $0.isOn = ($0.tag == 0) == (doc.loopCount == 0) }
        window?.title = fileURL.lastPathComponent + (dirty ? " — Edited" : "")
        window?.isDocumentEdited = dirty
    }

    private var selectionOrAll: [Int] {
        selection.isEmpty ? Array(doc.frames.indices) : selection.sorted()
    }

    // MARK: Playback

    private func play() {
        timer?.invalidate()
        playButton.setSymbol("pause.fill")
        scheduleNext()
    }

    private func scheduleNext() {
        guard !doc.frames.isEmpty else { return }
        let delay = doc.delays[current]
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.current = (self.current + 1) % max(1, self.doc.frames.count)
                self.showCurrent()
                self.scheduleNext()
            }
        }
    }

    private func pause() {
        timer?.invalidate()
        timer = nil
        playButton.setSymbol("play.fill")
    }

    @objc private func togglePlay() { timer == nil ? play() : pause() }

    private func showCurrent() {
        guard !doc.frames.isEmpty else { return }
        preview.image = doc.frames[current]
        strip.current = current
        strip.scrollToCurrent()
        counter.stringValue = String(format: "%d / %d  ·  %.1f s", current + 1, doc.frames.count, doc.totalDuration)
    }

    // MARK: Selection

    private func clickFrame(_ i: Int, _ mods: NSEvent.ModifierFlags) {
        pause()
        if mods.contains(.shift), let anchor = selection.min() ?? Optional(current) {
            selection = Set(min(anchor, i)...max(anchor, i))
        } else if mods.contains(.command) {
            if selection.contains(i) { selection.remove(i) } else { selection.insert(i) }
        } else {
            selection = [i]
        }
        current = i
        refresh()
    }

    // MARK: Editing

    private func change(_ f: (inout GIFDoc) -> Void) {
        undoStack.append(doc)
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
        dirty = true
        f(&doc)
    }

    @objc private func deleteFrames() {
        let target = selection.isEmpty ? [current] : selection.sorted()
        guard target.count < doc.frames.count else { NSSound.beep(); HUD.show("A GIF needs at least one frame", symbol: "exclamationmark.triangle.fill", in: window); return }
        pause()
        change { d in
            for i in target.reversed() { d.frames.remove(at: i); d.delays.remove(at: i) }
        }
        current = min(target.first ?? 0, doc.frames.count - 1)
        selection = []
        refresh()
    }

    @objc private func duplicateFrames() {
        let target = selection.isEmpty ? [current] : selection.sorted()
        pause()
        let insertAt = (target.last ?? current) + 1
        change { d in
            d.frames.insert(contentsOf: target.map { d.frames[$0] }, at: insertAt)
            d.delays.insert(contentsOf: target.map { d.delays[$0] }, at: insertAt)
        }
        selection = Set(insertAt..<(insertAt + target.count))
        current = insertAt
        refresh()
    }

    @objc private func keepSelection() {
        guard !selection.isEmpty, selection.count < doc.frames.count else {
            NSSound.beep()
            HUD.show("Select frames to keep first (shift-click a range)", symbol: "scissors", in: window)
            return
        }
        let keep = selection.sorted()
        change { d in
            d.frames = keep.map { d.frames[$0] }
            d.delays = keep.map { d.delays[$0] }
        }
        selection = []
        current = 0
        refresh()
    }

    @objc private func reverse() {
        change { d in d.frames.reverse(); d.delays.reverse() }
    }

    @objc private func boomerang() {
        guard doc.frames.count > 2 else { NSSound.beep(); return }
        change { d in
            let back = Array(d.frames.dropFirst().dropLast().reversed())
            let backDelays = Array(d.delays.dropFirst().dropLast().reversed())
            d.frames += back
            d.delays += backDelays
        }
    }

    @objc private func faster() { scaleDelays(0.5) }
    @objc private func slower() { scaleDelays(2) }

    private func scaleDelays(_ k: Double) {
        let target = selectionOrAll
        change { d in for i in target { d.delays[i] = min(max(d.delays[i] * k, 0.02), 5) } }
    }

    @objc private func delayChanged(_ sender: NSSlider) {
        let value = (sender.doubleValue * 100).rounded() / 100
        let target = selectionOrAll
        if NSApp.currentEvent?.type == .leftMouseDown || undoStack.isEmpty { undoStack.append(doc); redoStack.removeAll() }
        dirty = true
        for i in target { doc.delays[i] = value }
    }

    @objc private func loopClicked(_ sender: PillButton) {
        change { $0.loopCount = sender.tag }
    }

    @objc private func widthClicked(_ sender: PillButton) {
        exportWidth = CGFloat(sender.tag)
        widthButtons.forEach { $0.isOn = $0.tag == sender.tag }
    }

    @objc private func undo() {
        guard let prev = undoStack.popLast() else { NSSound.beep(); return }
        redoStack.append(doc)
        dirty = true
        doc = prev
    }

    @objc private func redo() {
        guard let next = redoStack.popLast() else { NSSound.beep(); return }
        undoStack.append(doc)
        dirty = true
        doc = next
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (mods, key) {
        case ([.command], "z"): undo()
        case ([.command, .shift], "z"): redo()
        case ([.command], "s"): save()
        case ([.command, .shift], "s"): saveAs()
        case ([.command], "c"): copyGIF()
        case ([.command], "d"): duplicateFrames()
        case ([.command], "a"): selection = Set(doc.frames.indices); refresh()
        case ([.command], "w"): window?.performClose(nil)
        case ([], " "): togglePlay()
        case ([], "?"), ([.shift], "?"), ([.shift], "/"): showShortcuts()
        default:
            switch event.keyCode {
            case 51, 117: deleteFrames()
            case 123, 124:
                pause()
                let step = event.keyCode == 123 ? -1 : 1
                let n = doc.frames.count
                current = ((current + step) % n + n) % n
                if mods.contains(.shift) { selection.insert(current) } else { selection = [current] }
                refresh()
                strip.scrollToCurrent()
            case 53: if !ShortcutSheet.dismiss() { selection = []; refresh() }
            default: return false
            }
        }
        return true
    }

    // MARK: Output

    @objc private func save() {
        do {
            try doc.write(to: fileURL, maxWidth: exportWidth)
            dirty = false
            refresh()
            HUD.show("Saved \(fileURL.lastPathComponent)", symbol: "checkmark.circle.fill", in: window)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func saveAs() {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.gif]
        panel.directoryURL = fileURL.deletingLastPathComponent()
        panel.nameFieldStringValue = fileURL.lastPathComponent
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            self.fileURL = url
            self.save()
        }
    }

    @objc private func copyGIF() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(fileURL.lastPathComponent)
        do {
            try doc.write(to: tmp, maxWidth: exportWidth)
            let pb = NSPasteboard.general
            pb.clearContents()
            if let data = try? Data(contentsOf: tmp) { pb.setData(data, forType: NSPasteboard.PasteboardType(UTType.gif.identifier)) }
            pb.writeObjects([tmp as NSURL])
            HUD.show("GIF copied", symbol: "doc.on.doc.fill", in: window)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func showShortcuts() { ShortcutSheet.toggle(.gif, in: window) }

    @objc private func reveal() {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        } else {
            NSWorkspace.shared.open(fileURL.deletingLastPathComponent())
        }
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard dirty else { return true }
        let a = NSAlert()
        a.messageText = "Save changes to \(fileURL.lastPathComponent)?"
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Don't Save")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn: save(); return !dirty
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        onClose?(self)
    }
}

// MARK: - Views

/// Current GIF frame on a floating card.
final class GIFPreviewView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let img = image else { return }
        let iw = CGFloat(img.width), ih = CGFloat(img.height)
        let f = min(bounds.width / iw, bounds.height / ih, 2)
        let r = NSRect(x: bounds.midX - iw * f / 2, y: bounds.midY - ih * f / 2, width: iw * f, height: ih * f)
        let card = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = NSColor.black.withAlphaComponent(0.6)
        sh.shadowBlurRadius = 30
        sh.shadowOffset = NSSize(width: 0, height: -14)
        sh.set()
        Neon.bgBottom.setFill()
        card.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        card.addClip()
        NSGraphicsContext.current?.imageInterpolation = f > 1.5 ? .none : .high
        NSImage(cgImage: img, size: .zero).draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 1, alpha: 0.08).setStroke()
        card.stroke()
    }
}

/// Horizontal strip of frame thumbnails with selection and per-frame delay labels.
final class FrameStripView: NSView {
    var frames: [CGImage] = []
    var delays: [Double] = []
    var current = 0 { didSet { needsDisplay = true } }
    var selection: Set<Int> = [] { didSet { needsDisplay = true } }
    var onClick: ((Int, NSEvent.ModifierFlags) -> Void)?
    var onKey: ((NSEvent) -> Bool)?

    private let cellW: CGFloat = 92
    private let gap: CGFloat = 6

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func layoutFrames() {
        let h = max(60, enclosingScrollView?.contentSize.height ?? 96)
        setFrameSize(NSSize(width: max(CGFloat(frames.count) * (cellW + gap) + gap, enclosingScrollView?.contentSize.width ?? 0), height: h))
        needsDisplay = true
    }

    private func rect(_ i: Int) -> NSRect {
        NSRect(x: gap + CGFloat(i) * (cellW + gap), y: 4, width: cellW, height: bounds.height - 22)
    }

    func scrollToCurrent() {
        guard current < frames.count else { return }
        scrollToVisible(rect(current).insetBy(dx: -cellW, dy: 0))
    }

    override func draw(_ dirtyRect: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [.font: Neon.mono(9), .foregroundColor: Neon.dimText]
        for (i, img) in frames.enumerated() {
            let r = rect(i)
            guard r.intersects(dirtyRect) else { continue }
            let path = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
            Neon.bgBottom.setFill()
            path.fill()
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            let k = min(r.width / CGFloat(img.width), r.height / CGFloat(img.height))
            let s = NSSize(width: CGFloat(img.width) * k, height: CGFloat(img.height) * k)
            NSImage(cgImage: img, size: .zero).draw(in: NSRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height),
                                                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            if selection.contains(i) {
                path.lineWidth = 2.5
                Neon.pink.setStroke()
                path.stroke()
            } else if i == current {
                path.lineWidth = 1.5
                NSColor.white.withAlphaComponent(0.8).setStroke()
                path.stroke()
            }
            if i == current {
                Neon.yellow.setFill()
                NSBezierPath(ovalIn: NSRect(x: r.minX + 5, y: r.minY + 5, width: 7, height: 7)).fill()
            }
            let label = String(format: "%d · %.2fs", i + 1, i < delays.count ? delays[i] : 0) as NSString
            label.draw(at: NSPoint(x: r.minX + 2, y: r.maxY + 3), withAttributes: attrs)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        if let i = frames.indices.first(where: { rect($0).insetBy(dx: -gap / 2, dy: -10).contains(p) }) {
            onClick?(i, event.modifierFlags)
        }
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.contains(.command), window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        return onKey?(event) ?? false
    }
}
