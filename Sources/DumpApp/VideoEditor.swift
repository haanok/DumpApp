import AppKit
import AVFoundation
import AVKit

/// A kept part of the source video, in source seconds.
struct VideoSegment {
    var start: Double
    var end: Double
    var duration: Double { end - start }
    func contains(_ t: Double) -> Bool { t >= start && t <= end }
}

/// A "blow up": between `start` and `end` (source seconds) the video zooms into `rect`.
/// `rect` is normalized (0…1, top-left origin) and square in normalized units, which keeps the
/// video's aspect ratio. Zoom level = 1 / rect.width.
struct ZoomRegion {
    var start: Double
    var end: Double
    var rect: CGRect
    var level: Double { 1 / Double(max(rect.width, 0.01)) }
}

/// Cinematic camera move for one zoom, as normalized visible rects over time.
///
/// - Push in on a smootherstep curve (no jerk at either end), up to 0.9 s.
/// - Scale moves in log space, so the zoom feels like constant speed rather than accelerating.
/// - The camera travels straight toward the subject: the visible rect is anchored so the
///   target's center slides into the middle in step with the zoom.
/// - While held, a slow extra push (8%) keeps the shot alive; then it eases back out.
enum ZoomMotion {
    static let maxRamp = 0.9
    static let drift = 1.08

    /// smootherstep: zero velocity and acceleration at both ends.
    static func ease(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x * x * x * (x * (x * 6 - 15) + 10)
    }

    /// Visible rect when zoomed by `k` toward `target` (k = 1: whole frame; k = target level: target).
    static func rect(level k: Double, toward target: CGRect) -> CGRect {
        let full = 1.0
        let goal = Double(target.width)
        let w = 1 / k
        // Anchored travel: how far along the way from full frame to the target this width is.
        let f = goal < full ? min(max((full - w) / (full - goal), 0), 1) : 0   // past the target: stay centered on it
        let cx = 0.5 + (Double(target.midX) - 0.5) * f
        let cy = 0.5 + (Double(target.midY) - 0.5) * f
        var x = cx - w / 2, y = cy - w / 2
        x = min(max(x, 0), 1 - w)
        y = min(max(y, 0), 1 - w)
        return CGRect(x: x, y: y, width: w, height: w)
    }

    static func keyframes(start: Double, end: Double, target: CGRect, fps: Double) -> [(time: Double, rect: CGRect)] {
        let len = end - start
        guard len > 0.05 else { return [] }
        let ramp = min(maxRamp, len * 0.3)
        let level = 1 / max(Double(target.width), 0.01)
        let peak = min(level * drift, 12)
        let logLevel = log(level), logPeak = log(peak)
        var keys: [(Double, CGRect)] = []
        let rampSteps = max(6, Int((ramp * fps).rounded()))

        // In: 1 → level, eased, in log space.
        for i in 0...rampSteps {
            let u = Double(i) / Double(rampSteps)
            keys.append((start + ramp * u, rect(level: exp(logLevel * ease(u)), toward: target)))
        }
        // Hold: slow constant-speed drift level → peak.
        let holdStart = start + ramp, holdEnd = end - ramp
        if holdEnd > holdStart + 0.01 {
            let steps = max(2, Int(((holdEnd - holdStart) * 10).rounded()))
            for i in 1...steps {
                let u = Double(i) / Double(steps)
                keys.append((holdStart + (holdEnd - holdStart) * u, rect(level: exp(logLevel + (logPeak - logLevel) * u), toward: target)))
            }
        }
        // Out: peak → 1, eased.
        let outFrom = holdEnd > holdStart + 0.01 ? logPeak : logLevel
        for i in 1...rampSteps {
            let u = Double(i) / Double(rampSteps)
            keys.append((holdEnd + ramp * u, rect(level: exp(outFrom * (1 - ease(u))), toward: target)))
        }
        return keys
    }
}

/// Non-destructive video edit: which parts to keep, playback speed, audio on/off, zooms.
struct VideoEdit {
    var segments: [VideoSegment]
    var speed: Double = 1
    var muted = false
    var zooms: [ZoomRegion] = []

    /// Zooms mapped to edited time; a zoom that spans a cut becomes several pieces.
    var outputZooms: [(start: Double, end: Double, rect: CGRect)] {
        var out: [(start: Double, end: Double, rect: CGRect)] = []
        for z in zooms {
            for s in segments {
                let a = max(z.start, s.start), b = min(z.end, s.end)
                guard b - a > 0.05, let oa = outputTime(forSource: a), let ob = outputTime(forSource: b) else { continue }
                out.append((oa, ob, z.rect))
            }
        }
        return out.sorted { $0.start < $1.start }
    }

    /// Length of the edited video, in seconds.
    var outputDuration: Double { segments.reduce(0) { $0 + $1.duration } / speed }

    /// Source time → edited time (nil if `t` was cut out).
    func outputTime(forSource t: Double) -> Double? {
        var acc = 0.0
        for s in segments {
            if s.contains(t) { return (acc + t - s.start) / speed }
            acc += s.duration
        }
        return nil
    }

    /// Edited time → source time.
    func sourceTime(forOutput o: Double) -> Double {
        var remaining = max(0, o * speed)
        for s in segments {
            if remaining <= s.duration { return s.start + remaining }
            remaining -= s.duration
        }
        return segments.last?.end ?? 0
    }

    /// First kept moment at or after `t`.
    func nearestKept(_ t: Double) -> Double {
        if segments.contains(where: { $0.contains(t) }) { return t }
        return segments.first(where: { $0.start > t })?.start ?? segments.last?.end ?? 0
    }
}

// MARK: - Window

/// "Studio": preview player above a thumbnail timeline. Split, delete and trim parts,
/// change speed, mute, then export to MP4 or GIF (or continue frame by frame in the GIF editor).
@MainActor
final class VideoEditorWindowController: NSWindowController, NSWindowDelegate, NSPopoverDelegate {
    var onClose: ((NSWindowController) -> Void)?

