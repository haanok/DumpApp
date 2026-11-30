import AppKit
import CoreImage
import Vision

/// On-device Vision features: OCR, QR/barcodes, auto-redaction, background removal.
enum VisionOps {
    struct TextResult {
        var text: String
        var codes: [String]
    }

    struct RedactKinds: OptionSet {
        let rawValue: Int
        static let personal = RedactKinds(rawValue: 1)
        static let faces = RedactKinds(rawValue: 2)
        static let allText = RedactKinds(rawValue: 4)
    }

    static func recognize(_ image: CGImage) async -> TextResult {
        await Task.detached(priority: .userInitiated) {
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .accurate
            text.usesLanguageCorrection = true
            text.automaticallyDetectsLanguage = true
            let codes = VNDetectBarcodesRequest()
            try? VNImageRequestHandler(cgImage: image).perform([text, codes])
            let lines = (text.results ?? [])
                .sorted { a, b in
                    // Reading order: top to bottom, then left to right on the same line.
                    abs(a.boundingBox.midY - b.boundingBox.midY) > min(a.boundingBox.height, b.boundingBox.height) / 2
                        ? a.boundingBox.midY > b.boundingBox.midY
                        : a.boundingBox.minX < b.boundingBox.minX
                }
                .compactMap { $0.topCandidates(1).first?.string }
            let payloads = (codes.results ?? []).compactMap(\.payloadStringValue)
            return TextResult(text: lines.joined(separator: "\n"), codes: Array(NSOrderedSet(array: payloads)) as? [String] ?? payloads)
        }.value
    }

    /// Patterns treated as personal or secret information.
    private static let patterns: [NSRegularExpression] = [
        #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#,                       // email
        #"\+?\d[\d\s().-]{7,}\d"#,                                       // phone
        #"\b(?:\d[ -]?){13,19}\b"#,                                      // card number
        #"\b\d{3}-\d{2}-\d{4}\b"#,                                       // US SSN
        #"\b\d{6}\s?\d{5}\b"#,                                           // Norwegian national ID
        #"\b[A-Z]{2}\d{2}(?:\s?[A-Z0-9]{4}){2,7}\s?[A-Z0-9]{1,4}\b"#,     // IBAN
        #"\b(?:sk|pk|rk|ghp|gho|ghs|xox[abprs]|AKIA|AIza)[-_A-Za-z0-9]{10,}"#, // API keys
        #"eyJ[\w-]{8,}\.[\w-]{8,}\.[\w-]{8,}"#,                          // JWT
        #"\b[A-Za-z0-9_\-]{32,}\b"#,                                     // long tokens
        #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#,                                 // IPv4
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// Rects (pixels, top-left origin) that should be censored.
    static func redactionRects(_ image: CGImage, kinds: RedactKinds) async -> [CGRect] {
        await Task.detached(priority: .userInitiated) {
            let W = CGFloat(image.width), H = CGFloat(image.height)
            func toPixels(_ bb: CGRect) -> CGRect {
                CGRect(x: bb.minX * W, y: (1 - bb.maxY) * H, width: bb.width * W, height: bb.height * H)
                    .insetBy(dx: -3, dy: -3)
            }
            var rects: [CGRect] = []
            var requests: [VNRequest] = []
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .accurate
            text.usesLanguageCorrection = false
            let faces = VNDetectFaceRectanglesRequest()
            if kinds.contains(.personal) || kinds.contains(.allText) { requests.append(text) }
            if kinds.contains(.faces) { requests.append(faces) }
            try? VNImageRequestHandler(cgImage: image).perform(requests)

            for obs in text.results ?? [] {
                guard let cand = obs.topCandidates(1).first else { continue }
                if kinds.contains(.allText) {
                    rects.append(toPixels(obs.boundingBox))
                    continue
                }
                let s = cand.string
                let ns = s as NSString
                for re in patterns {
                    for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                        guard let range = Range(m.range, in: s),
                              let box = try? cand.boundingBox(for: range)?.boundingBox else { continue }
                        rects.append(toPixels(box))
                    }
                }
            }
            for face in faces.results ?? [] {
                rects.append(toPixels(face.boundingBox).insetBy(dx: -face.boundingBox.width * W * 0.15,
                                                                dy: -face.boundingBox.height * H * 0.2))
            }
            // Drop rects fully inside another one.
            return rects.filter { r in !rects.contains { $0 != r && $0.contains(r) } }
        }.value
    }

    /// Subject cut-out with a transparent background.
    static func removeBackground(_ image: CGImage) async -> CGImage? {
        await Task.detached(priority: .userInitiated) {
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: image)
            guard (try? handler.perform([request])) != nil,
                  let result = request.results?.first,
                  let buffer = try? result.generateMaskedImage(ofInstances: result.allInstances, from: handler,
                                                               croppedToInstancesExtent: false) else { return nil }
            let ci = CIImage(cvPixelBuffer: buffer)
            return ImageOps.context.createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: ImageOps.srgb)
        }.value
    }
}
