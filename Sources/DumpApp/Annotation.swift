import AppKit

/// Editor tools. `key` is the single-key shortcut in the editor.
enum Tool: String, CaseIterable {
    case select, crop
    case arrow, line, rect, ellipse, pencil, marker, text, number, stamp
    case censor, spotlight, neon, enhance
    case loupe, measure, picker

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .crop: "crop"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rect: "rectangle"
        case .ellipse: "circle"
        case .pencil: "pencil.tip"
        case .marker: "highlighter"
        case .text: "textformat"
        case .number: "1.circle"
        case .stamp: "face.smiling"
        case .censor: "eye.slash"
        case .spotlight: "sun.max"
        case .neon: "square.dashed"
        case .enhance: "sparkles"
        case .loupe: "magnifyingglass"
        case .measure: "ruler"
        case .picker: "eyedropper"
        }
    }

    var title: String {
        switch self {
        case .select: "Select & edit"
        case .crop: "Crop"
        case .arrow: "Arrow"
        case .line: "Line"
        case .rect: "Rectangle"
        case .ellipse: "Ellipse"
        case .pencil: "Pencil"
        case .marker: "Marker"
        case .text: "Text"
        case .number: "Numbered step"
        case .stamp: "Emoji stamp"
        case .censor: "Censor (pixelate, blur, fill)"
        case .spotlight: "Spotlight"
        case .neon: "Neon outline"
        case .enhance: "Enhance (lift an area out)"
        case .loupe: "Magnifier"
        case .measure: "Measure"
        case .picker: "Color picker"
        }
    }

    var key: Character {
        switch self {
        case .select: "v"
        case .crop: "c"
        case .arrow: "a"
        case .line: "l"
        case .rect: "r"
        case .ellipse: "o"
        case .pencil: "p"
        case .marker: "m"
        case .text: "t"
        case .number: "n"
        case .stamp: "g"
        case .censor: "b"
        case .spotlight: "h"
        case .neon: "w"
        case .enhance: "e"
        case .loupe: "z"
        case .measure: "u"
        case .picker: "i"
        }
    }

    /// The annotation this tool creates, if any.
    var kind: Annotation.Kind? {
        switch self {
        case .arrow: .arrow
        case .line: .line
        case .rect: .rect
        case .ellipse: .ellipse
        case .pencil: .pencil
        case .marker: .marker
        case .text: .text
        case .number: .number
        case .stamp: .stamp
        case .censor: .censor
        case .spotlight: .spotlight
        case .neon: .neon
        case .loupe: .loupe
        case .measure: .measure
        case .select, .crop, .enhance, .picker: nil
        }
    }
}

/// One editable annotation. Points are image pixels, top-left origin.
struct Annotation {
    enum Kind { case arrow, line, rect, ellipse, pencil, marker, text, number, stamp, image, censor, spotlight, neon, loupe, measure }
    enum Fill: Int { case stroke, both, fill }
    enum ArrowStyle: Int { case single, double, open, thick }
    enum CensorMode: Int { case pixelate, blur, solid }
    enum NeonShape: Int { case box, ring }

    let id = UUID()
    var kind: Kind
    var points: [CGPoint]
    var color: NSColor = Neon.defaultMark
    var size: CGFloat = 4          // 1…12, in points
    var fill: Fill = .stroke
    var arrowStyle: ArrowStyle = .single
    var censor: CensorMode = .pixelate
    var neon: NeonShape = .box
    var text = ""
    var bold = true
    var textBackground = false
    var number = 1
    var stamp = "🔥"
    var image: CGImage?

    var a: CGPoint { points[0] }
    var b: CGPoint { points[points.count - 1] }
    var rect: CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    func lineWidth(_ s: CGFloat) -> CGFloat { max(1, size) * s }
    func markerWidth(_ s: CGFloat) -> CGFloat { (6 + size * 3) * s }
    func fontSize(_ s: CGFloat) -> CGFloat { (12 + size * 2.5) * s }
    func numberDiameter(_ s: CGFloat) -> CGFloat { (18 + size * 2.5) * s }
    func stampSize(_ s: CGFloat) -> CGFloat { (22 + size * 5) * s }
    var loupeRadius: CGFloat { hypot(b.x - a.x, b.y - a.y) }

    func textAttributes(_ s: CGFloat) -> [NSAttributedString.Key: Any] {
        let fg: NSColor = textBackground ? (color.isLight ? Swatch.ink : .white) : color
        return [.font: Neon.font(fontSize(s), bold ? .bold : .medium), .foregroundColor: fg]
    }

