import AppKit
import ServiceManagement

@MainActor
final class PreferencesWindowController: NSWindowController {
    static let shared = PreferencesWindowController()
    private let folderLabel = NSTextField(labelWithString: "")

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 680),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "DumpApp Settings"
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Neon.bgTop
        window.isReleasedWhenClosed = false
        super.init(window: window)
        build()
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: AppTheme.didChange, object: nil)
    }

    @objc private func themeChanged() {
        window?.backgroundColor = Neon.bgTop
        window?.contentView?.subviews.forEach { $0.removeFromSuperview() }
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present() {
        folderLabel.stringValue = (Storage.folder.path as NSString).abbreviatingWithTildeInPath
        window?.center()
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func section(_ title: String) -> NSTextField {
        let l = NSTextField(labelWithString: title.uppercased())
        l.font = Neon.font(11, .bold)
        l.textColor = Neon.pink
        return l
    }

    private func label(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = Neon.font(13, .medium)
        l.textColor = Neon.text
        l.alignment = .right
        return l
    }

    private func popup(_ items: [String], selected: Int, _ sel: Selector) -> NSPopUpButton {
        let p = NSPopUpButton()
        p.addItems(withTitles: items)
        p.selectItem(at: selected)
        p.target = self
        p.action = sel
        return p
    }

    private func check(_ title: String, _ on: Bool, _ sel: Selector) -> NSButton {
        let b = NSButton(checkboxWithTitle: title, target: self, action: sel)
        b.state = on ? .on : .off
        return b
    }

    private func build() {
        let grid = NSGridView()
        grid.rowSpacing = 12
        grid.columnSpacing = 14
        func row(_ l: String, _ v: NSView) { grid.addRow(with: [label(l), v]) }
        func header(_ t: String) {
            let r = grid.addRow(with: [section(t), NSGridCell.emptyContentView])
            r.topPadding = 10
            r.mergeCells(in: NSRange(location: 0, length: 2))
        }

        header("Appearance")
        row("Theme", popup(AppTheme.allCases.map(\.title), selected: AppTheme.allCases.firstIndex(of: AppTheme.current) ?? 0, #selector(themePicked(_:))))

        header("After capture")
        row("Then", popup(AfterCapture.allCases.map(\.title), selected: AfterCapture.allCases.firstIndex(of: Prefs.afterCapture) ?? 0, #selector(afterChanged(_:))))
        row("", check("Play capture sound", Prefs.playSound, #selector(soundToggled(_:))))
        row("", check("Snap to windows in area capture", Prefs.windowSnap, #selector(snapToggled(_:))))
        row("", check("Launch DumpApp at login", SMAppService.mainApp.status == .enabled, #selector(loginToggled(_:))))

        header("Output")
        row("Format", popup(ImageFormat.allCases.map(\.title), selected: ImageFormat.allCases.firstIndex(of: Prefs.imageFormat) ?? 0, #selector(formatChanged(_:))))
        let quality = NSSlider(value: Prefs.quality, minValue: 0.4, maxValue: 1, target: self, action: #selector(qualityChanged(_:)))
        quality.trackFillColor = Neon.pink
        quality.widthAnchor.constraint(equalToConstant: 180).isActive = true
        row("JPEG/HEIC quality", quality)
        row("", check("Save Retina captures at 1× size", Prefs.downscaleRetina, #selector(downscaleToggled(_:))))
        folderLabel.textColor = Neon.dimText
        folderLabel.font = Neon.mono(12)
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 240).isActive = true
        let choose = PillButton("Choose…", accent: Neon.cyan, primary: false, target: self, action: #selector(chooseFolder))
        let folderRow = NSStackView(views: [folderLabel, choose])
        folderRow.spacing = 10
        row("Save to", folderRow)

        header("Screen recording")
        row("Format", popup(RecordFormat.allCases.map(\.title), selected: RecordFormat.allCases.firstIndex(of: Prefs.recordFormat) ?? 0, #selector(recordFormatChanged(_:))))
        let fpsValues = [15, 30, 60]
        row("Video frame rate", popup(fpsValues.map { "\($0) fps" }, selected: fpsValues.firstIndex(of: Prefs.recordFPS) ?? 1, #selector(fpsChanged(_:))))
        let gifValues = [5, 10, 15]
        row("GIF frame rate", popup(gifValues.map { "\($0) fps" }, selected: gifValues.firstIndex(of: Prefs.gifFPS) ?? 1, #selector(gifFPSChanged(_:))))
        row("", check("Record system audio", Prefs.recordSystemAudio, #selector(audioToggled(_:))))
        row("", check("Record microphone (macOS 15+)", Prefs.recordMicrophone, #selector(micToggled(_:))))
        row("", check("Highlight mouse clicks", Prefs.recordShowClicks, #selector(clicksToggled(_:))))

        header("Shortcuts")
        let shortcuts = NSTextField(labelWithString: """
        ⌘⇧1  Full screen      ⌘⇧2  Area / window     ⌘⇧7  Copy text (OCR)
        ⌘⇧8  History          ⌘⇧9  Record / stop
        Editor: V A L R O P M T N G B H W E Z U I C · 1–7 colors · ⌘Z / ⇧⌘Z
        """)
        shortcuts.font = Neon.mono(11)
        shortcuts.textColor = Neon.dimText
        let r = grid.addRow(with: [shortcuts, NSGridCell.emptyContentView])
        r.mergeCells(in: NSRange(location: 0, length: 2))

        grid.column(at: 0).xPlacement = .trailing
        grid.translatesAutoresizingMaskIntoConstraints = false
        guard let content = window?.contentView else { return }
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 44),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -28),
            grid.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24),
        ])
    }

    @objc private func themePicked(_ s: NSPopUpButton) {
        let theme = AppTheme.allCases[s.indexOfSelectedItem]
        // Rebuilding the window from inside the popup's action is unsafe; do it on the next turn.
        DispatchQueue.main.async { AppTheme.current = theme }
    }
    @objc private func afterChanged(_ s: NSPopUpButton) { Prefs.afterCapture = AfterCapture.allCases[s.indexOfSelectedItem] }
    @objc private func soundToggled(_ s: NSButton) { Prefs.playSound = s.state == .on }
    @objc private func snapToggled(_ s: NSButton) { Prefs.windowSnap = s.state == .on }
    @objc private func formatChanged(_ s: NSPopUpButton) { Prefs.imageFormat = ImageFormat.allCases[s.indexOfSelectedItem] }
    @objc private func qualityChanged(_ s: NSSlider) { Prefs.quality = s.doubleValue }
    @objc private func downscaleToggled(_ s: NSButton) { Prefs.downscaleRetina = s.state == .on }
    @objc private func recordFormatChanged(_ s: NSPopUpButton) { Prefs.recordFormat = RecordFormat.allCases[s.indexOfSelectedItem] }
    @objc private func fpsChanged(_ s: NSPopUpButton) { Prefs.recordFPS = [15, 30, 60][s.indexOfSelectedItem] }
    @objc private func gifFPSChanged(_ s: NSPopUpButton) { Prefs.gifFPS = [5, 10, 15][s.indexOfSelectedItem] }
    @objc private func audioToggled(_ s: NSButton) { Prefs.recordSystemAudio = s.state == .on }
    @objc private func micToggled(_ s: NSButton) { Prefs.recordMicrophone = s.state == .on }
    @objc private func clicksToggled(_ s: NSButton) { Prefs.recordShowClicks = s.state == .on }

    @objc private func loginToggled(_ s: NSButton) {
        do {
            if s.state == .on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            s.state = SMAppService.mainApp.status == .enabled ? .on : .off
            NSAlert(error: error).runModal()
        }
    }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.directoryURL = Storage.folder
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Storage.folder = url
            self?.folderLabel.stringValue = (url.path as NSString).abbreviatingWithTildeInPath
        }
    }
}
