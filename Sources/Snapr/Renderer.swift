import AppKit

/// What the renderer needs besides the annotations themselves.
struct RenderEnv {
    let base: CGImage
    let scale: CGFloat           // image pixels per point
    let pixelated: CGImage?      // whole image pre-pixelated (for censor)
    let blurred: CGImage?        // whole image pre-blurred (for censor)
    var bounds: CGRect { CGRect(x: 0, y: 0, width: base.width, height: base.height) }
}

/// Draws annotations into a CGContext whose user space is image pixels with a top-left origin.
/// The same code paints the live canvas and the exported image, so they always match.
enum Renderer {
    static func draw(_ anns: [Annotation], env: RenderEnv, in ctx: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }

        var spotlightsDone = false
        for ann in anns {
            if ann.kind == .spotlight {
                // All spotlights share one dimming pass so overlapping ones don't double-darken.
                if !spotlightsDone {
                    drawSpotlights(anns.filter { $0.kind == .spotlight }, env: env, ctx: ctx)
                    spotlightsDone = true
                }
                continue
            }
            ctx.saveGState()
            drawOne(ann, env: env, ctx: ctx)
            ctx.restoreGState()
        }
    }

    /// Base image with annotations burned in.
    static func flatten(_ anns: [Annotation], env: RenderEnv) -> CGImage? {
        guard !anns.isEmpty else { return env.base }
        guard let ctx = ImageOps.bitmap(width: env.base.width, height: env.base.height, like: env.base) else { return nil }
        let h = CGFloat(env.base.height)
        ctx.draw(env.base, in: env.bounds)
        ctx.translateBy(x: 0, y: h)
        ctx.scaleBy(x: 1, y: -1)
        draw(anns, env: env, in: ctx)
        return ctx.makeImage()
    }

    /// Draws a CGImage upright into `r` of a y-down context.
    static func drawImage(_ img: CGImage, in r: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: r.minY + r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: r)
        ctx.restoreGState()
    }

    // MARK: Individual kinds

    private static func softShadow(_ ctx: CGContext, _ s: CGFloat, alpha: CGFloat = 0.35) {
        ctx.setShadow(offset: .zero, blur: 5 * s, color: CGColor(gray: 0, alpha: alpha))
    }

    private static func drawOne(_ ann: Annotation, env: RenderEnv, ctx: CGContext) {
        let s = env.scale
        let lw = ann.lineWidth(s)
        let color = ann.color.cgColor
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch ann.kind {
        case .line:
            softShadow(ctx, s)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(lw)
            ctx.move(to: ann.a)
            ctx.addLine(to: ann.b)
            ctx.strokePath()

        case .arrow:
            softShadow(ctx, s)
            drawArrow(ann, s: s, ctx: ctx)

        case .rect, .ellipse:
            let r = ann.rect
            let path: CGPath
            if ann.kind == .rect {
                let radius = min(lw * 1.5, min(r.width, r.height) / 2)
                path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
            } else {
                path = CGPath(ellipseIn: r, transform: nil)
            }
            softShadow(ctx, s)
            if ann.fill != .stroke {
                ctx.addPath(path)
                ctx.setFillColor(ann.fill == .both ? ann.color.withAlphaComponent(0.25).cgColor : color)
                ctx.fillPath()
            }
            if ann.fill != .fill {
                ctx.addPath(path)
                ctx.setStrokeColor(color)
                ctx.setLineWidth(lw)
                ctx.strokePath()
            }

        case .pencil:
            softShadow(ctx, s, alpha: 0.25)
            ctx.addPath(smoothPath(ann.points))
            ctx.setStrokeColor(color)
            ctx.setLineWidth(lw)
            ctx.strokePath()

        case .marker:
            ctx.addPath(smoothPath(ann.points))
            ctx.setStrokeColor(ann.color.withAlphaComponent(0.4).cgColor)
            ctx.setLineWidth(ann.markerWidth(s))
            ctx.setLineCap(.butt)
            ctx.strokePath()

        case .text:
            let sz = ann.textSize(s), p = ann.textPadding(s)
            if ann.textBackground {
                let bg = CGRect(x: ann.a.x - p, y: ann.a.y - p, width: sz.width + 2 * p, height: sz.height + 2 * p)
                softShadow(ctx, s)
                ctx.addPath(CGPath(roundedRect: bg, cornerWidth: 6 * s, cornerHeight: 6 * s, transform: nil))
                ctx.setFillColor(color)
                ctx.fillPath()
                ctx.setShadow(offset: .zero, blur: 0)
            } else {
                softShadow(ctx, s, alpha: 0.45)
            }
            (ann.text as NSString).draw(with: CGRect(origin: ann.a, size: sz), options: [.usesLineFragmentOrigin],
                                        attributes: ann.textAttributes(s))

        case .number:
            let d = ann.numberDiameter(s)
            let r = CGRect(x: ann.a.x - d / 2, y: ann.a.y - d / 2, width: d, height: d)
            ctx.saveGState()
            softShadow(ctx, s, alpha: 0.45)
            ctx.setFillColor(color)
            ctx.fillEllipse(in: r)
            ctx.restoreGState()
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
            ctx.setLineWidth(max(1.5, 2 * s))
            ctx.strokeEllipse(in: r.insetBy(dx: s, dy: s))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: Neon.font(d * 0.52, .heavy),
                .foregroundColor: ann.color.isLight ? Swatch.ink : NSColor.white,
            ]
            let t = "\(ann.number)" as NSString
            let ts = t.size(withAttributes: attrs)
            t.draw(at: CGPoint(x: r.midX - ts.width / 2, y: r.midY - ts.height / 2), withAttributes: attrs)

        case .stamp:
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: ann.stampSize(s))]
            let t = ann.stamp as NSString
            let ts = t.size(withAttributes: attrs)
            softShadow(ctx, s, alpha: 0.3)
            t.draw(at: CGPoint(x: ann.a.x - ts.width / 2, y: ann.a.y - ts.height / 2), withAttributes: attrs)

        case .image:
            guard let img = ann.image else { return }
            softShadow(ctx, s, alpha: 0.4)
            drawImage(img, in: ann.rect, ctx: ctx)

        case .censor:
            let r = ann.rect
            switch ann.censor {
            case .pixelate, .blur:
                ctx.clip(to: r)
                let src = (ann.censor == .pixelate ? env.pixelated : env.blurred) ?? env.base
                drawImage(src, in: env.bounds, ctx: ctx)
            case .solid:
                ctx.setFillColor(color)
                ctx.fill(r)
            }

        case .neon:
            let r = ann.rect
            let path: CGPath = ann.neon == .box
                ? CGPath(roundedRect: r, cornerWidth: min(10 * s, min(r.width, r.height) / 4),
                         cornerHeight: min(10 * s, min(r.width, r.height) / 4), transform: nil)
                : CGPath(ellipseIn: r, transform: nil)
            let w = max(2, lw * 0.8)
            for blur in [18 * s, 7 * s] {
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: blur, color: ann.color.withAlphaComponent(0.95).cgColor)
                ctx.addPath(path)
                ctx.setStrokeColor(color)
                ctx.setLineWidth(w)
                ctx.strokePath()
                ctx.restoreGState()
            }
            ctx.addPath(path)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.85))
            ctx.setLineWidth(max(1, w * 0.35))
            ctx.strokePath()

        case .loupe:
            let rad = ann.loupeRadius
            guard rad > 2 else { return }
            let circle = CGRect(x: ann.a.x - rad, y: ann.a.y - rad, width: 2 * rad, height: 2 * rad)
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 16 * s, color: CGColor(gray: 0, alpha: 0.55))
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fillEllipse(in: circle)
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addEllipse(in: circle)
            ctx.clip()
            // Scale the whole image 2× about the loupe center.
            let zoomed = CGRect(x: -ann.a.x, y: -ann.a.y, width: env.bounds.width * 2, height: env.bounds.height * 2)
            ctx.interpolationQuality = .high
            drawImage(env.base, in: zoomed, ctx: ctx)
            ctx.restoreGState()
            ctx.setStrokeColor(color)
            ctx.setLineWidth(max(2, lw * 0.75))
            ctx.strokeEllipse(in: circle)

        case .measure:
            drawMeasure(ann, s: s, ctx: ctx)

        case .spotlight:
            break   // handled in drawSpotlights
        }
    }

    private static func drawSpotlights(_ spots: [Annotation], env: RenderEnv, ctx: CGContext) {
        let s = env.scale
        ctx.saveGState()
        ctx.addRect(env.bounds)
        for spot in spots {
            let r = spot.rect
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(8 * s, r.width / 2), cornerHeight: min(8 * s, r.height / 2), transform: nil))
        }
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.58))
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
        for spot in spots {
            let r = spot.rect
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(8 * s, r.width / 2), cornerHeight: min(8 * s, r.height / 2), transform: nil))
            ctx.setStrokeColor(spot.color.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(max(1, 1.5 * s))
            ctx.strokePath()
        }
    }

    private static func drawArrow(_ ann: Annotation, s: CGFloat, ctx: CGContext) {
        let a = ann.a, b = ann.b
        let lw = ann.lineWidth(s)
        let len = hypot(b.x - a.x, b.y - a.y)
        guard len > 0.5 else { return }
        let ang = atan2(b.y - a.y, b.x - a.x)
        let dir = CGPoint(x: cos(ang), y: sin(ang))
        let head = min(max(lw * 3.4, 12 * s), len * 0.6)
        let spread: CGFloat = .pi / 7
        ctx.setStrokeColor(ann.color.cgColor)
        ctx.setFillColor(ann.color.cgColor)
        ctx.setLineWidth(lw)

        func headPath(tip: CGPoint, angle: CGFloat) -> CGPath {
            let p = CGMutablePath()
            p.move(to: tip)
            p.addLine(to: CGPoint(x: tip.x - head * cos(angle - spread), y: tip.y - head * sin(angle - spread)))
            p.addLine(to: CGPoint(x: tip.x - head * cos(angle + spread), y: tip.y - head * sin(angle + spread)))
            p.closeSubpath()
            return p
        }

        switch ann.arrowStyle {
        case .single, .double:
            let start = ann.arrowStyle == .double ? CGPoint(x: a.x + dir.x * head * 0.8, y: a.y + dir.y * head * 0.8) : a
            let end = CGPoint(x: b.x - dir.x * head * 0.8, y: b.y - dir.y * head * 0.8)
            ctx.move(to: start)
            ctx.addLine(to: end)
            ctx.strokePath()
            ctx.addPath(headPath(tip: b, angle: ang))
            if ann.arrowStyle == .double { ctx.addPath(headPath(tip: a, angle: ang + .pi)) }
            ctx.fillPath()
        case .open:
            ctx.move(to: a)
            ctx.addLine(to: b)
            ctx.move(to: CGPoint(x: b.x - head * cos(ang - spread), y: b.y - head * sin(ang - spread)))
            ctx.addLine(to: b)
            ctx.addLine(to: CGPoint(x: b.x - head * cos(ang + spread), y: b.y - head * sin(ang + spread)))
            ctx.strokePath()
        case .thick:
            let tail = lw * 0.5, neck = lw * 1.7
            let headW = max(lw * 4.6, 16 * s), headL = min(headW * 1.1, len * 0.6)
            let local: [CGPoint] = [
                CGPoint(x: 0, y: -tail / 2), CGPoint(x: len - headL, y: -neck / 2),
                CGPoint(x: len - headL, y: -headW / 2), CGPoint(x: len, y: 0),
                CGPoint(x: len - headL, y: headW / 2), CGPoint(x: len - headL, y: neck / 2),
                CGPoint(x: 0, y: tail / 2),
            ]
            let t = CGAffineTransform(translationX: a.x, y: a.y).rotated(by: ang)
            let p = CGMutablePath()
            p.addLines(between: local.map { $0.applying(t) })
            p.closeSubpath()
            ctx.addPath(p)
            ctx.fillPath()
        }
    }

    private static func drawMeasure(_ ann: Annotation, s: CGFloat, ctx: CGContext) {
        let a = ann.a, b = ann.b
        let len = hypot(b.x - a.x, b.y - a.y)
        guard len > 1 else { return }
        let ang = atan2(b.y - a.y, b.x - a.x)
        let n = CGPoint(x: -sin(ang), y: cos(ang))
        let tick = 6 * s
        ctx.saveGState()
        softShadow(ctx, s)
        ctx.setStrokeColor(ann.color.cgColor)
        ctx.setLineWidth(max(1.5, 1.5 * s))
        ctx.move(to: a); ctx.addLine(to: b)
        for p in [a, b] {
            ctx.move(to: CGPoint(x: p.x - n.x * tick, y: p.y - n.y * tick))
            ctx.addLine(to: CGPoint(x: p.x + n.x * tick, y: p.y + n.y * tick))
        }
        ctx.strokePath()
        ctx.restoreGState()

        let dx = abs(b.x - a.x), dy = abs(b.y - a.y)
        var label = "\(Int(len.rounded())) px"
        if dx > 2 && dy > 2 { label += "  (\(Int(dx.rounded())) × \(Int(dy.rounded())))" }
        if s > 1 { label += "  ·  \(Int((len / s).rounded())) pt" }
        let attrs: [NSAttributedString.Key: Any] = [.font: Neon.mono(11 * s, .semibold), .foregroundColor: Swatch.ink]
        let t = label as NSString
        let ts = t.size(withAttributes: attrs)
        let mid = CGPoint(x: (a.x + b.x) / 2 + n.x * 16 * s, y: (a.y + b.y) / 2 + n.y * 16 * s)
        let pill = CGRect(x: mid.x - ts.width / 2 - 8 * s, y: mid.y - ts.height / 2 - 3 * s,
                          width: ts.width + 16 * s, height: ts.height + 6 * s)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil))
        ctx.setFillColor(ann.color.cgColor)
        ctx.fillPath()
        t.draw(at: CGPoint(x: pill.minX + 8 * s, y: pill.minY + 3 * s), withAttributes: attrs)
    }

    private static func smoothPath(_ pts: [CGPoint]) -> CGPath {
        let p = CGMutablePath()
        guard let first = pts.first else { return p }
        p.move(to: first)
        if pts.count == 1 { p.addLine(to: first); return p }
        if pts.count == 2 { p.addLine(to: pts[1]); return p }
        for i in 1..<(pts.count - 1) {
            let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
            p.addQuadCurve(to: mid, control: pts[i])
        }
        p.addLine(to: pts[pts.count - 1])
        return p
    }
}
