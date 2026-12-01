#if DEBUG
import AppKit
import AVFoundation

/// Debug builds only: `DumpApp --preview <input.png> <outDir>` renders the editor with sample
/// annotations, the flattened export, Beautify, and a scroll-stitch self-test — no screen
/// recording permission needed. Used to check the look and the core logic.
@MainActor
enum DebugPreview {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--preview"), args.count > i + 2 else { return false }
        let input = URL(fileURLWithPath: args[i + 1])
        let out = URL(fileURLWithPath: args[i + 2], isDirectory: true)
        guard let src = Storage.loadImage(input) else { print("could not read \(input.path)"); return true }
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        if ProcessInfo.processInfo.environment["DUMPAPP_MEDIA_TEST"] != nil {
            runMediaTest(out: out)
            return true
        }
        let s: CGFloat = 2
        let W = CGFloat(src.width), H = CGFloat(src.height)

        func write(_ img: CGImage?, _ name: String) {
            guard let img else { print("FAILED \(name)"); return }
            let data = Storage.pngData(img)
            try? data?.write(to: out.appendingPathComponent(name))
            print("wrote \(name)")
        }

        // Menu bar icon sheet: large on the left, then real size (2× pixels) on light and dark bars.
        do {
            let sheet = NSImage(size: NSSize(width: 420, height: 160), flipped: false) { r in
                NSColor(white: 0.5, alpha: 1).setFill(); r.fill()
                for (i, (bg, fg)) in [(NSColor(white: 0.93, alpha: 1), NSColor.black), (NSColor(white: 0.12, alpha: 1), NSColor.white)].enumerated() {
                    let big = NSRect(x: 10 + CGFloat(i) * 150, y: 10, width: 140, height: 140)
                    bg.setFill(); big.fill()
                    let bar = NSRect(x: 320, y: 90 - CGFloat(i) * 60, width: 90, height: 44)
                    bg.setFill(); bar.fill()
                    for (rect, scale) in [(big.insetBy(dx: 14, dy: 14), CGFloat(112) / 18), (NSRect(x: bar.midX - 9, y: bar.midY - 9, width: 18, height: 18), 1)] {
                        guard let ctx = NSGraphicsContext.current?.cgContext else { continue }
                        ctx.saveGState()
                        ctx.translateBy(x: rect.minX, y: rect.minY)
                        ctx.scaleBy(x: scale, y: scale)
                        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                        StatusIcon.draw(in: ctx)
                        ctx.setBlendMode(.sourceIn)          // tint like a template image
                        ctx.setFillColor(fg.cgColor)
                        ctx.fill(CGRect(x: 0, y: 0, width: 18, height: 18))
                        ctx.endTransparencyLayer()
                        ctx.restoreGState()
                    }
                }
                return true
            }
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 840, pixelsHigh: 320, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = sheet.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            sheet.draw(in: NSRect(origin: .zero, size: sheet.size))
            NSGraphicsContext.restoreGraphicsState()
            write(rep.cgImage, "status-icon.png")

            // Recording pill on light, dark and busy (wallpaper-like) menu bars.
            let pill = StatusIcon.recordingPill(elapsed: "1:07")
            let bars = NSImage(size: NSSize(width: 360, height: 40), flipped: false) { r in
                let backs: [NSColor] = [NSColor(white: 0.93, alpha: 1), NSColor(white: 0.1, alpha: 1), Swatch.purple]
                for (i, c) in backs.enumerated() {
                    let slot = NSRect(x: CGFloat(i) * 120, y: 0, width: 120, height: 40)
                    c.setFill(); slot.fill()
                    pill.draw(in: NSRect(x: slot.midX - pill.size.width / 2, y: slot.midY - 9, width: pill.size.width, height: 18))
                }
                return true
            }
            let barRep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1080, pixelsHigh: 120, bitsPerSample: 8, samplesPerPixel: 4,
                                          hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            barRep.size = bars.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: barRep)
            bars.draw(in: NSRect(origin: .zero, size: bars.size))
            NSGraphicsContext.restoreGraphicsState()
            write(barRep.cgImage, "recording-pill.png")
        }

        // Missing SF Symbols would render as blank buttons.
        let symbols = Tool.allCases.map(\.symbol) + [
            "arrow.uturn.backward", "arrow.uturn.forward", "text.viewfinder", "wand.and.stars", "slider.horizontal.3",
            "photo.artframe", "pin", "doc.on.doc", "square.and.arrow.down", "arrow.right", "arrow.left.and.right",
            "chevron.right", "arrowshape.right.fill", "square", "square.lefthalf.filled", "square.fill", "circle",
            "circle.lefthalf.filled", "circle.fill", "square.grid.3x3.fill", "drop.fill", "circle.dashed", "bold",
            "character.textbox", "trash", "pencil.tip.crop.circle", "folder", "xmark", "rectangle.dashed", "macwindow",
            "arrow.up.and.down.text.horizontal", "record.circle", "timer", "clock.arrow.circlepath", "photo", "gearshape",
            "stop.circle.fill", "camera.viewfinder", "eyedropper", "checkmark.shield.fill", "film.fill",
        ]
        let missing = symbols.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }
        print(missing.isEmpty ? "all symbols present" : "MISSING SYMBOLS: \(missing)")

        // Editor with one of every annotation.
        let editor = EditorWindowController(image: src, scale: s, fileURL: out.appendingPathComponent("unused.png"))
        func add(_ kind: Annotation.Kind, _ pts: [CGPoint], _ f: (inout Annotation) -> Void = { _ in }) {
            editor.beginChange()
            var a = editor.makeAnnotation(kind, points: pts)
            f(&a)
            editor.insertLive(a)
            editor.finishLive()
        }
        add(.arrow, [CGPoint(x: W * 0.12, y: H * 0.20), CGPoint(x: W * 0.30, y: H * 0.42)])
        add(.arrow, [CGPoint(x: W * 0.80, y: H * 0.08), CGPoint(x: W * 0.62, y: H * 0.26)]) { $0.arrowStyle = .thick; $0.color = Neon.cyan }
        add(.rect, [CGPoint(x: W * 0.205, y: H * 0.205), CGPoint(x: W * 0.395, y: H * 0.385)]) { $0.color = Neon.lime }
        add(.ellipse, [CGPoint(x: W * 0.56, y: H * 0.52), CGPoint(x: W * 0.80, y: H * 0.66)]) { $0.fill = .both; $0.color = Neon.yellow }
        add(.neon, [CGPoint(x: W * 0.395, y: H * 0.205), CGPoint(x: W * 0.585, y: H * 0.385)]) { $0.color = Neon.pink }
        add(.censor, [CGPoint(x: W * 0.20, y: H * 0.70), CGPoint(x: W * 0.48, y: H * 0.78)])
        add(.marker, (0..<20).map { CGPoint(x: W * 0.21 + CGFloat($0) * W * 0.012, y: H * 0.437) }) { $0.color = Neon.yellow }
        add(.pencil, (0..<30).map { CGPoint(x: W * 0.62 + CGFloat($0) * 8, y: H * 0.82 + sin(CGFloat($0) / 3) * 20) }) { $0.color = Neon.purple }
        add(.measure, [CGPoint(x: W * 0.21, y: H * 0.15), CGPoint(x: W * 0.39, y: H * 0.15)]) { $0.color = Neon.cyan }
        add(.loupe, [CGPoint(x: W * 0.88, y: H * 0.45), CGPoint(x: W * 0.88 + 120, y: H * 0.45)])
        var t = editor.makeAnnotation(.text, points: [CGPoint(x: W * 0.62, y: H * 0.72)])
        t.text = "Look here!"
        t.textBackground = true
        t.color = Neon.pink
        editor.beginChange(); editor.insertLive(t); editor.finishLive()
        editor.setTool(.number)
        editor.placeAnnotation(at: CGPoint(x: W * 0.20, y: H * 0.20))
        editor.placeAnnotation(at: CGPoint(x: W * 0.395, y: H * 0.20))
        editor.setTool(.stamp)
        editor.placeAnnotation(at: CGPoint(x: W * 0.93, y: H * 0.12))
        // Simulated freehand drags through the real mouse handlers (this used to crash).
        // DUMPAPP_SHOWCASE=1 skips them to render a clean README screenshot.
        let showcase = ProcessInfo.processInfo.environment["DUMPAPP_SHOWCASE"] != nil
        if !showcase, let window = editor.window {
            window.contentView?.layoutSubtreeIfNeeded()
            let canvas = editor.canvas
            for tool in [Tool.pencil, .marker] {
                editor.setTool(tool)
                let before = editor.doc.annotations.count
                let r = canvas.convert(canvas.imageRect, to: nil)
                func event(_ type: NSEvent.EventType, _ i: Int) -> NSEvent {
                    let p = NSPoint(x: r.minX + r.width * (0.15 + CGFloat(i) * 0.02), y: r.minY + r.height * (0.12 + sin(CGFloat(i) / 2) * 0.03))
                    return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                canvas.mouseDown(with: event(.leftMouseDown, 0))
                for i in 1...25 { canvas.mouseDragged(with: event(.leftMouseDragged, i)) }
                canvas.mouseUp(with: event(.leftMouseUp, 25))
                let added = editor.doc.annotations.count - before
                let pts = editor.doc.annotations.last?.points.count ?? 0
                print("simulated \(tool) drag: \(added == 1 && pts > 10 ? "OK" : "FAILED") (\(pts) points)")
            }
        }
        editor.setTool(.select)
        editor.select(editor.doc.annotations[3].id)

        if let view = editor.window?.contentView {
            view.layoutSubtreeIfNeeded()
            // Always render at 2× so screenshots are crisp regardless of the current display.
            if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                rep.size = view.bounds.size
                view.cacheDisplay(in: view.bounds, to: rep)
                write(rep.cgImage, "editor-ui.png")
                if showcase, let ui = rep.cgImage {
                    let style = ImageOps.BeautifyStyle(gradient: 0, padding: 44, radius: 14, shadow: true, windowFrame: true)
                    write(ImageOps.beautify(ui, style: style, scale: 2), "showcase.png")
                }
            }
        }
        let flat = editor.flattened()
        write(flat, "flattened.png")
        write(ImageOps.beautify(flat, style: ImageOps.BeautifyStyle(gradient: 0, padding: 64, radius: 14, shadow: true, windowFrame: true), scale: s), "beautify.png")
        write(ImageOps.enhance(src, region: CGRect(x: W * 0.4, y: H * 0.2, width: W * 0.2, height: H * 0.2), scale: s,
                               glow: Neon.pink.cgColor, rim: Neon.cyan.cgColor), "enhance.png")
        write(ImageOps.adjust(src, .noir), "adjust-noir.png")

        // Scroll stitching self-test: two overlapping windows into a tall image.
        let frameH = Int(H * 0.5)
        for shift in [0, 37, 180, 400] {
            guard let a = src.cropping(to: CGRect(x: 0, y: 100, width: src.width, height: frameH)),
                  let b = src.cropping(to: CGRect(x: 0, y: 100 + shift, width: src.width, height: frameH)) else { continue }
            let found = ScrollStitcher.offset(previous: a, next: b)
            print("stitch shift \(shift): found \(found) \(found == shift ? "OK" : "MISMATCH")")
        }
        return true
    }

    // MARK: Media editors self-test

    private final class Flag: @unchecked Sendable { var done = false }

    private static func spin(until done: () -> Bool, timeout: Double = 60) {
        let end = Date().addingTimeInterval(timeout)
        while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    private static func wait<T>(_ op: @escaping @MainActor () async throws -> T) throws -> T {
        var result: Result<T, Error>?
        Task { @MainActor in
            do { result = .success(try await op()) } catch { result = .failure(error) }
        }
        spin(until: { result != nil })
        guard let r = result else { throw NSError(domain: "DumpApp", code: 99, userInfo: [NSLocalizedDescriptionKey: "timed out"]) }
        return try r.get()
    }

    private static func check(_ ok: Bool, _ what: String) { print("media: \(what): \(ok ? "OK" : "FAILED")") }

    /// 3 s test clip: color changes each second, a moving bar and the frame number.
    private static func makeTestVideo(_ url: URL, seconds: Int = 3, fps: Int = 30) throws {
        try? FileManager.default.removeItem(at: url)
        let w = 640, h = 400
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let colors: [NSColor] = [Swatch.pink, Swatch.cyan, Swatch.lime, Swatch.yellow]
        for i in 0..<(seconds * fps) {
            while !input.isReadyForMoreMediaData { usleep(1000) }
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let pb = buffer else { continue }
            CVPixelBufferLockBaseAddress(pb, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                ctx.setFillColor(colors[(i / fps) % colors.count].cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.setFillColor(CGColor(gray: 0, alpha: 0.85))
                ctx.fill(CGRect(x: CGFloat(i % fps) / CGFloat(fps) * CGFloat(w - 60), y: 40, width: 60, height: 40))
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                ("Frame \(i)" as NSString).draw(at: NSPoint(x: 40, y: 200), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 64), .foregroundColor: NSColor.black])
                NSGraphicsContext.restoreGraphicsState()
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        let flag = Flag()
        writer.finishWriting { flag.done = true }
        spin(until: { flag.done })
    }

    private static func render(_ window: NSWindow?, _ name: String, to out: URL) {
        window?.displayIfNeeded()
        guard let view = window?.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        try? Storage.pngData(rep.cgImage!)?.write(to: out.appendingPathComponent(name))
        print("wrote \(name)")
    }

    static func runMediaTest(out: URL) {
        // Edit math.
        let e = VideoEdit(segments: [VideoSegment(start: 0, end: 1), VideoSegment(start: 2, end: 3)], speed: 2)
        check(abs(e.outputDuration - 1) < 1e-9, "output duration with a cut and 2x speed")
        check(abs((e.outputTime(forSource: 2.5) ?? -1) - 0.75) < 1e-9, "source → output time")
        check(abs(e.sourceTime(forOutput: 0.75) - 2.5) < 1e-9, "output → source time")
        check(e.outputTime(forSource: 1.5) == nil && e.nearestKept(1.5) == 2, "cut-out time snaps to the next part")

        do {
            let video = out.appendingPathComponent("test-clip.mp4")
            try makeTestVideo(video)
            let asset = AVURLAsset(url: video)
            let source = try wait { try await asset.load(.duration).seconds }
            check(abs(source - 3) < 0.1, "test clip is 3 s (\(String(format: "%.2f", source)) s)")
            guard let track = try wait({ try await asset.loadTracks(withMediaType: .video).first }) else { check(false, "video track"); return }

            for (edit, expected, name) in [
                (VideoEdit(segments: [VideoSegment(start: 0, end: 1), VideoSegment(start: 2, end: 3)]), 2.0, "cut middle second"),
                (VideoEdit(segments: [VideoSegment(start: 0, end: 3)], speed: 2), 1.5, "2x speed"),
                (VideoEdit(segments: [VideoSegment(start: 0.5, end: 2.5)], speed: 0.5), 4.0, "trim + 0.5x speed"),
            ] {
                guard let comp = VideoEditorWindowController.makeComposition(video: track, audio: [], transform: .identity, edit: edit) else { check(false, name); continue }
                let url = out.appendingPathComponent("export-\(name.replacingOccurrences(of: " ", with: "-")).mp4")
                try? FileManager.default.removeItem(at: url)
                try wait { try await VideoEditorWindowController.exportVideo(comp, to: url) }
                let d = try wait { try await AVURLAsset(url: url).load(.duration).seconds }
                check(abs(d - expected) < 0.15, "MP4 export, \(name): \(String(format: "%.2f", d)) s (expected \(expected))")
            }

            // GIF from an edited composition, then the GIF document round trip.
            let comp = VideoEditorWindowController.makeComposition(video: track, audio: [], transform: .identity,
                                                                   edit: VideoEdit(segments: [VideoSegment(start: 0, end: 1), VideoSegment(start: 2, end: 3)]))!
            let gifURL = out.appendingPathComponent("test.gif")
            try? FileManager.default.removeItem(at: gifURL)
            try wait { try await GIFExporter.export(comp, fps: 10, maxWidth: 320, to: gifURL) }
            guard var doc = GIFDoc.load(gifURL) else { check(false, "GIF loads"); return }
            check(doc.frames.count == 20 && doc.frames[0].width == 320, "GIF export: \(doc.frames.count) frames, \(doc.frames[0].width) px wide")
            doc.delays[0] = 0.5
            doc.loopCount = 1
            let small = out.appendingPathComponent("test-small.gif")
            try doc.write(to: small, maxWidth: 160)
            let back = GIFDoc.load(small)
            check(back?.frames.first?.width == 160 && abs((back?.delays.first ?? 0) - 0.5) < 0.011 && back?.loopCount == 1,
                  "GIF save keeps delays and loop, resizes to 160 px")

            // Zoom: mapping across a cut, then pixels of an exported zoomed frame.
            let zEdit = VideoEdit(segments: [VideoSegment(start: 0, end: 1), VideoSegment(start: 2, end: 3)],
                                  zooms: [ZoomRegion(start: 0.5, end: 2.5, rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5))])
            let pieces = zEdit.outputZooms
            check(pieces.count == 2 && abs(pieces[0].start - 0.5) < 1e-9 && abs(pieces[0].end - 1) < 1e-9
                  && abs(pieces[1].start - 1) < 1e-9 && abs(pieces[1].end - 1.5) < 1e-9, "zoom spanning a cut maps to two pieces")

            let zoomEdit = VideoEdit(segments: [VideoSegment(start: 0, end: 3)],
                                     zooms: [ZoomRegion(start: 1, end: 2.5, rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5))])
            let zComp = VideoEditorWindowController.makeComposition(video: track, audio: [], transform: .identity, edit: zoomEdit)!
            let size = CGSize(width: 640, height: 400)
            let vc = VideoEditorWindowController.makeVideoComposition(for: zComp, edit: zoomEdit, renderSize: size, transform: .identity,
                                                                      frameDuration: CMTime(value: 1, timescale: 30))
            let zoomURL = out.appendingPathComponent("export-zoom.mp4")
            try? FileManager.default.removeItem(at: zoomURL)
            try wait { try await VideoEditorWindowController.exportVideo(zComp, videoComposition: vc, to: zoomURL) }
            func frame(_ url: URL, _ t: Double) throws -> CGImage {
                try wait {
                    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                    gen.requestedTimeToleranceBefore = .zero
                    gen.requestedTimeToleranceAfter = .zero
                    return try await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
                }
            }
            /// Mean gray difference after shrinking both images to 64 × 40.
            func diff(_ a: CGImage, _ b: CGImage) -> Double {
                func gray(_ img: CGImage) -> [UInt8] {
                    var px = [UInt8](repeating: 0, count: 64 * 40)
                    let ctx = CGContext(data: &px, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 64,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
                    ctx.interpolationQuality = .medium
                    ctx.draw(img, in: CGRect(x: 0, y: 0, width: 64, height: 40))
                    return px
                }
                let ga = gray(a), gb = gray(b)
                return zip(ga, gb).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(ga.count)
            }
            // Compare the exported frame with the rect the motion should show at that moment.
            let sampleT = 1.75
            let zkeys = ZoomMotion.keyframes(start: 1, end: 2.5, target: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), fps: 30)
            let k1 = zkeys.lastIndex { $0.time <= sampleT } ?? 0
            let k2 = min(k1 + 1, zkeys.count - 1)
            let span = max(zkeys[k2].time - zkeys[k1].time, 1e-9)
            let u = CGFloat(min(max((sampleT - zkeys[k1].time) / span, 0), 1))
            let ra = zkeys[k1].rect, rb = zkeys[k2].rect
            let expected = CGRect(x: ra.minX + (rb.minX - ra.minX) * u, y: ra.minY + (rb.minY - ra.minY) * u,
                                  width: ra.width + (rb.width - ra.width) * u, height: ra.height + (rb.height - ra.height) * u)
            let src = try frame(video, sampleT), zoomed = try frame(zoomURL, sampleT), outside = try frame(zoomURL, 0.5)
            let W = CGFloat(src.width), H = CGFloat(src.height)
            let crop = src.cropping(to: CGRect(x: expected.minX * W, y: expected.minY * H, width: expected.width * W, height: expected.height * H).integral)!
            let dZoom = diff(zoomed, crop), dFull = diff(zoomed, src), dOutside = diff(outside, try frame(video, 0.5))
            try? Storage.pngData(zoomed)?.write(to: out.appendingPathComponent("zoom-frame.png"))
            // Video compression alone gives a baseline difference (dOutside); the zoomed frame must be
            // about as close to the expected crop as that, and far from the unzoomed frame.
            check(dZoom < dOutside * 1.5 + 2 && dFull > dZoom * 2,
                  String(format: "zoomed export matches the expected %.2f× crop (diff %.1f vs full %.1f, outside zoom %.1f)",
                         1 / expected.width, dZoom, dFull, dOutside))

            // Cinematic motion: eased start/end, steady log-scale speed, anchored on the subject.
            let target = CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.4)
            let keys = ZoomMotion.keyframes(start: 0, end: 4, target: target, fps: 30)
            let rampSteps = keys.firstIndex { $0.time >= ZoomMotion.maxRamp - 1e-9 } ?? 0
            let widths = keys.map { Double($0.rect.width) }
            let first = keys.first!.rect, atHold = keys[rampSteps].rect, last = keys.last!.rect
            check(abs(first.width - 1) < 1e-6 && abs(last.width - 1) < 1e-6 && abs(first.minX) < 1e-6, "zoom starts and ends on the full frame")
            check(abs(atHold.width - target.width) < 1e-6 && abs(atHold.midX - target.midX) < 1e-6 && abs(atHold.midY - target.midY) < 1e-6,
                  "zoom lands exactly on the subject")
            check(zip(keys, keys.dropFirst()).allSatisfy { $0.time < $1.time }, "keyframe times increase")
            check(zip(widths.prefix(rampSteps + 1), widths.prefix(rampSteps + 1).dropFirst()).allSatisfy { $0 >= $1 - 1e-12 },
                  "push-in never reverses")
            let logW = widths.prefix(rampSteps + 1).map { log($0) }
            let steps = zip(logW, logW.dropFirst()).map { abs($1 - $0) }
            let startStep = steps.first!, midStep = steps[steps.count / 2]
            check(startStep < midStep * 0.05, String(format: "eased start (first step %.4f vs middle %.4f)", startStep, midStep))
            let holdKeys = keys.filter { $0.time > ZoomMotion.maxRamp && $0.time < 4 - ZoomMotion.maxRamp }
            check(holdKeys.allSatisfy { abs($0.rect.midX - target.midX) < 1e-6 && abs($0.rect.midY - target.midY) < 1e-6 }
                  && (holdKeys.last.map { Double($0.rect.width) < Double(target.width) / 1.05 } ?? false),
                  "hold drifts slowly inward, centered on the subject")

            // Filmstrip of the exported push-in for a visual check.
            let stripTimes = stride(from: 0.95, through: 1.55, by: 0.1).map { $0 }
            let stripFrames = try stripTimes.map { try frame(zoomURL, $0) }
            let thumbW = 200, thumbH = 125
            if let ctx = CGContext(data: nil, width: thumbW * stripFrames.count, height: thumbH, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                for (i, f) in stripFrames.enumerated() { ctx.draw(f, in: CGRect(x: i * thumbW, y: 0, width: thumbW - 4, height: thumbH)) }
                if let img = ctx.makeImage() { try? Storage.pngData(img)?.write(to: out.appendingPathComponent("zoom-filmstrip.png")) }
            }

            // Editor windows.
            let studio = VideoEditorWindowController.open(video)
            spin(until: { false }, timeout: 2.5)
            studio.perform(Selector(("addZoom")))
            spin(until: { false }, timeout: 0.5)
            render(studio.window, "studio-ui.png", to: out)
            ShortcutSheet.toggle(.studio, in: studio.window)
            if let sheet = studio.window?.childWindows?.last { render(sheet, "shortcuts-studio.png", to: out) }
            ShortcutSheet.dismiss()
            if let anyButton = studio.window?.contentView?.allSubviews.compactMap({ $0 as? ToolButton }).first(where: { $0.tipText.contains("Split") }) {
                HoverTip.shared.schedule(for: anyButton, tip: anyButton.tipText)
                spin(until: { HoverTip.shared.currentPanel != nil }, timeout: 2)
                render(HoverTip.shared.currentPanel, "hover-tip.png", to: out)
                HoverTip.shared.hide()
            }
            studio.window?.close()
            if let gifEditor = GIFEditorWindowController.open(gifURL) {
                spin(until: { false }, timeout: 0.6)
                render(gifEditor.window, "gif-editor-ui.png", to: out)
                gifEditor.window?.close()
            } else {
                check(false, "GIF editor opens")
            }
        } catch {
            print("media: FAILED with \(error.localizedDescription)")
        }
    }
}

extension NSView {
    var allSubviews: [NSView] { subviews + subviews.flatMap(\.allSubviews) }
}
#endif
