import AppKit

/// Menu bar icon: a minimalist bullfinch inside viewfinder corner brackets.
/// A vector template image, so macOS tints it for light/dark menu bars and the highlighted state.
/// The same geometry draws the app icon (scripts/icon/main.swift), so both always match.
enum StatusIcon {
    static let size = NSSize(width: 18, height: 18)

    /// Shapes in an 18 × 18 point space, bottom-left origin.
    struct Geometry {
        let corners: CGPath       // open lines, to be stroked
        let cornerWidth: CGFloat
        let bird: CGPath          // body + head
        let beak: CGPath
        let tail: CGPath
        let eye: CGRect
        let wing: CGPath          // open curve, to be stroked (cut out)
        let wingWidth: CGFloat
        /// Rosy breast and cheeks (used by the colored app icon).
        let breast: CGRect
    }

    static let geometry: Geometry = {
        let corners = CGMutablePath()
        let lo: CGFloat = 1.2, hi: CGFloat = 16.8, arm: CGFloat = 4.0
        for (x, y, dx, dy) in [(lo, lo, 1.0, 1.0), (hi, lo, -1.0, 1.0), (lo, hi, 1.0, -1.0), (hi, hi, -1.0, -1.0)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
            corners.move(to: CGPoint(x: x + dx * arm, y: y))
            corners.addLine(to: CGPoint(x: x, y: y))
            corners.addLine(to: CGPoint(x: x, y: y + dy * arm))
        }

        let bird = CGMutablePath()
        bird.addEllipse(in: CGRect(x: 5.6, y: 4.6, width: 8.4, height: 6.8))   // body
        bird.addEllipse(in: CGRect(x: 4.0, y: 8.2, width: 5.2, height: 5.0))   // head

        // Short, deep finch beak.
        let beak = CGMutablePath()
        beak.move(to: CGPoint(x: 4.8, y: 11.9))
        beak.addQuadCurve(to: CGPoint(x: 2.9, y: 10.6), control: CGPoint(x: 3.1, y: 11.8))
        beak.addQuadCurve(to: CGPoint(x: 4.8, y: 9.3), control: CGPoint(x: 3.1, y: 9.4))
        beak.closeSubpath()

        let tail = CGMutablePath()
        // Starts well inside the body so the join is seamless.
        tail.move(to: CGPoint(x: 11.6, y: 9.2))
        tail.addLine(to: CGPoint(x: 15.4, y: 7.7))
        tail.addLine(to: CGPoint(x: 15.0, y: 6.8))
        tail.addLine(to: CGPoint(x: 11.4, y: 7.0))
        tail.closeSubpath()

        let wing = CGMutablePath()
        wing.move(to: CGPoint(x: 8.6, y: 9.5))
        wing.addQuadCurve(to: CGPoint(x: 11.9, y: 7.9), control: CGPoint(x: 10.8, y: 9.3))

        return Geometry(corners: corners, cornerWidth: 1.4, bird: bird, beak: beak, tail: tail,
                        eye: CGRect(x: 5.4, y: 11.0, width: 1.2, height: 1.2), wing: wing, wingWidth: 0.85,
                        breast: CGRect(x: 3.6, y: 3.4, width: 6.6, height: 6.9))
    }()

    static func make() -> NSImage {
        let image = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: ctx)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "DumpApp"
        return image
    }

    /// Menu bar indicator while recording: a filled capsule with a white stop square and the
    /// elapsed time in white. Not a template image, so it keeps its own colors and contrast.
    static func recordingPill(elapsed: String) -> NSImage {
        let fill = AppTheme.current == .midnight ? Swatch.red : Swatch.pink
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (elapsed as NSString).size(withAttributes: attrs)
        let size = NSSize(width: ceil(textSize.width) + 30, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let pill = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 8.5, yRadius: 8.5)
            fill.setFill()
            pill.fill()
            // Thin dark edge keeps the pill distinct on pink or red wallpapers too.
            NSColor.black.withAlphaComponent(0.25).setStroke()
            pill.lineWidth = 1
            pill.stroke()
            NSColor.white.setFill()
            NSBezierPath(roundedRect: NSRect(x: 8, y: rect.midY - 3.5, width: 7, height: 7), xRadius: 1.5, yRadius: 1.5).fill()
            (elapsed as NSString).draw(at: NSPoint(x: 20, y: rect.midY - textSize.height / 2), withAttributes: attrs)
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Recording \(elapsed), click to stop"
        return image
    }

    /// Draws the single-color glyph in the 18 × 18 point space.
    static func draw(in ctx: CGContext) {
        let g = geometry
        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)   // keeps the cut-outs inside the icon
        ctx.setFillColor(.black)
        ctx.setStrokeColor(.black)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        ctx.setLineWidth(g.cornerWidth)
        ctx.addPath(g.corners)
        ctx.strokePath()

        // Fill separately: overlapping shapes in one path can cancel out and leave holes.
        for shape in [g.bird, g.beak, g.tail] {
            ctx.addPath(shape)
            ctx.fillPath()
        }

        // Cut-outs: eye and wing line.
        ctx.setBlendMode(.clear)
        ctx.fillEllipse(in: g.eye)
        ctx.setLineWidth(g.wingWidth)
        ctx.addPath(g.wing)
        ctx.strokePath()

        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}
