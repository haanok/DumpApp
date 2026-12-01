import AppKit
import Carbon
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static weak var shared: AppDelegate?

    private var statusItem: NSStatusItem!
    private var menu = NSMenu()
    private var editors: [EditorWindowController] = []
    private var mediaEditors: [NSWindowController] = []
    private var areaSelection: AreaSelectionController?
    private var scrollSession: ScrollCaptureSession?
    private var capturing = false
    private var recordTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        setupStatusItem()

        let mods = cmdKey | shiftKey
        let hotkeys: [(Int, String, () -> Void)] = [
            (kVK_ANSI_1, "⌘⇧1", { [weak self] in self?.captureFullscreen() }),
            (kVK_ANSI_2, "⌘⇧2", { [weak self] in self?.captureArea(.capture) }),
            (kVK_ANSI_7, "⌘⇧7", { [weak self] in self?.captureArea(.ocr) }),
            (kVK_ANSI_8, "⌘⇧8", { HistoryWindowController.shared.present() }),
            (kVK_ANSI_9, "⌘⇧9", { [weak self] in self?.toggleRecording() }),
        ]
        let failed = hotkeys.filter { !HotKeyManager.shared.register(keyCode: $0.0, modifiers: mods, handler: $0.2) }.map(\.1)
        if !failed.isEmpty {
            alert("Some shortcuts are unavailable",
                  "\(failed.joined(separator: ", ")) is already used by another app. Quit it and relaunch DumpApp. Everything is still available from the menu bar icon.")
        }
        // No permission request at launch: macOS asks on the first capture (ScreenCaptureKit
        // triggers it), and captureFailed() explains what to do if access is missing.
    }

    // MARK: Menu

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = StatusIcon.make()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ symbol: String, _ sel: Selector, _ key: String = "", mods: NSEvent.ModifierFlags = [.command, .shift]) {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            i.target = self
            menu.addItem(i)
        }
        add("Capture Area or Window", "rectangle.dashed", #selector(menuArea), "2")
        add("Capture Full Screen", "macwindow", #selector(menuFullscreen), "1")
        add("Scrolling Capture", "arrow.up.and.down.text.horizontal", #selector(menuScroll))
        add("Copy Text from Screen", "text.viewfinder", #selector(menuOCR), "7")
        add(Recorder.shared.isRecording ? "Stop Recording" : "Record Screen", "record.circle", #selector(menuRecord), "9")

        let delayed = NSMenuItem(title: "Capture After Delay", action: nil, keyEquivalent: "")
        delayed.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        let sub = NSMenu()
        for s in [3, 5, 10, 30] {
            let full = sub.addItem(withTitle: "Full Screen in \(s) s", action: #selector(menuDelayed(_:)), keyEquivalent: "")
            full.tag = s
            full.target = self
        }
        sub.addItem(.separator())
        for s in [3, 5, 10] {
            let area = sub.addItem(withTitle: "Area in \(s) s", action: #selector(menuDelayedArea(_:)), keyEquivalent: "")
            area.tag = s
            area.target = self
        }
        delayed.submenu = sub
        menu.addItem(delayed)

        menu.addItem(.separator())
        add("History…", "clock.arrow.circlepath", #selector(menuHistory), "8")
        add("Open Image…", "photo", #selector(menuOpenImage), "o", mods: [.command])
        add("Edit Recording…", "film", #selector(menuOpenRecording), "e", mods: [.command])
        add("Open Screenshots Folder", "folder", #selector(openFolder))
        menu.addItem(.separator())
        let theme = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        theme.image = NSImage(systemSymbolName: "paintpalette", accessibilityDescription: nil)
        let themes = NSMenu()
        for t in AppTheme.allCases {
            let item = themes.addItem(withTitle: t.title, action: #selector(menuTheme(_:)), keyEquivalent: "")
            item.representedObject = t.rawValue
            item.state = t == AppTheme.current ? .on : .off
            item.target = self
        }
        theme.submenu = themes
        menu.addItem(theme)
        add("Settings…", "gearshape", #selector(menuPreferences), ",", mods: [.command])
        menu.addItem(NSMenuItem(title: "Quit DumpApp", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func menuFullscreen() { captureFullscreen(delay: 0.25) }
    @objc private func menuArea() { captureArea(.capture, delay: 0.25) }
    @objc private func menuOCR() { captureArea(.ocr, delay: 0.25) }
    @objc private func menuScroll() { captureArea(.scroll, delay: 0.25) }
    @objc private func menuRecord() { toggleRecording() }
    @objc private func menuTheme(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let t = AppTheme(rawValue: raw) { AppTheme.current = t }
    }
    @objc private func menuHistory() { HistoryWindowController.shared.present() }
    @objc private func menuPreferences() { PreferencesWindowController.shared.present() }

    @objc private func menuDelayed(_ sender: NSMenuItem) {
        HUD.countdown(sender.tag) { [weak self] in self?.captureFullscreen() }
    }

    @objc private func menuDelayedArea(_ sender: NSMenuItem) {
        // Freeze the screen after the countdown, then pick the area on the frozen image.
        HUD.countdown(sender.tag) { [weak self] in self?.captureArea(.capture) }
    }

    @objc private func openFolder() {
        try? Storage.ensureFolder()
        NSWorkspace.shared.open(Storage.folder)
    }

    @objc private func menuOpenImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url, let img = Storage.loadImage(url) else { return }
        openEditor(image: img, scale: NSScreen.main?.backingScaleFactor ?? 2, url: url)
    }

    @objc private func menuOpenRecording() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie, .gif]
        panel.directoryURL = Storage.folder
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openRecording(url)
    }

    // MARK: Media editors

    /// Opens a recording in the GIF editor (.gif) or the video Studio (everything else).
    func openRecording(_ url: URL) {
        if url.pathExtension.lowercased() == "gif" {
            guard let c = GIFEditorWindowController.open(url) else {
                alert("Couldn't open GIF", url.lastPathComponent)
                return
            }
            track(c)
        } else {
            track(VideoEditorWindowController.open(url))
        }
    }

    func openGIFEditor(doc: GIFDoc, url: URL) {
        let c = GIFEditorWindowController(doc: doc, url: url, dirty: true)
        c.present()
        track(c)
    }

    private func track(_ c: NSWindowController) {
        mediaEditors.append(c)
        if let v = c as? VideoEditorWindowController {
            v.onClose = { [weak self] closed in self?.mediaEditors.removeAll { $0 === closed } }
        } else if let g = c as? GIFEditorWindowController {
            g.onClose = { [weak self] closed in self?.mediaEditors.removeAll { $0 === closed } }
        }
    }

    // MARK: Capture

    func captureFullscreen(delay: Double = 0) {
        guard !capturing, areaSelection == nil, let screen = NSScreen.underMouse else { return }
        capturing = true
        Task { @MainActor in
            defer { capturing = false }
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }   // let the menu fade out
            do {
                guard let capture = try await ScreenCapturer.capture(screens: [screen]).first else { return }
                handleCaptured(capture.image, scale: capture.scale)
            } catch {
                captureFailed(error)
            }
        }
    }

    func captureArea(_ purpose: SelectionPurpose, delay: Double = 0) {
        guard !capturing, areaSelection == nil, scrollSession == nil else { return }
        if purpose == .record && Recorder.shared.isRecording { toggleRecording(); return }
        capturing = true
        Task { @MainActor in
            defer { capturing = false }
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            do {
                let captures = try await ScreenCapturer.capture(screens: NSScreen.screens)
                guard !captures.isEmpty else { return }
                let controller = AreaSelectionController(captures: captures, purpose: purpose) { [weak self] result in
                    self?.areaSelection = nil
                    guard let result else { return }
                    self?.handleSelection(result, purpose: purpose)
                }
                areaSelection = controller
                controller.show()
            } catch {
                captureFailed(error)
            }
        }
    }

    private func handleSelection(_ result: SelectionResult, purpose: SelectionPurpose) {
        switch purpose {
        case .capture:
            handleCaptured(result.image, scale: result.capture.scale)
        case .ocr:
            Task {
                let text = await VisionOps.recognize(result.image)
                if text.text.isEmpty && text.codes.isEmpty {
                    HUD.show("No text found", symbol: "text.magnifyingglass")
                    return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text.text.isEmpty ? text.codes.joined(separator: "\n") : text.text, forType: .string)
                TextResultPanel.show(text)
            }
        case .record:
            startRecording(screen: result.capture.screen, rect: result.rect)
        case .scroll:
            let session = ScrollCaptureSession(screen: result.capture.screen, rect: result.rect) { [weak self] image, scale in
                self?.scrollSession = nil
                if let image { self?.handleCaptured(image, scale: scale) }
            }
            scrollSession = session
            Task { await session.start() }
        }
    }

    private func handleCaptured(_ image: CGImage, scale: CGFloat) {
        if Prefs.playSound { playShutter() }
        let url = Storage.newFileURL()
        do {
            try Storage.write(image, to: url, scale: scale)
        } catch {
            alert("Couldn't save screenshot", error.localizedDescription)
        }
        switch Prefs.afterCapture {
        case .editor:
            openEditor(image: image, scale: scale, url: url)
        case .thumbnail:
            ThumbnailPanel.show(image: image, scale: scale, fileURL: url)
        case .clipboard:
            Storage.copyToPasteboard(image)
            HUD.show("Copied to clipboard", symbol: "doc.on.doc.fill")
        }
    }

    func openEditor(image: CGImage, scale: CGFloat, url: URL) {
        let editor = EditorWindowController(image: image, scale: scale, fileURL: url)
        editor.onClose = { [weak self] closed in
            self?.editors.removeAll { $0 === closed }
        }
        editors.append(editor)
        editor.present()
    }

    private func playShutter() {
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        (NSSound(contentsOfFile: path, byReference: true) ?? NSSound(named: "Tink"))?.play()
    }

    // MARK: Recording

    func toggleRecording() {
        if Recorder.shared.isRecording {
            Task {
                let url = await Recorder.shared.stop()
                recordingFinished(url, error: nil)
            }
        } else {
            captureArea(.record)
        }
    }

    private func startRecording(screen: NSScreen, rect: NSRect) {
        Task {
            do {
                try await Recorder.shared.start(screen: screen, rect: rect)
                setRecordingUI(true)
            } catch {
                captureFailed(error)
            }
        }
    }

    func recordingFinished(_ url: URL?, error: Error?) {
        setRecordingUI(false)
        if let error, url == nil {
            alert("Recording stopped", error.localizedDescription)
            return
        }
        guard let url else { HUD.show("Nothing was recorded", symbol: "exclamationmark.triangle.fill"); return }
        HUD.show("Saved \(url.lastPathComponent)", symbol: "film.fill", duration: 2.0)
        openRecording(url)
    }

    private func setRecordingUI(_ on: Bool) {
        guard let button = statusItem.button else { return }
        recordTimer?.invalidate()
        recordTimer = nil
        if on {
            statusItem.menu = nil
            // A solid pill with white text: readable on any menu bar, wallpaper or theme.
            button.image = StatusIcon.recordingPill(elapsed: "0:00")
            button.contentTintColor = nil
            button.title = ""
            button.imagePosition = .imageOnly
            button.toolTip = "Stop recording (⌘⇧9)"
            button.setAccessibilityLabel("Stop recording")
            button.target = self
            button.action = #selector(stopFromStatusItem)
            recordTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let start = Recorder.shared.startDate else { return }
                    let s = Int(Date().timeIntervalSince(start))
                    self?.statusItem.button?.image = StatusIcon.recordingPill(elapsed: String(format: "%d:%02d", s / 60, s % 60))
                }
            }
        } else {
            button.image = StatusIcon.make()
            button.contentTintColor = nil
            button.title = ""
            button.toolTip = nil
            button.setAccessibilityLabel("DumpApp")
            button.action = nil
            statusItem.menu = menu
        }
    }

    @objc private func stopFromStatusItem() { toggleRecording() }

    // MARK: Errors

    private func captureFailed(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Screen capture failed"
        a.informativeText = "\(error.localizedDescription)\n\nMake sure DumpApp is allowed under System Settings → Privacy & Security → Screen & System Audio Recording, then relaunch DumpApp."
        a.addButton(withTitle: "Open Settings")
        a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func alert(_ title: String, _ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.runModal()
    }
}