    private let sourceURL: URL
    private let asset: AVURLAsset
    private var duration = 0.0
    private var videoTrack: AVAssetTrack?
    private var audioTracks: [AVAssetTrack] = []
    private var transform = CGAffineTransform.identity
    private var frameStep = 1.0 / 30

    private var edit = VideoEdit(segments: [])
    private var undoStack: [VideoEdit] = []
    private var redoStack: [VideoEdit] = []
    private var selected: Int?
    private var playhead = 0.0   // source seconds
    private var composition: AVMutableComposition?
    private var videoComposition: AVMutableVideoComposition?
    private var renderSize = CGSize(width: 1920, height: 1080)
    private var frameDuration = CMTime(value: 1, timescale: 30)
    private var selectedZoom: Int? { didSet { zoomSelectionChanged(from: oldValue) } }
    private let zoomOverlay = ZoomOverlayView()
    private let zoomBar = FloatingPill(orientation: .horizontal)

    private let player = AVPlayer()
    private let playerView = AVPlayerView()
    private let timeline = TimelineView()
    private let timeLabel = NSTextField(labelWithString: "0:00.0 / 0:00.0")
    private var playButton: ToolButton!
    private var muteButton: ToolButton!
    private var speedButtons: [PillButton] = []
    private var timeObserver: Any?
    private var gifPopover: NSPopover?

    static func open(_ url: URL) -> VideoEditorWindowController {
        let c = VideoEditorWindowController(url: url)
        c.present()
        return c
    }