    func textSize(_ s: CGFloat) -> CGSize {
        let t = text.isEmpty ? " " : text
        let sz = (t as NSString).boundingRect(with: CGSize(width: 100_000, height: 100_000),
                                              options: [.usesLineFragmentOrigin], attributes: textAttributes(s)).size
        return CGSize(width: ceil(sz.width), height: ceil(sz.height))
    }

    func textPadding(_ s: CGFloat) -> CGFloat { textBackground ? 6 * s : 0 }

    /// Area the annotation covers, for hit testing and selection chrome.
    func bounds(_ s: CGFloat) -> CGRect {
        switch kind {
        case .arrow, .line, .measure:
            let pad = lineWidth(s) * 2 + 4 * s
            return rect.insetBy(dx: -pad, dy: -pad)
        case .rect, .ellipse, .censor, .spotlight, .neon, .image:
            return rect
        case .pencil, .marker:
            let xs = points.map(\.x), ys = points.map(\.y)
            let w = (kind == .marker ? markerWidth(s) : lineWidth(s)) / 2
            return CGRect(x: xs.min()! - w, y: ys.min()! - w,
                          width: xs.max()! - xs.min()! + 2 * w, height: ys.max()! - ys.min()! + 2 * w)
        case .text:
            let sz = textSize(s), p = textPadding(s)
            return CGRect(x: a.x - p, y: a.y - p, width: sz.width + 2 * p, height: sz.height + 2 * p)
        case .number:
            let d = numberDiameter(s)
            return CGRect(x: a.x - d / 2, y: a.y - d / 2, width: d, height: d)
        case .stamp:
            let d = stampSize(s) * 1.25
            return CGRect(x: a.x - d / 2, y: a.y - d / 2, width: d, height: d)
        case .loupe:
            let r = loupeRadius
            return CGRect(x: a.x - r, y: a.y - r, width: 2 * r, height: 2 * r)
        }
    }

    func hit(_ p: CGPoint, _ s: CGFloat) -> Bool {
        let tol = max(lineWidth(s), 6 * s)
        switch kind {
        case .arrow, .line, .measure:
            return segmentDistance(p, a, b) <= tol + 2 * s
        case .pencil, .marker:
            let extra = kind == .marker ? markerWidth(s) / 2 : 0
            if points.count == 1 { return hypot(p.x - a.x, p.y - a.y) <= tol + extra }
            return zip(points, points.dropFirst()).contains { segmentDistance(p, $0, $1) <= tol + extra }
        case .rect, .neon:
            let outer = rect.insetBy(dx: -tol, dy: -tol)
            if kind == .rect && fill != .stroke { return outer.contains(p) }
            return outer.contains(p) && !rect.insetBy(dx: tol, dy: tol).contains(p)
        case .ellipse:
            let r = rect
            guard r.width > 0, r.height > 0 else { return false }
            let dx = (p.x - r.midX) / (r.width / 2), dy = (p.y - r.midY) / (r.height / 2)
            let d = sqrt(dx * dx + dy * dy)
            if fill != .stroke { return d <= 1 + tol / min(r.width, r.height) }
            return abs(d - 1) <= tol / min(r.width / 2, r.height / 2)
        default:
            return bounds(s).contains(p)
        }
    }

    mutating func move(by d: CGVector) {
        points = points.map { CGPoint(x: $0.x + d.dx, y: $0.y + d.dy) }
    }

    /// Kinds that are defined by two corner points and get drag handles.
    var hasHandles: Bool {
        switch kind {
        case .arrow, .line, .measure, .rect, .ellipse, .censor, .spotlight, .neon, .loupe, .image: true
        default: false
        }
    }

    /// Whether the annotation is too small to keep after a click without a drag.
    func isDegenerate(_ s: CGFloat) -> Bool {
        switch kind {
        case .pencil, .marker: return points.count < 2
        case .loupe: return loupeRadius < 8 * s
        case .arrow, .line, .measure: return hypot(b.x - a.x, b.y - a.y) < 4 * s
        case .rect, .ellipse, .censor, .spotlight, .neon, .image: return rect.width < 4 * s || rect.height < 4 * s
        default: return false
        }
    }
}

func segmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y
    let len2 = dx * dx + dy * dy
    guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
    let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
    return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
}
