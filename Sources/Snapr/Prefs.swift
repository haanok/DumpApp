import Foundation
import UniformTypeIdentifiers

enum AfterCapture: String, CaseIterable {
    case editor, thumbnail, clipboard
    var title: String {
        switch self {
        case .editor: "Open the editor"
        case .thumbnail: "Show a floating thumbnail"
        case .clipboard: "Copy to clipboard only"
        }
    }
}

enum ImageFormat: String, CaseIterable {
    case png, jpeg, heic
    var ext: String { self == .jpeg ? "jpg" : rawValue }
    var title: String { rawValue.uppercased() }
    var utType: UTType { switch self { case .png: .png; case .jpeg: .jpeg; case .heic: .heic } }
}

enum RecordFormat: String, CaseIterable {
    case mp4, gif
    var title: String { self == .mp4 ? "MP4 video" : "Animated GIF" }
}

/// User settings, stored in UserDefaults.
enum Prefs {
    private static let d = UserDefaults.standard

    private static func bool(_ key: String, _ fallback: Bool) -> Bool {
        d.object(forKey: key) == nil ? fallback : d.bool(forKey: key)
    }

    static var afterCapture: AfterCapture {
        get { AfterCapture(rawValue: d.string(forKey: "afterCapture") ?? "") ?? .editor }
        set { d.set(newValue.rawValue, forKey: "afterCapture") }
    }

    static var imageFormat: ImageFormat {
        get { ImageFormat(rawValue: d.string(forKey: "imageFormat") ?? "") ?? .png }
        set { d.set(newValue.rawValue, forKey: "imageFormat") }
    }

    static var quality: Double {
        get { d.object(forKey: "quality") == nil ? 0.9 : d.double(forKey: "quality") }
        set { d.set(newValue, forKey: "quality") }
    }

    static var downscaleRetina: Bool {
        get { bool("downscaleRetina", false) }
        set { d.set(newValue, forKey: "downscaleRetina") }
    }

    static var playSound: Bool {
        get { bool("playSound", true) }
        set { d.set(newValue, forKey: "playSound") }
    }

    static var windowSnap: Bool {
        get { bool("windowSnap", true) }
        set { d.set(newValue, forKey: "windowSnap") }
    }

    static var recordFormat: RecordFormat {
        get { RecordFormat(rawValue: d.string(forKey: "recordFormat") ?? "") ?? .mp4 }
        set { d.set(newValue.rawValue, forKey: "recordFormat") }
    }

    static var recordFPS: Int {
        get { d.object(forKey: "recordFPS") == nil ? 30 : d.integer(forKey: "recordFPS") }
        set { d.set(newValue, forKey: "recordFPS") }
    }

    static var gifFPS: Int {
        get { d.object(forKey: "gifFPS") == nil ? 10 : d.integer(forKey: "gifFPS") }
        set { d.set(newValue, forKey: "gifFPS") }
    }

    static var recordSystemAudio: Bool {
        get { bool("recordSystemAudio", false) }
        set { d.set(newValue, forKey: "recordSystemAudio") }
    }

    static var recordMicrophone: Bool {
        get { bool("recordMicrophone", false) }
        set { d.set(newValue, forKey: "recordMicrophone") }
    }

    static var recordShowClicks: Bool {
        get { bool("recordShowClicks", true) }
        set { d.set(newValue, forKey: "recordShowClicks") }
    }
}