    private init(url: URL) {
        sourceURL = url
        asset = AVURLAsset(url: url)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 900, height: 600)
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = url.lastPathComponent
        window.backgroundColor = Neon.bgBottom
        super.init(window: window)
        window.delegate = self
        buildLayout()
        Task { await load() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func present() {
        window?.center()
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(timeline)
    }

    // MARK: Layout

    private func buildLayout() {
        guard let content = window?.contentView else { return }
        let backdrop = BackdropFill()

        playerView.player = player
        playerView.controlsStyle = .none
        playerView.videoGravity = .resizeAspect
        playerView.wantsLayer = true
        playerView.layer?.cornerRadius = 10
        playerView.layer?.masksToBounds = true
        playerView.layer?.backgroundColor = NSColor.black.cgColor

        func tool(_ symbol: String, _ tip: String, _ sel: Selector) -> ToolButton {
            let b = ToolButton(symbol: symbol, tip: tip, target: self, action: sel)
            b.accent = Neon.cyan
            return b
        }
        playButton = tool("play.fill", "Play / pause (Space)", #selector(togglePlay))
        muteButton = tool("speaker.wave.2.fill", "Mute audio", #selector(toggleMute))
        timeLabel.font = Neon.mono(12, .medium)
        timeLabel.textColor = Neon.text

        let speeds: [(String, Double)] = [("0.5×", 0.5), ("1×", 1), ("1.5×", 1.5), ("2×", 2)]
        speedButtons = speeds.map { label, value in
            let b = PillButton(label, accent: Neon.cyan, primary: false, target: self, action: #selector(speedClicked(_:)))
            b.tag = Int(value * 100)
            b.isOn = value == 1
            return b
        }

        let dock = FloatingPill(orientation: .horizontal, views: [
            playButton, timeLabel,
            FloatingPill.divider(vertical: true),
            tool("scissors", "Split at playhead (S)", #selector(split)),
            tool("trash", "Delete selected part (⌫)", #selector(deleteSegment)),
            tool("arrow.right.to.line", "Trim start to playhead (I)", #selector(trimStart)),
            tool("arrow.left.to.line", "Trim end to playhead (O)", #selector(trimEnd)),
            FloatingPill.divider(vertical: true),
            tool("plus.magnifyingglass", "Add zoom at playhead (Z)", #selector(addZoom)),
            FloatingPill.divider(vertical: true),
        ] + speedButtons + [
            muteButton,
            FloatingPill.divider(vertical: true),
            tool("arrow.uturn.backward", "Undo (⌘Z)", #selector(undo)),
            tool("arrow.uturn.forward", "Redo (⇧⌘Z)", #selector(redo)),
        ])
        dock.stack.spacing = 4
        dock.stack.setCustomSpacing(12, after: timeLabel)

        let actions = FloatingPill(orientation: .vertical, views: [
            tool("square.and.arrow.down", "Export MP4 (⌘S)", #selector(exportMP4)),
            tool("photo.stack", "Export GIF…", #selector(showGIFExport(_:))),
            tool("film.stack", "Edit frames in the GIF editor", #selector(editAsGIF)),
            FloatingPill.divider(vertical: false),
            tool("folder", "Show original in Finder", #selector(reveal)),
            tool("keyboard", "Keyboard shortcuts (?)", #selector(showShortcuts)),
        ])
        actions.radius = 20

        // Zoom options, shown while a zoom is selected.
        zoomBar.stack.addArrangedSubview(FloatingPill.label("Zoom"))
        for level in [1.5, 2.0, 3.0, 4.0] {
            let b = PillButton(level == 1.5 ? "1.5×" : "\(Int(level))×", accent: Neon.yellow, primary: false, target: self, action: #selector(zoomLevelClicked(_:)))
            b.tag = Int(level * 10)
            zoomBar.stack.addArrangedSubview(b)
        }
        zoomBar.stack.addArrangedSubview(FloatingPill.divider(vertical: true))
        let delZoom = ToolButton(symbol: "trash", tip: "Delete zoom (⌫)", target: self, action: #selector(deleteZoom))
        delZoom.side = 30
        zoomBar.stack.addArrangedSubview(delZoom)
        zoomBar.stack.addArrangedSubview(FloatingPill.label("Drag the box on the video to aim"))
        zoomBar.stack.spacing = 6
        zoomBar.isHidden = true

        let strip = FloatingPill(orientation: .horizontal, views: [timeline])
        strip.radius = 16
        strip.stack.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)

        for v in [backdrop, playerView, zoomOverlay, dock, actions, strip, zoomBar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        timeline.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: content.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            dock.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            dock.centerXAnchor.constraint(equalTo: content.centerXAnchor),

            actions.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            actions.centerYAnchor.constraint(equalTo: playerView.centerYAnchor),

            strip.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            strip.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            strip.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            strip.heightAnchor.constraint(equalToConstant: 142),

            zoomBar.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            zoomBar.bottomAnchor.constraint(equalTo: strip.topAnchor, constant: -10),
            zoomBar.heightAnchor.constraint(equalToConstant: 40),

            zoomOverlay.topAnchor.constraint(equalTo: playerView.topAnchor),
            zoomOverlay.bottomAnchor.constraint(equalTo: playerView.bottomAnchor),
            zoomOverlay.leadingAnchor.constraint(equalTo: playerView.leadingAnchor),
            zoomOverlay.trailingAnchor.constraint(equalTo: playerView.trailingAnchor),

            playerView.topAnchor.constraint(equalTo: dock.bottomAnchor, constant: 18),
            playerView.bottomAnchor.constraint(equalTo: strip.topAnchor, constant: -18),
            playerView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 70),
            playerView.trailingAnchor.constraint(equalTo: actions.leadingAnchor, constant: -20),
        ])

        timeline.onSeek = { [weak self] t in self?.seek(toSource: t) }
        timeline.onSelect = { [weak self] i in
            self?.selected = i
            self?.selectedZoom = nil
            self?.syncTimeline()
        }
        timeline.onSelectZoom = { [weak self] i in
            self?.selected = nil
            self?.selectedZoom = i
            self?.syncTimeline()
        }
        timeline.onZoomBegan = { [weak self] in self?.pushUndo() }
        timeline.onZoomChange = { [weak self] i, start, end in
            guard let self, i < self.edit.zooms.count else { return }
            self.edit.zooms[i].start = start
            self.edit.zooms[i].end = end
            self.syncTimeline()
        }
        timeline.onZoomEnded = { [weak self] in self?.rebuild() }
        zoomOverlay.onBegan = { [weak self] in self?.pushUndo() }
        zoomOverlay.onChange = { [weak self] rect in
            guard let self, let i = self.selectedZoom, i < self.edit.zooms.count else { return }
            self.edit.zooms[i].rect = rect
            self.updateZoomBar()
        }
        zoomOverlay.onEnded = { [weak self] in self?.rebuild() }
        timeline.onTrimBegan = { [weak self] in self?.pushUndo() }
        timeline.onTrim = { [weak self] i, seg in
            guard let self, i < self.edit.segments.count else { return }
            self.edit.segments[i] = seg
            self.syncTimeline()
            self.updateTime()
        }
        timeline.onTrimEnded = { [weak self] in self?.rebuild() }
        timeline.onKey = { [weak self] event in self?.handleKey(event) ?? false }
    }

    // MARK: Loading

    private func load() async {
        do {
            duration = try await asset.load(.duration).seconds
            videoTrack = try await asset.loadTracks(withMediaType: .video).first
            audioTracks = try await asset.loadTracks(withMediaType: .audio)
            if let v = videoTrack {
                let (t, fps, size) = try await v.load(.preferredTransform, .nominalFrameRate, .naturalSize)
                transform = t
                if fps > 0 {
                    frameStep = 1 / Double(fps)
                    frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, fps.rounded())))
                }
                let r = CGRect(origin: .zero, size: size).applying(t)
                renderSize = CGSize(width: abs(r.width), height: abs(r.height))
            }
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        guard videoTrack != nil, duration > 0 else {
            HUD.show("This file has no video", symbol: "exclamationmark.triangle.fill", in: window)
            return
        }
        edit = VideoEdit(segments: [VideoSegment(start: 0, end: duration)])
        muteButton.isEnabled = !audioTracks.isEmpty
        timeline.duration = duration
        zoomOverlay.videoSize = renderSize
        syncTimeline()
        rebuild()
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.player.rate != 0 else { return }
                self.playhead = self.edit.sourceTime(forOutput: time.seconds)
                self.timeline.playhead = self.playhead
                self.updateTime()
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(playedToEnd), name: AVPlayerItem.didPlayToEndTimeNotification, object: nil)
        await loadThumbnails()
    }

    private func loadThumbnails() async {
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 320, height: 200)
        let count = 24
        var thumbs: [CGImage] = []
        for i in 0..<count {
            let t = CMTime(seconds: duration * (Double(i) + 0.5) / Double(count), preferredTimescale: 600)
            if let (img, _) = try? await gen.image(at: t) { thumbs.append(img) }
        }
        timeline.thumbnails = thumbs
    }

    // MARK: Composition

    private func cm(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }

    /// Edited composition: the kept parts back to back, scaled by speed, with or without audio.
    static func makeComposition(video: AVAssetTrack, audio: [AVAssetTrack], transform: CGAffineTransform,
                                edit: VideoEdit) -> AVMutableComposition? {
        func cm(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }
        let comp = AVMutableComposition()
        guard let v = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        v.preferredTransform = transform
        var audios: [(AVMutableCompositionTrack, AVAssetTrack)] = []
        if !edit.muted {
            for a in audio {
                if let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) { audios.append((ca, a)) }
            }
        }
        var cursor = CMTime.zero
        for s in edit.segments {
            let range = CMTimeRange(start: cm(s.start), end: cm(s.end))
            try? v.insertTimeRange(range, of: video, at: cursor)
            for (ca, a) in audios { try? ca.insertTimeRange(range, of: a, at: cursor) }   // audio may be shorter
            cursor = cursor + range.duration
        }
        if edit.speed != 1, cursor > .zero {
            comp.scaleTimeRange(CMTimeRange(start: .zero, duration: cursor),
                                toDuration: CMTimeMultiplyByFloat64(cursor, multiplier: 1 / edit.speed))
        }
        return comp
    }

    /// Zoom animation: per-frame keyframes from `ZoomMotion`, joined by short linear ramps.
    static func makeVideoComposition(for comp: AVComposition, edit: VideoEdit, renderSize: CGSize,
                                     transform: CGAffineTransform, frameDuration: CMTime) -> AVMutableVideoComposition? {
        let pieces = edit.outputZooms
        guard !pieces.isEmpty, let track = comp.tracks(withMediaType: .video).first else { return nil }
        func cm(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 6000) }
        /// Normalized visible rect → transform that fills the frame with it.
        func fill(_ r: CGRect) -> CGAffineTransform {
            let k = 1 / max(r.width, 0.01)
            return transform.concatenating(CGAffineTransform(a: k, b: 0, c: 0, d: k,
                                                             tx: -r.minX * renderSize.width * k, ty: -r.minY * renderSize.height * k))
        }
        let fps = max(1, 1 / max(frameDuration.seconds, 1.0 / 120))
        let total = comp.duration.seconds
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(transform, at: .zero)
        for p in pieces {
            let keys = ZoomMotion.keyframes(start: p.start, end: min(p.end, total), target: p.rect, fps: fps)
            for (a, b) in zip(keys, keys.dropFirst()) where b.time > a.time {
                layer.setTransformRamp(fromStart: fill(a.rect), toEnd: fill(b.rect),
                                       timeRange: CMTimeRange(start: cm(a.time), end: cm(b.time)))
            }
            layer.setTransform(transform, at: cm(min(p.end, total)))
        }
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: comp.duration)
        instruction.layerInstructions = [layer]
        let vc = AVMutableVideoComposition()
        vc.renderSize = renderSize
        vc.frameDuration = frameDuration
        vc.instructions = [instruction]
        return vc
    }

    /// Builds the edited composition and loads it into the player.
    private func rebuild() {
        guard let videoTrack,
              let comp = Self.makeComposition(video: videoTrack, audio: audioTracks, transform: transform, edit: edit) else { return }
        composition = comp
        videoComposition = Self.makeVideoComposition(for: comp, edit: edit, renderSize: renderSize, transform: transform, frameDuration: frameDuration)
        let wasPlaying = player.rate != 0
        let item = AVPlayerItem(asset: comp)
        item.audioTimePitchAlgorithm = .spectral
        // While a zoom's rectangle is being edited, preview the full frame so the whole picture is visible.
        if selectedZoom == nil { item.videoComposition = videoComposition }
        player.replaceCurrentItem(with: item)
        seek(toSource: playhead)
        if wasPlaying { player.play() }
        updateTime()
    }

    // MARK: Playback

    private func seek(toSource t: Double) {
        playhead = edit.nearestKept(min(max(t, 0), duration))
        timeline.playhead = playhead
        let out = edit.outputTime(forSource: playhead) ?? 0
        player.seek(to: cm(out), toleranceBefore: .zero, toleranceAfter: .zero)
        updateTime()
    }

    @objc private func togglePlay() {
        if player.rate != 0 {
            player.pause()
        } else {
            if selectedZoom != nil { selectedZoom = nil; syncTimeline() }   // play with zooms applied
            if let out = edit.outputTime(forSource: playhead), out >= edit.outputDuration - 0.05 { seek(toSource: 0) }
            player.play()
        }
        updatePlayButton()
    }

    @objc private func playedToEnd(_ note: Notification) {
        guard (note.object as? AVPlayerItem) === player.currentItem else { return }
        updatePlayButton()
    }

    private func updatePlayButton() {
        playButton.setSymbol(player.rate != 0 ? "pause.fill" : "play.fill")
    }

    private func updateTime() {
        func fmt(_ s: Double) -> String { String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60)) }
        let out = edit.outputTime(forSource: playhead) ?? 0
        timeLabel.stringValue = "\(fmt(out)) / \(fmt(edit.outputDuration))"
    }

    // MARK: Editing

    private func pushUndo() {
        undoStack.append(edit)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func apply(_ change: (inout VideoEdit) -> Void) {
        pushUndo()
        change(&edit)
        syncTimeline()
        rebuild()
    }

    private func syncTimeline() {
        timeline.segments = edit.segments
        if let s = selected, s >= edit.segments.count { selected = nil }
        timeline.selected = selected
        if let z = selectedZoom, z >= edit.zooms.count { selectedZoom = nil }
        timeline.zooms = edit.zooms
        timeline.selectedZoom = selectedZoom
        zoomOverlay.rect = selectedZoom.map { edit.zooms[$0].rect }
    }

    // MARK: Zoom

    @objc private func addZoom() {
        let length = min(2.5, duration)
        var start = min(playhead, max(0, duration - length))
        var end = start + length
        // Fit into the free space around the playhead without overlapping other zooms.
        for z in edit.zooms {
            if z.start <= playhead && playhead < z.end { NSSound.beep(); HUD.show("There is already a zoom here", symbol: "plus.magnifyingglass", in: window); return }
            if z.start >= playhead { end = min(end, z.start) }
            if z.end <= playhead { start = max(start, z.end) }
        }
        guard end - start >= 0.3 else { NSSound.beep(); return }
        player.pause()
        updatePlayButton()
        let side: CGFloat = 0.5
        apply { $0.zooms.append(ZoomRegion(start: start, end: end, rect: CGRect(x: 0.25, y: 0.25, width: side, height: side))) }
        edit.zooms.sort { $0.start < $1.start }
        selected = nil
        selectedZoom = edit.zooms.firstIndex { $0.start == start }
        syncTimeline()
    }

    @objc private func deleteZoom() {
        guard let i = selectedZoom else { return }
        selectedZoom = nil
        apply { $0.zooms.remove(at: i) }
    }

    @objc private func zoomLevelClicked(_ sender: PillButton) {
        guard let i = selectedZoom else { return }
        let side = CGFloat(10.0 / Double(sender.tag))
        let old = edit.zooms[i].rect
        var r = CGRect(x: old.midX - side / 2, y: old.midY - side / 2, width: side, height: side)
        r.origin.x = min(max(r.minX, 0), 1 - side)
        r.origin.y = min(max(r.minY, 0), 1 - side)
        apply { $0.zooms[i].rect = r }
        updateZoomBar()
    }

    private func zoomSelectionChanged(from old: Int?) {
        guard old != selectedZoom else { return }
        if selectedZoom != nil { player.pause(); updatePlayButton() }
        zoomBar.isHidden = selectedZoom == nil
        updateZoomBar()
        rebuild()   // switches the preview between full frame (editing) and zoomed
    }

    private func updateZoomBar() {
        guard let i = selectedZoom, i < edit.zooms.count else { return }
        let level = Int((edit.zooms[i].level * 10).rounded())
        for case let b as PillButton in zoomBar.stack.arrangedSubviews { b.isOn = abs(b.tag - level) <= 1 }
        zoomOverlay.rect = edit.zooms[i].rect
    }

    private var currentIndex: Int? {
        selected ?? edit.segments.firstIndex { $0.contains(playhead) }
    }

    @objc private func split() {
        guard let i = edit.segments.firstIndex(where: { $0.contains(playhead) }) else { NSSound.beep(); return }
        let s = edit.segments[i]
        guard playhead - s.start > 0.05, s.end - playhead > 0.05 else { NSSound.beep(); return }
        apply { e in
            e.segments[i] = VideoSegment(start: s.start, end: playhead)
            e.segments.insert(VideoSegment(start: playhead, end: s.end), at: i + 1)
        }
        selected = i + 1
        syncTimeline()
    }

    @objc private func deleteSegment() {
        guard let i = selected ?? edit.segments.firstIndex(where: { $0.contains(playhead) }), edit.segments.count > 1 else {
            NSSound.beep()
            HUD.show("Split first, then delete a part", symbol: "scissors", in: window)
            return
        }
        apply { $0.segments.remove(at: i) }
        selected = nil
        syncTimeline()
        seek(toSource: playhead)
    }

    @objc private func trimStart() {
        guard let i = currentIndex, playhead < edit.segments[i].end - 0.05 else { NSSound.beep(); return }
        let lower = i > 0 ? edit.segments[i - 1].end : 0
        apply { $0.segments[i].start = max(lower, playhead) }
    }

    @objc private func trimEnd() {
        guard let i = currentIndex, playhead > edit.segments[i].start + 0.05 else { NSSound.beep(); return }
        let upper = i + 1 < edit.segments.count ? edit.segments[i + 1].start : duration
        apply { $0.segments[i].end = min(upper, playhead) }
    }

    @objc private func speedClicked(_ sender: PillButton) {
        let value = Double(sender.tag) / 100
        apply { $0.speed = value }
        speedButtons.forEach { $0.isOn = $0.tag == sender.tag }
    }

    @objc private func toggleMute() {
        apply { $0.muted.toggle() }
        muteButton.setSymbol(edit.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        muteButton.isOn = edit.muted
    }

    @objc private func undo() {
        guard let prev = undoStack.popLast() else { NSSound.beep(); return }
        redoStack.append(edit)
        edit = prev
        afterHistory()
    }

    @objc private func redo() {
        guard let next = redoStack.popLast() else { NSSound.beep(); return }
        undoStack.append(edit)
        edit = next
        afterHistory()
    }

    private func afterHistory() {
        speedButtons.forEach { $0.isOn = Double($0.tag) / 100 == edit.speed }
        muteButton.isOn = edit.muted
        muteButton.setSymbol(edit.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        syncTimeline()
        rebuild()
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (mods, key) {
        case ([.command], "z"): undo()
        case ([.command, .shift], "z"): redo()
        case ([.command], "s"): exportMP4()
        case ([.command], "w"): window?.performClose(nil)
        case ([], " "): togglePlay()
        case ([], "s"): split()
        case ([], "i"): trimStart()
        case ([], "o"): trimEnd()
        case ([], "m"): toggleMute()
        case ([], "z"): addZoom()
        case ([], "?"), ([.shift], "?"), ([.shift], "/"): showShortcuts()
        default:
            switch event.keyCode {
            case 51, 117: selectedZoom != nil ? deleteZoom() : deleteSegment()
            case 123: player.pause(); updatePlayButton(); seek(toSource: playhead - (event.modifierFlags.contains(.shift) ? 1 : frameStep))
            case 124: player.pause(); updatePlayButton(); seek(toSource: playhead + (event.modifierFlags.contains(.shift) ? 1 : frameStep))
            case 53: if !ShortcutSheet.dismiss() { selected = nil; selectedZoom = nil; syncTimeline() }
            default: return false
            }
        }
        return true
    }

    // MARK: Export

    @objc private func exportMP4() {
        guard let comp = composition else { return }
        let url = Storage.sibling(of: sourceURL, suffix: " (edited)", ext: "mp4")
        HUD.show("Exporting MP4…", symbol: "film", in: window)
        Task {
            do {
                try await Self.exportVideo(comp, videoComposition: videoComposition, to: url)
                HUD.show("Saved \(url.lastPathComponent)", symbol: "checkmark.circle.fill", in: window)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    static func exportVideo(_ asset: AVAsset, videoComposition: AVVideoComposition? = nil, to url: URL) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw NSError(domain: "DumpApp", code: 30, userInfo: [NSLocalizedDescriptionKey: "Could not start the export."])
        }
        session.videoComposition = videoComposition
        if #available(macOS 15.0, *) {
            try await session.export(to: url, as: .mp4)
        } else {
            session.outputURL = url
            session.outputFileType = .mp4
            await session.export()
            if let error = session.error { throw error }
        }
    }

    @objc private func showGIFExport(_ sender: NSView) {
        let vc = GIFExportController { [weak self] fps, width, loop in
            self?.gifPopover?.close()
            self?.exportGIF(fps: fps, maxWidth: width, loopCount: loop)
        }
        let pop = NSPopover()
        pop.contentViewController = vc
        pop.behavior = .transient
        pop.appearance = NSAppearance(named: .darkAqua)
        gifPopover = pop
        pop.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minX)
    }

    private func exportGIF(fps: Int, maxWidth: CGFloat, loopCount: Int) {
        guard let comp = composition else { return }
        let url = Storage.sibling(of: sourceURL, suffix: " (edited)", ext: "gif")
        HUD.show("Exporting GIF…", symbol: "photo.stack", in: window)
        Task {
            do {
                try await GIFExporter.export(comp, videoComposition: videoComposition, fps: fps, maxWidth: maxWidth, loopCount: loopCount, to: url)
                HUD.show("Saved \(url.lastPathComponent)", symbol: "checkmark.circle.fill", in: window)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    @objc private func editAsGIF() {
        guard let comp = composition else { return }
        player.pause()
        updatePlayButton()
        HUD.show("Preparing frames…", symbol: "film.stack", in: window)
        let fps = Prefs.gifFPS
        let url = Storage.sibling(of: sourceURL, suffix: "", ext: "gif")
        Task {
            do {
                let frames = try await GIFExporter.frames(from: comp, videoComposition: videoComposition, fps: fps, maxWidth: 960)
                let doc = GIFDoc(frames: frames, delays: Array(repeating: 1 / Double(fps), count: frames.count))
                AppDelegate.shared?.openGIFEditor(doc: doc, url: url)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    @objc private func reveal() { NSWorkspace.shared.activateFileViewerSelecting([sourceURL]) }

    @objc private func showShortcuts() { ShortcutSheet.toggle(.studio, in: window) }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        NotificationCenter.default.removeObserver(self)
        onClose?(self)
    }
}

/// Neon backdrop behind the media editors.
final class BackdropFill: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { Neon.drawBackdrop(in: bounds) }
}

// MARK: - GIF export options

final class GIFExportController: NSViewController {
    private let onExport: (Int, CGFloat, Int) -> Void
    private let fps = NSPopUpButton()
    private let width = NSPopUpButton()
    private let loop = NSPopUpButton()
    private static let fpsValues = [5, 10, 15, 20, 30]
    private static let widthValues: [CGFloat] = [0, 1280, 960, 800, 640, 480]

    init(onExport: @escaping (Int, CGFloat, Int) -> Void) {
        self.onExport = onExport
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let title = NSTextField(labelWithString: "Export GIF")
        title.font = Neon.font(14, .bold)
        title.textColor = Neon.text
        fps.addItems(withTitles: Self.fpsValues.map { "\($0) fps" })
        fps.selectItem(at: Self.fpsValues.firstIndex(of: Prefs.gifFPS) ?? 1)
        width.addItems(withTitles: Self.widthValues.map { $0 == 0 ? "Original size" : "\(Int($0)) px wide" })
        width.selectItem(at: 3)
        loop.addItems(withTitles: ["Loop forever", "Play once"])
        let grid = NSGridView(views: [
            [FloatingPill.label("Frame rate"), fps],
            [FloatingPill.label("Size"), width],
            [FloatingPill.label("Playback"), loop],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        let button = PillButton("Export", accent: Neon.pink, target: self, action: #selector(export))
        let stack = NSStackView(views: [title, grid, button])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        view = stack
    }

    @objc private func export() {
        onExport(Self.fpsValues[fps.indexOfSelectedItem], Self.widthValues[width.indexOfSelectedItem], loop.indexOfSelectedItem == 0 ? 0 : 1)
    }
}

// MARK: - Timeline

/// Source-time timeline: thumbnails, kept parts outlined, cut parts hatched, draggable trim
/// handles on the selected part, and a playhead.
final class TimelineView: NSView {
    var duration = 1.0 { didSet { needsDisplay = true } }
    var segments: [VideoSegment] = [] { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var selected: Int? { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var playhead = 0.0 { didSet { needsDisplay = true } }
    var thumbnails: [CGImage] = [] { didSet { needsDisplay = true } }
    var zooms: [ZoomRegion] = [] { didSet { needsDisplay = true } }
    var selectedZoom: Int? { didSet { needsDisplay = true } }

    var onSelectZoom: ((Int?) -> Void)?
    var onZoomBegan: (() -> Void)?
    var onZoomChange: ((Int, Double, Double) -> Void)?
    var onZoomEnded: (() -> Void)?
    var onSeek: ((Double) -> Void)?
    var onSelect: ((Int?) -> Void)?
    var onTrimBegan: (() -> Void)?
    var onTrim: ((Int, VideoSegment) -> Void)?
    var onTrimEnded: (() -> Void)?
    var onKey: ((NSEvent) -> Bool)?

    private enum Drag { case none, scrub, trimStart(Int), trimEnd(Int), zoomMove(Int, Double), zoomStart(Int), zoomEnd(Int) }
    private var drag = Drag.none

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private let pad: CGFloat = 14
    private var track: CGRect { CGRect(x: pad, y: 30, width: max(1, bounds.width - 2 * pad), height: max(1, bounds.height - 30 - 34)) }
    /// Lane under the thumbnails that holds the zoom blocks.
    private var lane: CGRect { CGRect(x: pad, y: track.maxY + 6, width: track.width, height: 18) }

    func x(_ t: Double) -> CGFloat { track.minX + CGFloat(t / max(duration, 0.001)) * track.width }
    func time(_ x: CGFloat) -> Double { min(max(Double((x - track.minX) / track.width) * duration, 0), duration) }

    override func draw(_ dirtyRect: NSRect) {
        let tr = track
        drawRuler(tr)

        // Thumbnails.
        let clip = NSBezierPath(roundedRect: tr, xRadius: 8, yRadius: 8)
        NSGraphicsContext.saveGraphicsState()
        clip.addClip()
        Neon.bgBottom.setFill()
        tr.fill()
        if !thumbnails.isEmpty {
            let w = tr.width / CGFloat(thumbnails.count)
            for (i, t) in thumbnails.enumerated() {
                let slot = NSRect(x: tr.minX + CGFloat(i) * w, y: tr.minY, width: w + 0.5, height: tr.height)
                let k = max(slot.width / CGFloat(t.width), slot.height / CGFloat(t.height))
                let size = NSSize(width: CGFloat(t.width) * k, height: CGFloat(t.height) * k)
                NSGraphicsContext.saveGraphicsState()
                slot.clip()
                NSImage(cgImage: t, size: .zero).draw(in: NSRect(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2, width: size.width, height: size.height),
                                                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        // Cut-out parts: dark and hatched.
        var cursor = 0.0
        for gap in (segments.map { ($0.start, $0.end) } + [(duration, duration)]) {
            if gap.0 > cursor + 0.0001 {
                let r = NSRect(x: x(cursor), y: tr.minY, width: x(gap.0) - x(cursor), height: tr.height)
                Neon.bgBottom.withAlphaComponent(0.78).setFill()
                r.fill()
                let hatch = NSBezierPath()
                var hx = r.minX - r.height
                while hx < r.maxX {
                    hatch.move(to: NSPoint(x: hx, y: r.maxY)); hatch.line(to: NSPoint(x: hx + r.height, y: r.minY))
                    hx += 10
                }
                NSGraphicsContext.saveGraphicsState()
                r.clip()
                NSColor(white: 1, alpha: 0.07).setStroke()
                hatch.lineWidth = 1
                hatch.stroke()
                NSGraphicsContext.restoreGraphicsState()
            }
            cursor = max(cursor, gap.1)
        }
        NSGraphicsContext.restoreGraphicsState()

        // Kept parts.
        for (i, s) in segments.enumerated() {
            let r = NSRect(x: x(s.start), y: tr.minY, width: max(2, x(s.end) - x(s.start)), height: tr.height).insetBy(dx: 1, dy: 1)
            let path = NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7)
            let isSel = i == selected
            path.lineWidth = isSel ? 2.5 : 1.5
            (isSel ? Neon.pink : Neon.cyan.withAlphaComponent(0.85)).setStroke()
            NSGraphicsContext.saveGraphicsState()
            if isSel { Neon.glow(Neon.pink, radius: 8, alpha: 0.6).set() }
            path.stroke()
            NSGraphicsContext.restoreGraphicsState()
            if isSel {
                for hx in [r.minX, r.maxX - 9] {
                    let h = NSRect(x: hx, y: r.minY, width: 9, height: r.height)
                    Neon.pink.setFill()
                    NSBezierPath(roundedRect: h, xRadius: 4, yRadius: 4).fill()
                    let grip = NSBezierPath()
                    grip.move(to: NSPoint(x: h.midX, y: h.midY - 8)); grip.line(to: NSPoint(x: h.midX, y: h.midY + 8))
                    grip.lineWidth = 1.5
                    Neon.ink.setStroke()
                    grip.stroke()
                }
            }
        }

        // Zoom lane.
        let ln = lane
        NSColor(white: 1, alpha: 0.04).setFill()
        NSBezierPath(roundedRect: ln, xRadius: 5, yRadius: 5).fill()
        if zooms.isEmpty {
            let hint: [NSAttributedString.Key: Any] = [.font: Neon.font(10, .medium), .foregroundColor: Neon.dimText]
            ("Zooms appear here — press Z to add one at the playhead" as NSString).draw(at: NSPoint(x: ln.minX + 8, y: ln.minY + 3), withAttributes: hint)
        }
        for (i, z) in zooms.enumerated() {
            let r = NSRect(x: x(z.start), y: ln.minY, width: max(6, x(z.end) - x(z.start)), height: ln.height)
            let path = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
            Neon.yellow.withAlphaComponent(i == selectedZoom ? 1 : 0.8).setFill()
            path.fill()
            if i == selectedZoom {
                path.lineWidth = 2
                NSColor.white.setStroke()
                path.stroke()
            }
            let label = String(format: "⌕ %.1f×", z.level) as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: Neon.font(10, .bold), .foregroundColor: Neon.ink]
            if r.width > 40 { label.draw(at: NSPoint(x: r.minX + 6, y: r.minY + 2.5), withAttributes: attrs) }
        }

        // Playhead.
        let px = x(playhead)
        NSGraphicsContext.saveGraphicsState()
        Neon.glow(Neon.yellow, radius: 6, alpha: 0.8).set()
        Neon.yellow.setFill()
        NSRect(x: px - 1, y: 22, width: 2, height: lane.maxY - 22 + 2).fill()
        NSBezierPath(ovalIn: NSRect(x: px - 5, y: 16, width: 10, height: 10)).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawRuler(_ tr: CGRect) {
        let steps: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300]
        let pxPerSec = Double(tr.width) / max(duration, 0.001)
        let step = steps.first { $0 * pxPerSec >= 70 } ?? 600
        let attrs: [NSAttributedString.Key: Any] = [.font: Neon.mono(10), .foregroundColor: Neon.dimText]
        var t = 0.0
        while t <= duration + 0.0001 {
            let xx = x(t)
            Neon.hairline.setFill()
            NSRect(x: xx, y: 20, width: 1, height: 6).fill()
            let label = step < 1 ? String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
                                 : String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)
            (label as NSString).draw(at: NSPoint(x: xx + 3, y: 6), withAttributes: attrs)
            t += step
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        if let s = selected, s < segments.count {
            let seg = segments[s]
            if abs(p.x - x(seg.start)) < 9 { drag = .trimStart(s); onTrimBegan?(); return }
            if abs(p.x - x(seg.end)) < 9 { drag = .trimEnd(s); onTrimBegan?(); return }
        }
        let t = time(p.x)
        if p.y >= lane.minY - 2 {
            if let i = zooms.firstIndex(where: { NSRect(x: x($0.start) - 4, y: lane.minY, width: x($0.end) - x($0.start) + 8, height: lane.height).contains(p) }) {
                onSelectZoom?(i)
                onZoomBegan?()
                let z = zooms[i]
                if abs(p.x - x(z.start)) < 7 { drag = .zoomStart(i) }
                else if abs(p.x - x(z.end)) < 7 { drag = .zoomEnd(i) }
                else { drag = .zoomMove(i, t - z.start) }
                return
            }
            onSelectZoom?(nil)
            drag = .scrub
            onSeek?(t)
            return
        }
        if p.y >= track.minY {
            onSelect?(segments.firstIndex { $0.contains(t) })
        }
        drag = .scrub
        onSeek?(t)
    }

    override func mouseDragged(with event: NSEvent) {
        let t = time(convert(event.locationInWindow, from: nil).x)
        switch drag {
        case .scrub:
            onSeek?(t)
        case .trimStart(let i):
            var seg = segments[i]
            let lower = i > 0 ? segments[i - 1].end : 0
            seg.start = min(max(t, lower), seg.end - 0.1)
            onTrim?(i, seg)
            onSeek?(seg.start)
        case .trimEnd(let i):
            var seg = segments[i]
            let upper = i + 1 < segments.count ? segments[i + 1].start : duration
            seg.end = max(min(t, upper), seg.start + 0.1)
            onTrim?(i, seg)
            onSeek?(seg.end)
        case .zoomMove(let i, let grab):
            let z = zooms[i]
            let len = z.end - z.start
            let lower = i > 0 ? zooms[i - 1].end : 0
            let upper = i + 1 < zooms.count ? zooms[i + 1].start : duration
            let start = min(max(t - grab, lower), upper - len)
            onZoomChange?(i, start, start + len)
            onSeek?(start)
        case .zoomStart(let i):
            let lower = i > 0 ? zooms[i - 1].end : 0
            let start = min(max(t, lower), zooms[i].end - 0.3)
            onZoomChange?(i, start, zooms[i].end)
            onSeek?(start)
        case .zoomEnd(let i):
            let upper = i + 1 < zooms.count ? zooms[i + 1].start : duration
            let end = max(min(t, upper), zooms[i].start + 0.3)
            onZoomChange?(i, zooms[i].start, end)
            onSeek?(end)
        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch drag {
        case .zoomMove, .zoomStart, .zoomEnd: onZoomEnded?()
        case .trimStart, .trimEnd: onTrimEnded?()
        default: break
        }
        drag = .none
    }

    override func resetCursorRects() {
        if let s = selected, s < segments.count {
            for hx in [x(segments[s].start), x(segments[s].end)] {
                addCursorRect(NSRect(x: hx - 9, y: track.minY, width: 18, height: track.height), cursor: .resizeLeftRight)
            }
        }
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.contains(.command), window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        return onKey?(event) ?? false
    }
}


/// Rectangle editor drawn over the video while a zoom is selected: drag to move, drag a corner
/// to resize. The box always keeps the video's aspect ratio. Clicks pass through when hidden.
final class ZoomOverlayView: NSView {
    var videoSize = CGSize(width: 16, height: 9) { didSet { needsDisplay = true } }
    var rect: CGRect? { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var onBegan: (() -> Void)?
    var onChange: ((CGRect) -> Void)?
    var onEnded: (() -> Void)?

    private enum Drag { case move(CGPoint), corner(CGPoint) }   // corner: the fixed opposite corner (normalized)
    private var drag: Drag?

    override var isFlipped: Bool { true }

    /// Where the video is drawn inside the view (aspect fit).
    private var videoRect: CGRect {
        guard videoSize.width > 0, videoSize.height > 0 else { return bounds }
        let k = min(bounds.width / videoSize.width, bounds.height / videoSize.height)
        let w = videoSize.width * k, h = videoSize.height * k
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    private func toView(_ r: CGRect) -> CGRect {
        let v = videoRect
        return CGRect(x: v.minX + r.minX * v.width, y: v.minY + r.minY * v.height, width: r.width * v.width, height: r.height * v.height)
    }

    private func toNorm(_ p: CGPoint) -> CGPoint {
        let v = videoRect
        return CGPoint(x: (p.x - v.minX) / v.width, y: (p.y - v.minY) / v.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { rect == nil ? nil : super.hitTest(point) }

    override func draw(_ dirtyRect: NSRect) {
        guard let rect else { return }
        let vr = videoRect, box = toView(rect)
        let dim = NSBezierPath(rect: vr)
        dim.append(NSBezierPath(rect: box))
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.5).setFill()
        dim.fill()
        NSGraphicsContext.saveGraphicsState()
        Neon.glow(Neon.yellow, radius: 10, alpha: 0.8).set()
        let border = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
        border.lineWidth = 2
        Neon.yellow.setStroke()
        border.stroke()
        NSGraphicsContext.restoreGraphicsState()
        for c in [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.maxX, y: box.maxY)] {
            let h = NSRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: h).fill()
            Neon.yellow.setStroke()
            let ring = NSBezierPath(ovalIn: h)
            ring.lineWidth = 2
            ring.stroke()
        }
        let label = String(format: "%.1f×", 1 / max(rect.width, 0.01)) as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: Neon.font(12, .bold), .foregroundColor: Neon.ink]
        let s = label.size(withAttributes: attrs)
        let pill = NSRect(x: box.minX + 8, y: box.minY + 8, width: s.width + 14, height: s.height + 6)
        Neon.yellow.setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        label.draw(at: NSPoint(x: pill.minX + 7, y: pill.minY + 3), withAttributes: attrs)
    }

    override func resetCursorRects() {
        guard let rect else { return }
        addCursorRect(toView(rect), cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        guard let rect else { return }
        let p = convert(event.locationInWindow, from: nil)
        let box = toView(rect)
        let corners = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.maxX, y: box.maxY)]
        if let i = corners.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) < 12 }) {
            let opposite = corners[3 - i]
            drag = .corner(toNorm(opposite))
        } else if box.contains(p) {
            let n = toNorm(p)
            drag = .move(CGPoint(x: n.x - rect.minX, y: n.y - rect.minY))
        } else {
            return
        }
        onBegan?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let rect, let drag else { return }
        let n = toNorm(convert(event.locationInWindow, from: nil))
        var r = rect
        switch drag {
        case .move(let grab):
            r.origin = CGPoint(x: min(max(n.x - grab.x, 0), 1 - r.width), y: min(max(n.y - grab.y, 0), 1 - r.height))
        case .corner(let fixed):
            // Square in normalized units = same aspect as the video.
            let side = min(max(max(abs(n.x - fixed.x), abs(n.y - fixed.y)), 0.15), 1)
            let x0 = n.x < fixed.x ? fixed.x - side : fixed.x
            let y0 = n.y < fixed.y ? fixed.y - side : fixed.y
            r = CGRect(x: min(max(x0, 0), 1 - side), y: min(max(y0, 0), 1 - side), width: side, height: side)
        }
        self.rect = r
        onChange?(r)
    }

    override func mouseUp(with event: NSEvent) {
        if drag != nil { onEnded?() }
        drag = nil
    }
}
