// Generates Resources/AppIcon.icns: a bullfinch perched on a camera.
// Drawn entirely in code (no external artwork).
//   swift scripts/make-icon.swift [output-dir]
import AppKit

let S: CGFloat = 1024
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func linear(_ ctx: CGContext, _ colors: [CGColor], from a: CGPoint, to b: CGPoint) {
    let g = CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func radial(_ ctx: CGContext, _ colors: [CGColor], center: CGPoint, radius: CGFloat) {
    let g = CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: nil)!
    ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [.drawsAfterEndLocation])
}

func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, rotate: CGFloat = 0) -> CGPath {
    var t = CGAffineTransform(translationX: cx, y: cy).rotated(by: rotate)
    return CGPath(ellipseIn: CGRect(x: -rx, y: -ry, width: 2 * rx, height: 2 * ry), transform: &t)
}

func fill(_ ctx: CGContext, _ path: CGPath, _ color: CGColor) {
    ctx.addPath(path); ctx.setFillColor(color); ctx.fillPath()
}

/// Runs `body` clipped to `path`.
func clipped(_ ctx: CGContext, _ path: CGPath, _ body: () -> Void) {
    ctx.saveGState(); ctx.addPath(path); ctx.clip(); body(); ctx.restoreGState()
}

func drawIcon(_ ctx: CGContext) {
    // macOS icon grid: 824 pt rounded square centered in 1024.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0x000000, 0.45))
    fill(ctx, tilePath, rgb(0x150C22))
    ctx.restoreGState()

    clipped(ctx, tilePath) {
        linear(ctx, [rgb(0x2C1745), rgb(0x0B0714)], from: CGPoint(x: 0, y: 924), to: CGPoint(x: 0, y: 100))
        radial(ctx, [rgb(0xFF3D9E, 0.28), rgb(0xFF3D9E, 0)], center: CGPoint(x: 230, y: 860), radius: 520)
        radial(ctx, [rgb(0x1AE5FF, 0.16), rgb(0x1AE5FF, 0)], center: CGPoint(x: 860, y: 170), radius: 480)
    }

    drawCamera(ctx)
    drawBullfinch(ctx)

    // Glassy top sheen and hairline.
    clipped(ctx, tilePath) {
        linear(ctx, [rgb(0xFFFFFF, 0.10), rgb(0xFFFFFF, 0)], from: CGPoint(x: 0, y: 924), to: CGPoint(x: 0, y: 640))
    }
    ctx.addPath(tilePath)
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.10))
    ctx.setLineWidth(3)
    ctx.strokePath()
}

func drawCamera(_ ctx: CGContext) {
    let body = CGRect(x: 205, y: 215, width: 614, height: 390)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 74, cornerHeight: 74, transform: nil)
    let finder = CGPath(roundedRect: CGRect(x: 255, y: 585, width: 160, height: 62), cornerWidth: 20, cornerHeight: 20, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 36, color: rgb(0x000000, 0.6))
    fill(ctx, finder, rgb(0x24242C))
    fill(ctx, bodyPath, rgb(0x24242C))
    ctx.restoreGState()

    clipped(ctx, finder) { linear(ctx, [rgb(0x3A3A46), rgb(0x24242C)], from: CGPoint(x: 0, y: 647), to: CGPoint(x: 0, y: 585)) }
    clipped(ctx, bodyPath) {
        linear(ctx, [rgb(0x3A3A46), rgb(0x1A1A21)], from: CGPoint(x: 0, y: 605), to: CGPoint(x: 0, y: 215))
        // Leatherette band.
        ctx.setFillColor(rgb(0x121217))
        ctx.fill(CGRect(x: 205, y: 300, width: 614, height: 200))
        ctx.setFillColor(rgb(0xFFFFFF, 0.06))
        ctx.fill(CGRect(x: 205, y: 498, width: 614, height: 3))
    }
    // Flash window and shutter accent.
    fill(ctx, CGPath(roundedRect: CGRect(x: 690, y: 530, width: 80, height: 40), cornerWidth: 10, cornerHeight: 10, transform: nil), rgb(0xE9E4F5, 0.85))
    fill(ctx, ellipse(282, 545, 16, 16), rgb(0xFF3D9E))

    // Lens.
    let c = CGPoint(x: 512, y: 400)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: rgb(0x000000, 0.6))
    fill(ctx, ellipse(c.x, c.y, 158, 158), rgb(0x4A4A57))
    ctx.restoreGState()
    clipped(ctx, ellipse(c.x, c.y, 158, 158)) { linear(ctx, [rgb(0x60606E), rgb(0x2A2A33)], from: CGPoint(x: 0, y: 558), to: CGPoint(x: 0, y: 242)) }
    fill(ctx, ellipse(c.x, c.y, 128, 128), rgb(0x0C0C11))
    clipped(ctx, ellipse(c.x, c.y, 104, 104)) {
        radial(ctx, [rgb(0x2E3C78), rgb(0x141A38), rgb(0x05060C)], center: CGPoint(x: c.x - 20, y: c.y + 24), radius: 120)
        // Neon reflections.
        ctx.setLineCap(.round)
        ctx.setLineWidth(14)
        ctx.setStrokeColor(rgb(0xFF3D9E, 0.85))
        ctx.addArc(center: c, radius: 72, startAngle: .pi * 0.62, endAngle: .pi * 0.92, clockwise: false)
        ctx.strokePath()
        ctx.setStrokeColor(rgb(0x1AE5FF, 0.75))
        ctx.setLineWidth(10)
        ctx.addArc(center: c, radius: 72, startAngle: -.pi * 0.38, endAngle: -.pi * 0.18, clockwise: false)
        ctx.strokePath()
    }
    fill(ctx, ellipse(c.x - 34, c.y + 38, 16, 16), rgb(0xFFFFFF, 0.9))
    fill(ctx, ellipse(c.x + 30, c.y - 30, 7, 7), rgb(0xFFFFFF, 0.5))
}

