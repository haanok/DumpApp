import AppKit

/// Scrolling capture: grabs the region repeatedly while the user scrolls and stitches new rows on.
@MainActor
final class ScrollCaptureSession {
    private let screen: NSScreen
    private let rect: NSRect
    private let onFinish: (CGImage?, CGFloat) -> Void
    private var capturer: RegionCapturer?
    private var timer: Timer?
    private var busy = false
    private var stitched: CGImage?
    private var last: CGImage?
    private var controls: NSPanel?
    private var frameWindow: NSWindow?
    private let countLabel = NSTextField(labelWithString: "")
    private static let maxHeight = 40_000

    init(screen: NSScreen, rect: NSRect, onFinish: @escaping (CGImage?, CGFloat) -> Void) {
        self.screen = screen
        self.rect = rect
        self.onFinish = onFinish
    }

    func start() async {
        do {
            capturer = try await RegionCapturer(screen: screen, rect: rect)
        } catch {
            onFinish(nil, 1)
            return
        }
        showChrome()
        await tick()
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.busy else { return }
                Task { await self.tick() }
            }
        }
    }

    private func tick() async {
        guard let capturer, !busy else { return }
        busy = true
        defer { busy = false }
        guard let frame = try? await capturer.capture() else { return }
        guard let prev = last, let current = stitched else {
            stitched = frame
            last = frame
            updateLabel()
            return
        }
        let offset = await Task.detached(priority: .userInitiated) { ScrollStitcher.offset(previous: prev, next: frame) }.value
        guard offset > 2, current.height + offset <= Self.maxHeight else { return }
        if let joined = ScrollStitcher.append(frame, bottomRows: offset, to: current) {
            stitched = joined
            last = frame
            updateLabel()
        }
    }

    private func updateLabel() {
        guard let s = stitched else { return }
        countLabel.stringValue = "\(s.width) × \(s.height) px"
    }

    @objc private func done() { finish(keep: true) }
    @objc private func cancel() { finish(keep: false) }

    private func finish(keep: Bool) {
        timer?.invalidate()
        timer = nil
        controls?.orderOut(nil)
        frameWindow?.orderOut(nil)
        Task {
            while busy { try? await Task.sleep(for: .milliseconds(30)) }
            onFinish(keep ? stitched : nil, screen.backingScaleFactor)
        }
    }

    private func showChrome() {
        let global = rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)

        let fw = NSWindow(contentRect: global.insetBy(dx: -5, dy: -5), styleMask: .borderless, backing: .buffered, defer: false)
        fw.isOpaque = false
        fw.backgroundColor = .clear
        fw.ignoresMouseEvents = true
        fw.level = .statusBar
        fw.isReleasedWhenClosed = false
        fw.contentView = DashedFrame()
        fw.orderFrontRegardless()
        frameWindow = fw

        let label = FloatingPill.label("Scroll slowly…")
        label.textColor = Neon.text
        countLabel.font = Neon.mono(11)
        countLabel.textColor = Neon.cyan
        let doneButton = PillButton("Done", accent: Neon.pink, target: self, action: #selector(done))
        let cancelButton = PillButton("Cancel", accent: Neon.cyan, primary: false, target: self, action: #selector(cancel))
        let pill = FloatingPill(orientation: .horizontal, views: [label, countLabel, cancelButton, doneButton])
        pill.stack.spacing = 10
        pill.stack.edgeInsets = NSEdgeInsets(top: 6, left: 16, bottom: 6, right: 8)
        let size = NSSize(width: 380, height: 44)
        var origin = NSPoint(x: global.midX - size.width / 2, y: global.minY - size.height - 14)
        if origin.y < screen.visibleFrame.minY { origin.y = global.maxY + 14 }
        if origin.y + size.height > screen.visibleFrame.maxY { origin.y = global.minY + 14 }   // inside, last resort
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false
        panel.contentView = pill
        panel.orderFrontRegardless()
        controls = panel
    }

    private final class DashedFrame: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 4, yRadius: 4)
            path.lineWidth = 2
            path.setLineDash([8, 5], count: 2, phase: 0)
            Neon.cyan.setStroke()
            path.stroke()
        }
    }
}

/// Finds how far content moved between two frames by comparing per-row color signatures.
enum ScrollStitcher {
    private static let bands = 24

    /// Rows × bands luminance averages.
    static func signatures(_ image: CGImage) -> [[Float]] {
        let w = min(image.width, 384), h = image.height
        var px = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bandW = max(1, w / bands)
        // Memory row 0 is the top row of the image.
        return (0..<h).map { y in
            (0..<bands).map { b in
                var sum = 0
                let start = y * w + b * bandW
                for x in 0..<bandW where b * bandW + x < w { sum += Int(px[start + x]) }
                return Float(sum) / Float(bandW)
            }
        }
    }

    /// Rows the content scrolled up between `previous` and `next` (0 if unknown or none).
    static func offset(previous: CGImage, next: CGImage) -> Int {
        guard previous.height == next.height else { return 0 }
        let a = signatures(previous), b = signatures(next)
        let h = a.count
        guard h > 40 else { return 0 }
        let maxShift = Int(Double(h) * 0.85)

        func cost(_ d: Int, step: Int) -> Float {
            var total: Float = 0
            var n = 0
            var y = 0
            while y < h - d {
                let ra = a[y + d], rb = b[y]
                for i in 0..<bands { total += abs(ra[i] - rb[i]) }
                n += 1
                y += step
            }
            return n > 0 ? total / Float(n * bands) : .infinity
        }

        var best = 0
        var bestCost = cost(0, step: 3)
        if bestCost < 0.5 { return 0 }   // nothing moved
        for d in stride(from: 4, through: maxShift, by: 4) {
            let c = cost(d, step: 3)
            if c < bestCost { bestCost = c; best = d }
        }
        for d in max(1, best - 4)...min(maxShift, best + 4) {
            let c = cost(d, step: 1)
            if c < bestCost { bestCost = c; best = d }
        }
        return bestCost < 6 ? best : 0   // reject poor matches
    }

    /// `base` with the bottom `rows` of `frame` appended below it.
    static func append(_ frame: CGImage, bottomRows rows: Int, to base: CGImage) -> CGImage? {
        guard rows > 0, rows <= frame.height,
              let part = frame.cropping(to: CGRect(x: 0, y: frame.height - rows, width: frame.width, height: rows)),
              let ctx = ImageOps.bitmap(width: base.width, height: base.height + rows, like: base) else { return nil }
        // Bottom-left origin: the old image goes on top, the new rows underneath.
        ctx.draw(base, in: CGRect(x: 0, y: CGFloat(rows), width: CGFloat(base.width), height: CGFloat(base.height)))
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: CGFloat(frame.width), height: CGFloat(rows)))
        return ctx.makeImage()
    }
}
