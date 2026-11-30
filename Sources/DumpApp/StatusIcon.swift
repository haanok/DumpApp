import AppKit

/// Menu bar icon: a minimalist bullfinch inside viewfinder corner brackets.
/// A vector template image, so macOS tints it for light/dark menu bars and the highlighted state.
enum StatusIcon {
    static let size = NSSize(width: 18, height: 18)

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

    /// Draws in an 18 × 18 point space with a bottom-left origin.
    static func draw(in ctx: CGContext) {
        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)   // keeps the cut-outs inside the icon
        ctx.setFillColor(.black)
        ctx.setStrokeColor(.black)

        // Viewfinder corners: the "snap".
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let lo: CGFloat = 1.2, hi: CGFloat = 16.8, arm: CGFloat = 4.0
        for (x, y, dx, dy) in [(lo, lo, 1.0, 1.0), (hi, lo, -1.0, 1.0), (lo, hi, 1.0, -1.0), (hi, hi, -1.0, -1.0)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
            ctx.move(to: CGPoint(x: x + dx * arm, y: y))
            ctx.addLine(to: CGPoint(x: x, y: y))
            ctx.addLine(to: CGPoint(x: x, y: y + dy * arm))
        }
        ctx.strokePath()

        // Bullfinch silhouette, facing left: plump body, round head, stubby beak, short tail.
        ctx.addEllipse(in: CGRect(x: 5.6, y: 4.6, width: 8.4, height: 6.8))          // body
        ctx.addEllipse(in: CGRect(x: 4.0, y: 8.2, width: 5.2, height: 5.0))          // head
        ctx.fillPath()
        let beak = CGMutablePath()
        // Short, deep finch beak.
        beak.move(to: CGPoint(x: 4.8, y: 11.9))
        beak.addQuadCurve(to: CGPoint(x: 2.9, y: 10.6), control: CGPoint(x: 3.1, y: 11.8))
        beak.addQuadCurve(to: CGPoint(x: 4.8, y: 9.3), control: CGPoint(x: 3.1, y: 9.4))
        beak.closeSubpath()
        let tail = CGMutablePath()
        tail.move(to: CGPoint(x: 12.9, y: 9.0))
        tail.addLine(to: CGPoint(x: 15.4, y: 7.7))
        tail.addLine(to: CGPoint(x: 15.0, y: 6.8))
        tail.addLine(to: CGPoint(x: 12.6, y: 7.2))
        tail.closeSubpath()
        ctx.addPath(beak)
        ctx.addPath(tail)
        ctx.fillPath()

        // Cut-outs: eye and wing line.
        ctx.setBlendMode(.clear)
        ctx.fillEllipse(in: CGRect(x: 5.4, y: 11.0, width: 1.2, height: 1.2))
        ctx.setLineWidth(0.85)
        ctx.move(to: CGPoint(x: 8.6, y: 9.5))
        ctx.addQuadCurve(to: CGPoint(x: 12.4, y: 7.6), control: CGPoint(x: 11.0, y: 9.3))
        ctx.strokePath()

        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}
