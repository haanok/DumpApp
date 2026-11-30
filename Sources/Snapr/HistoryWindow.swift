import AppKit

/// Grid of recent screenshots from the screenshots folder.
@MainActor
final class HistoryWindowController: NSWindowController, NSWindowDelegate {
    static let shared = HistoryWindowController()
    private let grid = HistoryGrid()

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 580),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "History"
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Neon.bgBottom
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 300)
        super.init(window: window)
        window.delegate = self

        let backdrop = BackdropView()
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = grid
        scroll.contentInsets = NSEdgeInsets(top: 36, left: 0, bottom: 0, right: 0)
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(backdrop)
        window.contentView?.addSubview(scroll)
        if let c = window.contentView {
            NSLayoutConstraint.activate([
                backdrop.topAnchor.constraint(equalTo: c.topAnchor), backdrop.bottomAnchor.constraint(equalTo: c.bottomAnchor),
                backdrop.leadingAnchor.constraint(equalTo: c.leadingAnchor), backdrop.trailingAnchor.constraint(equalTo: c.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: c.topAnchor), scroll.bottomAnchor.constraint(equalTo: c.bottomAnchor),
                scroll.leadingAnchor.constraint(equalTo: c.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: c.trailingAnchor),
            ])
        }
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.grid.relayout() }
        }
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: AppTheme.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.window?.backgroundColor = Neon.bgBottom
                self?.window?.contentView?.markNeedsDisplayRecursively()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present() {
        grid.load(Storage.recentImages())
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private final class BackdropView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { Neon.drawBackdrop(in: bounds) }
}

private final class HistoryGrid: NSView {
    private struct Item { let url: URL; var thumb: CGImage? }
    private var items: [Item] = []
    private var hover: Int?
    private let cell = NSSize(width: 190, height: 150)
    private let gap: CGFloat = 18

    override var isFlipped: Bool { true }

