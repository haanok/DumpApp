import AppKit
import AVFoundation
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Records a screen region to MP4 (H.264 + AAC), optionally converted to GIF afterwards.
final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let shared = Recorder()

    private let queue = DispatchQueue(label: "dumpapp.recorder")
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var micInput: AVAssetWriterInput?
    private var sessionStarted = false
    private var outputURL: URL?
    @MainActor private var chrome: RecordingChrome?
    @MainActor private(set) var isRecording = false
    @MainActor private(set) var startDate: Date?

    /// `rect` is in the screen's own coordinates (points, bottom-left origin).
    @MainActor
    func start(screen: NSScreen, rect: NSRect) async throws {
        guard !isRecording else { return }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let id = screen.displayID, let display = content.displays.first(where: { $0.displayID == id }) else {
            throw NSError(domain: "DumpApp", code: 20, userInfo: [NSLocalizedDescriptionKey: "Display not found."])
        }
        let scale = screen.backingScaleFactor
        let fps = max(5, Prefs.recordFPS)
        let src = CGRect(x: rect.minX, y: screen.frame.height - rect.maxY, width: rect.width, height: rect.height).integral
        let width = max(2, Int(src.width * scale) & ~1)     // H.264 wants even sizes
        let height = max(2, Int(src.height * scale) & ~1)

        let config = SCStreamConfiguration()
        config.sourceRect = src
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.showsCursor = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 8
        config.capturesAudio = Prefs.recordSystemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        var mic = false
        if #available(macOS 15.0, *), Prefs.recordMicrophone {
            config.captureMicrophone = true
            mic = true
        }

        try Storage.ensureFolder()
        let url = Storage.newRecordingURL(ext: "mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(2_000_000, width * height * fps / 5),
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ])
        video.expectsMediaDataInRealTime = true
        writer.add(video)

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000,
        ]
        var audio: AVAssetWriterInput?
        if config.capturesAudio {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            a.expectsMediaDataInRealTime = true
            writer.add(a)
            audio = a
        }
        var micIn: AVAssetWriterInput?
        if mic {
            let m = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000,
            ])
            m.expectsMediaDataInRealTime = true
            writer.add(m)
            micIn = m
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if audio != nil { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        if mic, #available(macOS 15.0, *) { try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }

        queue.sync {
            self.writer = writer
            self.videoInput = video
            self.audioInput = audio
            self.micInput = micIn
            self.sessionStarted = false
            self.outputURL = url
        }
        self.stream = stream
        try await stream.startCapture()
        isRecording = true
        startDate = Date()
        let chrome = RecordingChrome(screen: screen, rect: rect, showClicks: Prefs.recordShowClicks)
        chrome.show()
        self.chrome = chrome
    }

    /// Stops and returns the finished file (MP4 or GIF), or nil if nothing was recorded.
    @MainActor
    func stop() async -> URL? {
        guard isRecording, let stream else { return nil }
        isRecording = false
        startDate = nil
        chrome?.close()
        chrome = nil
        try? await stream.stopCapture()
        self.stream = nil

        let url: URL? = await withCheckedContinuation { cont in
            queue.async {
                guard let writer = self.writer else { cont.resume(returning: nil); return }
                let url = self.outputURL
                let started = self.sessionStarted
                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()
                self.micInput?.markAsFinished()
                self.writer = nil; self.videoInput = nil; self.audioInput = nil; self.micInput = nil
                if started {
                    writer.finishWriting { cont.resume(returning: writer.status == .completed ? url : nil) }
                } else {
                    writer.cancelWriting()
                    cont.resume(returning: nil)
                }
            }
        }
        guard let url else { return nil }
        guard Prefs.recordFormat == .gif else { return url }
        do {
            let gif = try await GIFExporter.export(url, fps: Prefs.gifFPS)
            try? FileManager.default.removeItem(at: url)
            return gif
        } catch {
            return url
        }
    }

    // MARK: SCStreamOutput (on `queue`)

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sb.isValid, let writer else { return }
        if type == .screen {
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int,
                  SCFrameStatus(rawValue: raw) == .complete else { return }
            if !sessionStarted {
                writer.startWriting()
                writer.startSession(atSourceTime: sb.presentationTimeStamp)
                sessionStarted = true
            }
            if videoInput?.isReadyForMoreMediaData == true { videoInput?.append(sb) }
        } else if type == .audio {
            if sessionStarted, audioInput?.isReadyForMoreMediaData == true { audioInput?.append(sb) }
        } else if sessionStarted, micInput?.isReadyForMoreMediaData == true {
            micInput?.append(sb)    // .microphone (macOS 15+)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard self.isRecording else { return }
            let url = await self.stop()
            AppDelegate.shared?.recordingFinished(url, error: error)
        }
    }
}

