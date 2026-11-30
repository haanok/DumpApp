import AppKit
import CoreImage

/// Raster operations. Rects are image pixels with a top-left origin unless noted.
enum ImageOps {
    static let context = CIContext(options: [.useSoftwareRenderer: false])
    static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

    static func crop(_ image: CGImage, to rect: CGRect) -> CGImage? {
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard r.width >= 1, r.height >= 1 else { return nil }
        return image.cropping(to: r)
    }

    // MARK: Whole-image versions used by the censor tool

    static func pixelated(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let out = input.clampedToExtent()
            .applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: 12 * scale, kCIInputCenterKey: CIVector(x: 0, y: 0)])
            .cropped(to: input.extent)
        return render(out, image)
    }

    static func blurred(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let out = input.clampedToExtent().applyingGaussianBlur(sigma: Double(10 * scale)).cropped(to: input.extent)
        return render(out, image)
    }

    // MARK: Adjustments

    enum Adjust: String, CaseIterable {
        case vivid, noir, mono, sepia, chrome, fade, instant, brighten, invert
        var title: String {
            switch self {
            case .brighten: "Brighten"
            case .invert: "Invert Colors"
            default: rawValue.capitalized
            }
        }
    }

    static func adjust(_ image: CGImage, _ preset: Adjust) -> CGImage? {
        let input = CIImage(cgImage: image)
        let out: CIImage
        switch preset {
        case .vivid:
            out = input.applyingFilter("CIVibrance", parameters: ["inputAmount": 0.7])
                .applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.08, kCIInputSaturationKey: 1.12])
        case .noir: out = input.applyingFilter("CIPhotoEffectNoir")
        case .mono: out = input.applyingFilter("CIPhotoEffectMono")
        case .sepia: out = input.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: 0.85])
        case .chrome: out = input.applyingFilter("CIPhotoEffectChrome")
        case .fade: out = input.applyingFilter("CIPhotoEffectFade")
        case .instant: out = input.applyingFilter("CIPhotoEffectInstant")
        case .brighten:
            out = input.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 0.45])
                .applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.04])
        case .invert: out = input.applyingFilter("CIColorInvert")
        }
        return render(out.cropped(to: input.extent), image)
    }

    static func flipped(_ image: CGImage, horizontal: Bool) -> CGImage? {
        guard let ctx = bitmap(width: image.width, height: image.height, like: image) else { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        if horizontal {
            ctx.translateBy(x: w, y: 0); ctx.scaleBy(x: -1, y: 1)
        } else {
            ctx.translateBy(x: 0, y: h); ctx.scaleBy(x: 1, y: -1)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    static func downscaled(_ image: CGImage, by factor: CGFloat) -> CGImage? {
        let w = max(1, Int((CGFloat(image.width) / factor).rounded()))
        let h = max(1, Int((CGFloat(image.height) / factor).rounded()))
        guard let ctx = bitmap(width: w, height: h, like: image) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// Color of one pixel (top-left coordinates).
    static func sampleColor(_ image: CGImage, at p: CGPoint) -> NSColor? {
        let x = Int(p.x), y = Int(p.y)
        guard x >= 0, y >= 0, x < image.width, y < image.height else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: srgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return NSColor(srgbRed: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
    }

    // MARK: Enhance (spotlight + lift)

    /// Dims, desaturates and softens everything except `rect`, then lifts `rect` out of the
    /// image: punchier color, sharpened, slightly enlarged, rounded, with glow and a gradient rim.
    static func enhance(_ image: CGImage, region rect: CGRect, scale: CGFloat, glow: CGColor, rim: CGColor) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let r = rect.integral.intersection(bounds)
        guard r.width >= 4, r.height >= 4, let ctx = bitmap(width: image.width, height: image.height, like: image) else { return nil }

        let input = CIImage(cgImage: image)
        let ciR = flip(r, image.height)
        let background = input.clampedToExtent()
            .applyingGaussianBlur(sigma: Double(3 * scale))
            .cropped(to: bounds)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.45, kCIInputBrightnessKey: -0.04, kCIInputContrastKey: 0.92])
            .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -1.1])
        let focus = input.cropped(to: ciR)
            .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.45])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.08, kCIInputContrastKey: 1.06, kCIInputBrightnessKey: 0.01])
            .applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: 0.5])
            .cropped(to: ciR)
        guard let bg = context.createCGImage(background, from: bounds, format: .RGBA8, colorSpace: srgb),
              let fg = context.createCGImage(focus, from: ciR, format: .RGBA8, colorSpace: srgb) else { return nil }

        ctx.interpolationQuality = .high
        ctx.draw(bg, in: bounds)

        let pop: CGFloat = 1.05
        var dest = ciR.insetBy(dx: -ciR.width * (pop - 1) / 2, dy: -ciR.height * (pop - 1) / 2)
        if dest.width > bounds.width || dest.height > bounds.height { dest = ciR }
        dest.origin.x = min(max(dest.minX, 0), bounds.width - dest.width)
        dest.origin.y = min(max(dest.minY, 0), bounds.height - dest.height)
        let radius = min(12 * scale, min(dest.width, dest.height) * 0.12)
        let path = CGPath(roundedRect: dest, cornerWidth: radius, cornerHeight: radius, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 34 * scale, color: glow.copy(alpha: 0.9))
        ctx.addPath(path); ctx.setFillColor(glow); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -8 * scale), blur: 22 * scale, color: CGColor(gray: 0, alpha: 0.7))
        ctx.addPath(path); ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        ctx.draw(fg, in: dest)
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setLineWidth(max(1.5, 2 * scale))
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        if let gradient = CGGradient(colorsSpace: srgb, colors: [glow, rim] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(gradient, start: CGPoint(x: dest.minX, y: dest.maxY), end: CGPoint(x: dest.maxX, y: dest.minY), options: [])
        }
        ctx.restoreGState()
        return ctx.makeImage()
    }

    // MARK: Beautify

    struct BeautifyStyle {
        var gradient = 0
        var padding: CGFloat = 56     // points
        var radius: CGFloat = 12      // points
        var shadow = true
        var windowFrame = false
    }

    static let gradients: [(name: String, colors: [NSColor])] = [
        ("Vice", [Swatch.pink, Swatch.purple]),
        ("Synth", [Swatch.purple, Swatch.cyan]),
        ("Lagoon", [Swatch.cyan, NSColor(srgbRed: 0.17, green: 0.36, blue: 1, alpha: 1)]),
        ("Sunset", [NSColor(srgbRed: 1, green: 0.55, blue: 0.24, alpha: 1), Swatch.pink]),
        ("Mint", [Swatch.lime, Swatch.cyan]),
        ("Peach", [NSColor(srgbRed: 1, green: 0.83, blue: 0.65, alpha: 1), NSColor(srgbRed: 0.99, green: 0.40, blue: 0.52, alpha: 1)]),
        ("Dusk", [NSColor(srgbRed: 0.16, green: 0.11, blue: 0.24, alpha: 1), NSColor(srgbRed: 0.27, green: 0.19, blue: 0.55, alpha: 1)]),
        ("Noir", [NSColor(white: 0.16, alpha: 1), NSColor(white: 0, alpha: 1)]),
        ("Snow", [NSColor(white: 1, alpha: 1), NSColor(white: 0.88, alpha: 1)]),
        ("Graphite", [NSColor(srgbRed: 0.17, green: 0.17, blue: 0.19, alpha: 1), NSColor(srgbRed: 0.07, green: 0.07, blue: 0.08, alpha: 1)]),
        ("Paper", [NSColor(srgbRed: 0.96, green: 0.95, blue: 0.93, alpha: 1), NSColor(srgbRed: 0.86, green: 0.84, blue: 0.80, alpha: 1)]),
        ("Clear", []),
    ]

    /// Places the image on a gradient card with padding, rounded corners, shadow and an optional window frame.
    static func beautify(_ image: CGImage, style: BeautifyStyle, scale s: CGFloat) -> CGImage? {
        let pad = style.padding * s
        let bar: CGFloat = style.windowFrame ? 30 * s : 0
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        let W = Int(iw + 2 * pad), H = Int(ih + bar + 2 * pad)
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let colors = gradients[min(style.gradient, gradients.count - 1)].colors
        if colors.count >= 2, let g = CGGradient(colorsSpace: srgb, colors: colors.map(\.cgColor) as CFArray, locations: nil) {
            ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: CGFloat(H)), end: CGPoint(x: CGFloat(W), y: 0), options: [])
        }
        let card = CGRect(x: pad, y: pad, width: iw, height: ih + bar)
        let r = min(style.radius * s, min(card.width, card.height) / 4)
        let path = CGPath(roundedRect: card, cornerWidth: r, cornerHeight: r, transform: nil)
        if style.shadow {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -14 * s), blur: 40 * s, color: CGColor(gray: 0, alpha: 0.45))
            ctx.addPath(path); ctx.setFillColor(CGColor(gray: 0.1, alpha: 1)); ctx.fillPath()
            ctx.restoreGState()
        }
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        if bar > 0 {
            ctx.setFillColor(CGColor(srgbRed: 0.16, green: 0.15, blue: 0.2, alpha: 1))
            ctx.fill(CGRect(x: pad, y: pad + ih, width: iw, height: bar))
            let lights = [CGColor(srgbRed: 1, green: 0.37, blue: 0.34, alpha: 1),
                          CGColor(srgbRed: 1, green: 0.74, blue: 0.18, alpha: 1),
                          CGColor(srgbRed: 0.16, green: 0.78, blue: 0.25, alpha: 1)]
            for (i, c) in lights.enumerated() {
                ctx.setFillColor(c)
                ctx.fillEllipse(in: CGRect(x: pad + 14 * s + CGFloat(i) * 20 * s - 6 * s, y: pad + ih + bar / 2 - 6 * s,
                                           width: 12 * s, height: 12 * s))
            }
        }
        ctx.draw(image, in: CGRect(x: pad, y: pad, width: iw, height: ih))
        ctx.restoreGState()
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.12))
        ctx.setLineWidth(max(1, s))
        ctx.strokePath()
        return ctx.makeImage()
    }

    // MARK: Helpers

    /// RGBA bitmap context (bottom-left origin) in the image's color space when it is RGB.
    static func bitmap(width: Int, height: Int, like image: CGImage) -> CGContext? {
        let space = (image.colorSpace?.model == .rgb) ? image.colorSpace! : srgb
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ?? CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func render(_ ci: CIImage, _ like: CGImage) -> CGImage? {
        let space = (like.colorSpace?.model == .rgb) ? like.colorSpace! : srgb
        return context.createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: space)
    }

    /// Top-left-origin pixel rect → bottom-left-origin (Core Graphics / Core Image).
    static func flip(_ r: CGRect, _ height: Int) -> CGRect {
        CGRect(x: r.minX, y: CGFloat(height) - r.maxY, width: r.width, height: r.height)
    }
}