    func load(_ urls: [URL]) {
        items = urls.map { Item(url: $0, thumb: nil) }
        relayout()
        for (i, url) in urls.enumerated() {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let t = Storage.thumbnail(url, maxPixels: 380)
                DispatchQueue.main.async {
                    guard let self, i < self.items.count, self.items[i].url == url else { return }
                    self.items[i].thumb = t
                    self.setNeedsDisplay(self.frameFor(i))
                }
            }
        }
    }

    private var columns: Int {
        let w = enclosingScrollView?.contentView.bounds.width ?? bounds.width
        return max(1, Int((w - gap) / (cell.width + gap)))
    }

    func relayout() {
        let w = enclosingScrollView?.contentView.bounds.width ?? 800
        let rows = (items.count + columns - 1) / columns
        let h = max(CGFloat(rows) * (cell.height + gap) + gap, (enclosingScrollView?.contentView.bounds.height ?? 0) - 40)
        setFrameSize(NSSize(width: w, height: h))
        needsDisplay = true
    }

    private func frameFor(_ i: Int) -> NSRect {
        let cols = columns
        let total = CGFloat(cols) * cell.width + CGFloat(cols - 1) * gap
        let x0 = (bounds.width - total) / 2
        return NSRect(x: x0 + CGFloat(i % cols) * (cell.width + gap), y: gap + CGFloat(i / cols) * (cell.height + gap),
                      width: cell.width, height: cell.height)
    }

    private func index(at p: NSPoint) -> Int? { items.indices.first { frameFor($0).contains(p) } }

    override func draw(_ dirtyRect: NSRect) {
        if items.isEmpty {
            let t = "No screenshots yet — press ⌘⇧2" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: Neon.font(14, .medium), .foregroundColor: Neon.dimText]
            let s = t.size(withAttributes: attrs)
            t.draw(at: NSPoint(x: bounds.midX - s.width / 2, y: 120), withAttributes: attrs)
            return
        }
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .short
        for (i, item) in items.enumerated() {
            let f = frameFor(i)
            guard f.intersects(dirtyRect) else { continue }
            let imgRect = NSRect(x: f.minX, y: f.minY, width: f.width, height: f.height - 30)
            let path = NSBezierPath(roundedRect: imgRect, xRadius: 10, yRadius: 10)
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow()
            sh.shadowColor = NSColor.black.withAlphaComponent(0.5)
            sh.shadowBlurRadius = i == hover ? 18 : 10
            sh.shadowOffset = NSSize(width: 0, height: i == hover ? -8 : -4)
            sh.set()
            Neon.surface.setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
            if let t = item.thumb {
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                let iw = CGFloat(t.width), ih = CGFloat(t.height)
                let k = max(imgRect.width / iw, imgRect.height / ih)
                NSImage(cgImage: t, size: .zero).draw(in: NSRect(x: imgRect.midX - iw * k / 2, y: imgRect.midY - ih * k / 2, width: iw * k, height: ih * k),
                                                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
            }
            path.lineWidth = i == hover ? 1.5 : 1
            (i == hover ? Neon.pink.withAlphaComponent(0.8) : Neon.hairline).setStroke()
            path.stroke()
            let date = (try? item.url.resourceValues(forKeys: [.creationDateKey]).creationDate).map { fmt.string(from: $0) } ?? item.url.lastPathComponent
            let attrs: [NSAttributedString.Key: Any] = [.font: Neon.font(11, .medium), .foregroundColor: i == hover ? Neon.text : Neon.dimText]
            (date as NSString).draw(in: NSRect(x: f.minX + 2, y: imgRect.maxY + 8, width: f.width - 4, height: 16), withAttributes: attrs)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let h = index(at: convert(event.locationInWindow, from: nil))
        if h != hover { hover = h; needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) { hover = nil; needsDisplay = true }

    override func mouseUp(with event: NSEvent) {
        guard let i = index(at: convert(event.locationInWindow, from: nil)) else { return }
        open(i)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let i = index(at: convert(event.locationInWindow, from: nil)) else { return }
        let menu = NSMenu()
        for (title, sel) in [("Open in Editor", #selector(menuOpen(_:))), ("Copy", #selector(menuCopy(_:))),
                             ("Pin to Screen", #selector(menuPin(_:))), ("Show in Finder", #selector(menuReveal(_:))),
                             ("Quick Look", #selector(menuQuickLook(_:))), ("Move to Trash", #selector(menuTrash(_:)))] {
            let item = menu.addItem(withTitle: title, action: sel, keyEquivalent: "")
            item.tag = i
            item.target = self
            if title == "Move to Trash" { menu.insertItem(.separator(), at: menu.items.count - 1) }
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func open(_ i: Int) {
        let url = items[i].url
        guard let img = Storage.loadImage(url) else { return }
        AppDelegate.shared?.openEditor(image: img, scale: NSScreen.main?.backingScaleFactor ?? 2, url: url)
    }

    @objc private func menuOpen(_ s: NSMenuItem) { open(s.tag) }
    @objc private func menuCopy(_ s: NSMenuItem) {
        if let img = Storage.loadImage(items[s.tag].url) { Storage.copyToPasteboard(img); HUD.show("Copied", in: window) }
    }
    @objc private func menuPin(_ s: NSMenuItem) {
        if let img = Storage.loadImage(items[s.tag].url) {
            PinManager.shared.pin(img, scale: NSScreen.main?.backingScaleFactor ?? 2, sourceURL: items[s.tag].url)
        }
    }
    @objc private func menuReveal(_ s: NSMenuItem) { NSWorkspace.shared.activateFileViewerSelecting([items[s.tag].url]) }
    @objc private func menuQuickLook(_ s: NSMenuItem) {
        NSWorkspace.shared.open([items[s.tag].url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Preview.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }
    @objc private func menuTrash(_ s: NSMenuItem) {
        try? FileManager.default.trashItem(at: items[s.tag].url, resultingItemURL: nil)
        load(Storage.recentImages())
    }
}
