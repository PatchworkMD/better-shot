import CoreGraphics
import Foundation
import Vision

/// On-device secret redaction for mobile captures. Recognized text is
/// matched against credential patterns (API keys, tokens, emails, phone
/// numbers) and every match becomes a redaction rectangle before the
/// compact copy is encoded, so nothing sensitive rides into an AI bundle or
/// a deck batch. Detection itself never leaves the device: no network, no
/// logging, no analytics.
enum MobileSmartRedactor {
    /// What kind of secret a redaction covers.
    enum Kind: String, Codable, CaseIterable, Sendable {
        case apiKey
        case token
        case email
        case phone

        var displayName: String {
            switch self {
            case .apiKey: "API key"
            case .token: "Token"
            case .email: "Email"
            case .phone: "Phone"
            }
        }
    }

    /// One secret to cover: its kind plus the normalized 0-1 rect
    /// (top-left origin) it occupies in the source image.
    struct Redaction: Equatable, Sendable {
        let kind: Kind
        let x: Double
        let y: Double
        let width: Double
        let height: Double
    }

    /// One line of recognized text with its normalized rect. Vision reports
    /// bottom-left origins; these are already flipped to top-left.
    struct TextLine: Equatable, Sendable {
        let text: String
        let x: Double
        let y: Double
        let width: Double
        let height: Double
    }

    /// Credential patterns. Redaction is deliberately broad: covering a false
    /// positive costs one covered line, missing a secret costs the leak.
    /// Regexes are compiled per call so no shared mutable state exists.
    nonisolated private static var patternSources: [(Kind, String)] {
        [
            (.apiKey, "sk-(?:proj-)?[A-Za-z0-9_-]{12,}"),
            (.apiKey, "AKIA[0-9A-Z]{16}"),
            (.apiKey, "AIza[0-9A-Za-z_-]{20,}"),
            (.token, "gh[pousr]_[A-Za-z0-9]{16,}"),
            (.token, "xox[baprs]-[A-Za-z0-9-]{8,}"),
            (.token, "eyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}"),
            (.email, "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}"),
            (.phone, "(?:\\+\\d{1,3}[ .-]?)?(?:\\(\\d{2,4}\\)|\\d{2,4})[ .-]\\d{3,4}[ .-]\\d{4}"),
        ]
    }

    nonisolated private static func compiledPatterns() -> [(Kind, NSRegularExpression)] {
        patternSources.map { kind, pattern in
            guard let regex = try? NSRegularExpression(pattern: pattern) else {
                preconditionFailure("Invalid redaction pattern for \(kind.rawValue)")
            }
            return (kind, regex)
        }
    }

    /// All secret matches in one line of text.
    nonisolated static func matches(in text: String) -> [(Kind, Range<String.Index>)] {
        guard !text.isEmpty else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var found: [(Kind, Range<String.Index>)] = []
        for (kind, regex) in compiledPatterns() {
            for match in regex.matches(in: text, range: range) where match.range.length > 0 {
                if let swiftRange = Range(match.range, in: text) {
                    found.append((kind, swiftRange))
                }
            }
        }
        return found
    }

    /// Converts recognized lines with secret matches into redaction rects.
    /// Each match is mapped across its line's width by character position
    /// and expanded to the full line height, so ascenders and descenders
    /// are covered too.
    nonisolated static func redactions(in lines: [TextLine]) -> [Redaction] {
        var result: [Redaction] = []
        for line in lines {
            for (kind, range) in matches(in: line.text) {
                let count = Double(max(line.text.count, 1))
                let start = Double(line.text.distance(from: line.text.startIndex, to: range.lowerBound))
                let length = Double(line.text.distance(from: range.lowerBound, to: range.upperBound))
                let x = min(max(line.x + line.width * (start / count), 0), 1)
                let width = min(line.width * (length / count), 1 - x)
                guard width > 0 else { continue }
                result.append(Redaction(kind: kind, x: x, y: line.y,
                                        width: width, height: max(line.height, 0.008)))
            }
        }
        return result
    }

    /// Recognizes text with Vision on a full-resolution image and returns
    /// only the lines that carry secrets, ready to become redaction boxes.
    /// Runs fully on device.
    nonisolated static func detectSecretLines(in image: CGImage) throws -> [TextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        let lines = (request.results ?? []).compactMap { observation -> TextLine? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            // Vision uses a bottom-left origin; flip to the shared
            // top-left normalized space.
            return TextLine(text: candidate.string,
                             x: Double(box.minX),
                             y: Double(1 - box.maxY),
                             width: Double(box.width),
                             height: Double(box.height))
        }
        return lines.filter { !matches(in: $0.text).isEmpty }
    }
}
