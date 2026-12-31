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
    nonisolated private static let patternSources: [(Kind, String)] = [
        (.apiKey, "sk-(?:proj-)?[A-Za-z0-9_-]{12,}"),
        (.apiKey, "AKIA[0-9A-Z]{16}"),
        (.apiKey, "AIza[0-9A-Za-z_-]{20,}"),
        (.token, "gh[pousr]_[A-Za-z0-9]{16,}"),
        (.token, "xox[baprs]-[A-Za-z0-9-]{8,}"),
        (.token, "eyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}"),
        (.email, "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}"),
        (.phone, "(?:\\+\\d{1,3}[ .-]?)?(?:\\(\\d{2,4}\\)|\\d{2,4})[ .-]\\d{3,4}[ .-]\\d{4}"),
    ]

    /// Immutable compiled regex table. `NSRegularExpression` is documented
    /// safe for concurrent matching and carries no mutable shared state, so
    /// the table is built once instead of recompiled for every line.
    nonisolated private struct CompiledPattern: @unchecked Sendable {
        let kind: Kind
        let regex: NSRegularExpression
    }

    nonisolated private static let compiledPatterns: [CompiledPattern] = patternSources.map { kind, pattern in
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            preconditionFailure("Invalid redaction pattern for \(kind.rawValue)")
        }
        return CompiledPattern(kind: kind, regex: regex)
    }

    /// All secret matches in one line of text.
    nonisolated static func matches(in text: String) -> [(Kind, Range<String.Index>)] {
        guard !text.isEmpty else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var found: [(Kind, Range<String.Index>)] = []
        for entry in compiledPatterns {
            for match in entry.regex.matches(in: text, range: range) where match.range.length > 0 {
                if let swiftRange = Range(match.range, in: text) {
                    found.append((entry.kind, swiftRange))
                }
            }
        }
        return found
    }

    /// A redaction could not be verified, so nothing may be exported.
    /// Fail closed instead of leaking: an unredacted image is never a
    /// fallback.
    enum RedactionError: Error, Equatable {
        case detectionFailed
    }

    /// Fail-closed redaction pipeline: any detection failure throws
    /// instead of returning an empty cover list, because an empty list
    /// would export unredacted pixels.
    nonisolated static func safeRedactions(detecting: () throws -> [TextLine]) throws -> [Redaction] {
        do {
            return redactions(in: try detecting())
        } catch {
            throw RedactionError.detectionFailed
        }
    }

    /// Keeps the same whole-line redaction policy for delivered OCR and transcripts.
    nonisolated static func redactedText(_ text: String) -> String {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { line in
                let content = String(line)
                return matches(in: content).isEmpty ? content : "[Redacted]"
            }
            .joined(separator: "\n")
    }

    /// Converts recognized lines with secret matches into redaction rects.
    /// Every line that carries a secret is covered by one box spanning the
    /// full recognized line bounding box plus generous padding, instead of
    /// fragile character-count proportions on variable-width fonts: the
    /// whole line goes, because a missed character is a leak and a covered
    /// false positive costs one covered line. Padding expands the box by
    /// 8% of the line's own width on each side and 8% of its height above
    /// and below, clamped to the unit square.
    nonisolated static func redactions(in lines: [TextLine]) -> [Redaction] {
        var result: [Redaction] = []
        for line in lines {
            guard let firstMatch = matches(in: line.text).first else { continue }
            let padX = line.width * 0.08
            let padY = line.height * 0.08
            let x = min(max(line.x - padX, 0), 1)
            let y = min(max(line.y - padY, 0), 1)
            let maxX = min(max(line.x + line.width + padX, x), 1)
            let maxY = min(max(line.y + line.height + padY, y), 1)
            let width = maxX - x
            let height = maxY - y
            guard width > 0, height > 0 else { continue }
            result.append(Redaction(kind: firstMatch.0, x: x, y: y,
                                    width: width, height: max(height, 0.008)))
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
        guard let observations = request.results else { throw RedactionError.detectionFailed }
        let lines = try observations.map { observation in
            guard let candidate = observation.topCandidates(1).first else { throw RedactionError.detectionFailed }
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
