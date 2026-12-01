import AppKit
import ImageIO
import UniformTypeIdentifiers

enum Storage {
    private static let folderKey = "screenshotFolder"
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "gif", "webp"]

    static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Screenshots")
    }

    static var folder: URL {
        get {
            if let path = UserDefaults.standard.string(forKey: folderKey) {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return defaultFolder
        }
        set { UserDefaults.standard.set(newValue.path, forKey: folderKey) }
    }

    static func ensureFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private static func uniqueURL(prefix: String, ext: String) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let stamp = formatter.string(from: Date())
        var url = folder.appendingPathComponent("\(prefix) \(stamp).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(prefix) \(stamp) (\(n)).\(ext)")
            n += 1
        }
        return url
    }

    /// "Screenshot 2026-11-30 at 14.03.22.png" (extension from the format setting).
    static func newFileURL() -> URL { uniqueURL(prefix: "Screenshot", ext: Prefs.imageFormat.ext) }
    static func newRecordingURL(ext: String) -> URL { uniqueURL(prefix: "Recording", ext: ext) }

    /// "<name><suffix>.<ext>" next to `url`, numbered if it already exists.
    static func sibling(of url: URL, suffix: String, ext: String) -> URL {
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        var out = dir.appendingPathComponent("\(base)\(suffix).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: out.path) {
            out = dir.appendingPathComponent("\(base)\(suffix) \(n).\(ext)")
            n += 1
        }
        return out
    }

    static func pngData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// Encodes by the URL's extension (png / jpg / heic). `scale` lets the Retina-downscale setting apply.
    static func write(_ image: CGImage, to url: URL, scale: CGFloat = 1) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var output = image
        if Prefs.downscaleRetina, scale > 1, let small = ImageOps.downscaled(image, by: scale) { output = small }

        let type: UTType
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": type = .jpeg
        case "heic": type = .heic
        default: type = .png
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw NSError(domain: "DumpApp", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not encode \(type.preferredFilenameExtension ?? "image")."])
        }
        var props: [CFString: Any] = [:]
        if type != .png { props[kCGImageDestinationLossyCompressionQuality] = Prefs.quality }
        CGImageDestinationAddImage(dest, output, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "DumpApp", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not encode the image."])
        }
        try (data as Data).write(to: url, options: .atomic)
    }

    static func copyToPasteboard(_ image: CGImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        if let png = pngData(image) { pb.setData(png, forType: .png) }
        if let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation { pb.setData(tiff, forType: .tiff) }
    }

    static func loadImage(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    static func thumbnail(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// Recent screenshots in the folder, newest first.
    static func recentImages(limit: Int = 150) -> [URL] {
        let keys: [URLResourceKey] = [.creationDateKey, .isRegularFileKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                 options: [.skipsHiddenFiles])) ?? []
        return urls
            .filter { imageExtensions.contains($0.pathExtension.lowercased()) }
            .map { ($0, (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }
}