func drawBullfinch(_ ctx: CGContext) {
    // Perched on the camera's top plate, facing left.
    let gray = rgb(0x8E929C), grayDark = rgb(0x6D717B)
    let red = rgb(0xEC5A4E), redLight = rgb(0xF48A74)
    let black = rgb(0x111114)

    // Feet.
    ctx.setStrokeColor(rgb(0x3B2E2E))
    ctx.setLineWidth(9)
    ctx.setLineCap(.round)
    for x: CGFloat in [585, 625] {
        ctx.move(to: CGPoint(x: x, y: 640)); ctx.addLine(to: CGPoint(x: x - 6, y: 607))
        ctx.move(to: CGPoint(x: x - 22, y: 607)); ctx.addLine(to: CGPoint(x: x + 14, y: 607))
    }
    ctx.strokePath()

    // Tail (black wedge) behind the body.
    let tail = CGMutablePath()
    tail.move(to: CGPoint(x: 700, y: 735))
    tail.addLine(to: CGPoint(x: 838, y: 668))
    tail.addLine(to: CGPoint(x: 828, y: 636))
    tail.addLine(to: CGPoint(x: 690, y: 690))
    tail.closeSubpath()
    fill(ctx, tail, black)

    // Body with soft shadow on the camera.
    let body = ellipse(605, 735, 140, 112, rotate: -0.12)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: rgb(0x000000, 0.55))
    fill(ctx, body, gray)
    ctx.restoreGState()

    clipped(ctx, body) {
        linear(ctx, [gray, grayDark], from: CGPoint(x: 0, y: 850), to: CGPoint(x: 0, y: 700))
        // Rosy breast and belly (front/lower half).
        let breast = ellipse(548, 690, 132, 112, rotate: -0.2)
        clipped(ctx, breast) {
            linear(ctx, [redLight, red, rgb(0xC9443C)], from: CGPoint(x: 470, y: 780), to: CGPoint(x: 640, y: 620))
        }
        // White rump just before the tail.
        fill(ctx, ellipse(728, 712, 26, 30), rgb(0xF4F2F0))
    }

    // Wing: black with a white bar.
    let wing = ellipse(660, 752, 98, 52, rotate: -0.32)
    fill(ctx, wing, black)
    clipped(ctx, wing) {
        ctx.setStrokeColor(rgb(0xF2F0EE))
        ctx.setLineWidth(17)
        ctx.move(to: CGPoint(x: 585, y: 805)); ctx.addLine(to: CGPoint(x: 735, y: 742))
        ctx.strokePath()
        ctx.setStrokeColor(rgb(0xB9BCC4))
        ctx.setLineWidth(7)
        ctx.move(to: CGPoint(x: 600, y: 775)); ctx.addLine(to: CGPoint(x: 735, y: 718))
        ctx.strokePath()
    }

    // Head: rosy cheeks, black cap and chin around the beak.
    let head = ellipse(492, 808, 86, 82)
    fill(ctx, head, red)
    clipped(ctx, head) {
        linear(ctx, [redLight, red], from: CGPoint(x: 440, y: 790), to: CGPoint(x: 540, y: 740))
        let cap = CGMutablePath()
        cap.addEllipse(in: CGRect(x: 392, y: 812, width: 210, height: 130))
        fill(ctx, cap, black)
        fill(ctx, ellipse(420, 792, 46, 40), black)   // face mask around the beak
        // Gray nape where the cap meets the back.
        clipped(ctx, ellipse(590, 805, 58, 62)) {
            linear(ctx, [gray, grayDark], from: CGPoint(x: 0, y: 880), to: CGPoint(x: 0, y: 730))
        }
    }
    // Blend the head into the back so there is no seam.
    clipped(ctx, ellipse(592, 795, 52, 50)) {
        clipped(ctx, body) { linear(ctx, [gray, grayDark], from: CGPoint(x: 0, y: 860), to: CGPoint(x: 0, y: 720)) }
    }
    fill(ctx, wing, black)
    clipped(ctx, wing) {
        ctx.setStrokeColor(rgb(0xF2F0EE))
        ctx.setLineWidth(17)
        ctx.move(to: CGPoint(x: 585, y: 805)); ctx.addLine(to: CGPoint(x: 735, y: 742))
        ctx.strokePath()
        ctx.setStrokeColor(rgb(0xB9BCC4))
        ctx.setLineWidth(7)
        ctx.move(to: CGPoint(x: 600, y: 775)); ctx.addLine(to: CGPoint(x: 735, y: 718))
        ctx.strokePath()
    }

    // Stubby beak.
    let beak = CGMutablePath()
    beak.move(to: CGPoint(x: 418, y: 822))
    beak.addQuadCurve(to: CGPoint(x: 366, y: 800), control: CGPoint(x: 380, y: 822))
    beak.addQuadCurve(to: CGPoint(x: 420, y: 778), control: CGPoint(x: 380, y: 780))
    beak.closeSubpath()
    fill(ctx, beak, rgb(0x1C1C22))
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.18))
    ctx.setLineWidth(3)
    ctx.move(to: CGPoint(x: 410, y: 801)); ctx.addLine(to: CGPoint(x: 376, y: 801))
    ctx.strokePath()

    // Eye with a catch-light.
    fill(ctx, ellipse(462, 828, 15, 15), rgb(0x050506))
    fill(ctx, ellipse(457, 834, 5.5, 5.5), rgb(0xFFFFFF, 0.95))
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
