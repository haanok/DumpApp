// Generates Resources/AppIcon.icns: the menu bar bullfinch-in-a-viewfinder, in color.
// Built together with Sources/DumpApp/StatusIcon.swift so both icons share one geometry.
// Run via scripts/make-icon.sh.
import AppKit

let S: CGFloat = 1024
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: nil)!
}

func drawIcon(_ ctx: CGContext) {
    // macOS icon grid: 824 px rounded square centered in 1024.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0x000000, 0.45))
    ctx.addPath(tilePath); ctx.setFillColor(rgb(0x140B22)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0x261440), rgb(0x0A0612)]), start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
    // One soft glow behind the bird for depth.
    ctx.drawRadialGradient(gradient([rgb(0xFF3D9E, 0.20), rgb(0xFF3D9E, 0)]), startCenter: CGPoint(x: 470, y: 560), startRadius: 0,
                           endCenter: CGPoint(x: 470, y: 560), endRadius: 400, options: [])
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.08), rgb(0xFFFFFF, 0)]), start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 660), options: [])
    ctx.restoreGState()
    ctx.addPath(tilePath)
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.10))
    ctx.setLineWidth(3)
    ctx.strokePath()

    drawGlyph(ctx)
}

/// The menu bar glyph, scaled into the tile: white viewfinder, white bullfinch with a rosy breast.
func drawGlyph(_ ctx: CGContext) {
    let g = StatusIcon.geometry
    let box: CGFloat = 600
    let k = box / 18
    let white = rgb(0xF7F5F2)

    ctx.saveGState()
    ctx.translateBy(x: (S - box) / 2, y: (S - box) / 2)
    ctx.scaleBy(x: k, y: k)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // Viewfinder corners.
    ctx.addPath(g.corners)
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.92))
    ctx.setLineWidth(g.cornerWidth * 0.85)
    ctx.strokePath()

    // Bird, in its own layer so the cut-outs show the background and the shadow covers the whole shape.
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: rgb(0x000000, 0.45))   // shadow units are pixels
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.setFillColor(white)
    // Fill separately: overlapping shapes in one path can cancel out and leave holes.
    for shape in [g.bird, g.beak, g.tail] {
        ctx.addPath(shape)
        ctx.fillPath()
    }

    // Rosy breast and cheeks, kept inside the body and head.
    ctx.saveGState()
    ctx.addPath(g.bird); ctx.clip()
    ctx.addEllipse(in: g.breast)
    ctx.clip()
    let b = g.breast
    ctx.drawLinearGradient(gradient([rgb(0xF58A73), rgb(0xEC5A4E), rgb(0xD9473F)]),
                           start: CGPoint(x: b.minX, y: b.maxY), end: CGPoint(x: b.maxX, y: b.minY), options: [])
    ctx.restoreGState()

    ctx.setBlendMode(.clear)
    ctx.fillEllipse(in: g.eye)
    ctx.addPath(g.wing)
    ctx.setLineWidth(g.wingWidth)
    ctx.strokePath()
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

// MARK: Output

func render(_ px: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(px) / S, y: CGFloat(px) / S)
    drawIcon(ctx)
    return ctx.makeImage()!
}

func writePNG(_ img: CGImage, _ url: URL) {
    let data = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!
    try! data.write(to: url)
}

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources")
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    writePNG(render(base), iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    writePNG(render(base * 2), iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let icns = outDir.appendingPathComponent("AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
try! p.run()
p.waitUntilExit()
writePNG(render(1024), outDir.appendingPathComponent("AppIcon-preview.png"))
try? FileManager.default.removeItem(at: iconset)
print(p.terminationStatus == 0 ? "wrote \(icns.path)" : "iconutil failed")