/// Video → GIF, shared by the recorder, the video Studio and the GIF editor.
enum GIFExporter {
    /// Frames sampled from `asset` at `fps`. `maxWidth` 0 keeps the original size.
    static func frames(from asset: AVAsset, videoComposition: AVVideoComposition? = nil, fps: Int, maxWidth: CGFloat) async throws -> [CGImage] {
        let duration = try await asset.load(.duration).seconds
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.videoComposition = videoComposition
        if maxWidth > 0 { gen.maximumSize = CGSize(width: maxWidth, height: maxWidth * 4) }
        let tol = CMTime(value: 1, timescale: 120)
        gen.requestedTimeToleranceBefore = tol
        gen.requestedTimeToleranceAfter = tol
        let count = max(1, Int(duration * Double(fps)))
        var frames: [CGImage] = []
        frames.reserveCapacity(count)
        for i in 0..<count {
            let t = CMTime(seconds: min(Double(i) / Double(fps), max(0, duration - 0.001)), preferredTimescale: 600)
            let (img, _) = try await gen.image(at: t)
            frames.append(img)
        }
        return frames
    }

    /// Writes an animated GIF. `loopCount` 0 loops forever.
    static func write(_ frames: [CGImage], delays: [Double], loopCount: Int = 0, to url: URL) throws {
        guard !frames.isEmpty,
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else {
            throw NSError(domain: "DumpApp", code: 21, userInfo: [NSLocalizedDescriptionKey: "Could not create GIF."])
        }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: loopCount]] as CFDictionary)
        for (i, img) in frames.enumerated() {
            let d = i < delays.count ? delays[i] : 0.1
            let props = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: d, kCGImagePropertyGIFUnclampedDelayTime: d]] as CFDictionary
            CGImageDestinationAddImage(dest, img, props)
        }
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "DumpApp", code: 22, userInfo: [NSLocalizedDescriptionKey: "Could not write GIF."])
        }
    }

    /// Asset → GIF file.
    static func export(_ asset: AVAsset, videoComposition: AVVideoComposition? = nil, fps: Int, maxWidth: CGFloat,
                       loopCount: Int = 0, to url: URL) async throws {
        let frames = try await frames(from: asset, videoComposition: videoComposition, fps: fps, maxWidth: maxWidth)
        try write(frames, delays: Array(repeating: 1.0 / Double(fps), count: frames.count), loopCount: loopCount, to: url)
    }

    /// Recording MP4 → GIF next to it.
    static func export(_ video: URL, fps: Int, maxWidth: CGFloat = 960) async throws -> URL {
        let out = video.deletingPathExtension().appendingPathExtension("gif")
        try await export(AVURLAsset(url: video), fps: fps, maxWidth: maxWidth, to: out)
        return out
    }
}

/// Neon frame around the recorded region (outside it, so it is not recorded) and click ripples inside it.
@MainActor
final class RecordingChrome {
    private let frameWindow: NSWindow
    private let rippleWindow: NSWindow
    private let rippleView = RippleView()
    private var monitor: Any?

    init(screen: NSScreen, rect: NSRect, showClicks: Bool) {
        let global = rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        frameWindow = Self.overlay(global.insetBy(dx: -5, dy: -5))
        frameWindow.contentView = FrameView()
        rippleWindow = Self.overlay(global)
        rippleWindow.contentView = rippleView
        if showClicks {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let p = NSEvent.mouseLocation
                    guard self.rippleWindow.frame.contains(p) else { return }
                    self.rippleView.ripple(at: NSPoint(x: p.x - self.rippleWindow.frame.minX, y: p.y - self.rippleWindow.frame.minY),
                                           right: event.type == .rightMouseDown)
                }
            }
        }
    }

    private static func overlay(_ frame: NSRect) -> NSWindow {
        let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.ignoresMouseEvents = true
        w.hasShadow = false
        w.level = .statusBar
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return w
    }

    func show() {
        frameWindow.orderFrontRegardless()
        rippleWindow.orderFrontRegardless()
    }

    func close() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        frameWindow.orderOut(nil)
        rippleWindow.orderOut(nil)
    }

    private final class FrameView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 4, yRadius: 4)
            path.lineWidth = 2
            path.setLineDash([8, 5], count: 2, phase: 0)
            Neon.pink.setStroke()
            path.stroke()
        }
    }

    private final class RippleView: NSView {
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func ripple(at p: NSPoint, right: Bool) {
            guard let layer else { return }
            let r: CGFloat = 22
            let shape = CAShapeLayer()
            shape.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), transform: nil)
            shape.position = p
            shape.fillColor = (right ? Neon.cyan : Neon.yellow).withAlphaComponent(0.35).cgColor
            shape.strokeColor = (right ? Neon.cyan : Neon.yellow).cgColor
            shape.lineWidth = 2
            layer.addSublayer(shape)
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.3
            scale.toValue = 1.4
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = 0.5
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            shape.opacity = 0
            shape.add(group, forKey: "ripple")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { shape.removeFromSuperlayer() }
        }
    }
}
