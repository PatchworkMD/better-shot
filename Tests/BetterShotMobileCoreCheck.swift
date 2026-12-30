import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct BetterShotMobileCoreCheck {
    static func main() throws {
        try detailInsetCropper()
        try manifestIntegrity()
        redactorPatterns()
        try agentToolkitShim()
        print("PASS mobile inset math, manifest wire format and sha256 integrity, secret redaction patterns, and Agent Toolkit shim invariants")
    }

    /// Detail insets: bounds clamping, aspect-keeping 2x zoom crops, and
    /// normalized-to-pixel mapping.
    static func detailInsetCropper() throws {
        // A centered pin in a 1568x832 landscape capture keeps the source
        // aspect: the long edge halves at 2x zoom.
        let aspect = 1568.0 / 832.0
        let rect = DetailInsetCropper.insetRect(for: .init(x: 0.5, y: 0.5),
                                                aspectRatio: aspect, zoom: 2)
        precondition(abs(rect.width - 0.5) < 1e-9, "got \(rect.width)")
        precondition(abs(rect.height - 0.5 / aspect) < 1e-9, "got \(rect.height)")
        precondition(abs(rect.x - 0.25) < 1e-9 && abs(rect.y + rect.height / 2 - 0.5) < 1e-9,
                     "not centered: \(rect)")

        // Edge pins slide the crop inside the image instead of clipping it.
        let corner = DetailInsetCropper.insetRect(for: .init(x: 0.02, y: 0.05),
                                                  aspectRatio: 2, zoom: 2)
        precondition(corner.x == 0 && corner.y == 0, "got \(corner)")
        precondition(abs(corner.width - 0.5) < 1e-9, "got \(corner.width)")

        // Pin anchors themselves clamp to the unit square.
        let wild = DetailInsetCropper.Pin(x: -3, y: 9)
        precondition(wild.x == 0 && wild.y == 1, "got \(wild)")

        // A pin with a radius grows the inset until it covers the callout.
        let wide = DetailInsetCropper.insetRect(for: .init(x: 0.5, y: 0.5, radius: 0.3),
                                                aspectRatio: 1, zoom: 4)
        precondition(wide.width >= 0.6 - 1e-9 && wide.height >= 0.6 - 1e-9, "got \(wide)")

        // Pixel rects round, clamp, and stay non-empty.
        let pixel = DetailInsetCropper.pixelRect(for: rect, pixelsWide: 1568, pixelsHigh: 832)
        precondition(pixel.minX >= 0 && pixel.minY >= 0, "got \(pixel)")
        precondition(pixel.maxX <= 1568 && pixel.maxY <= 832, "got \(pixel)")
        precondition(pixel.width >= 1 && pixel.height >= 1, "got \(pixel)")
        precondition(abs(pixel.width - 784) <= 1, "2x detail halves the long edge: \(pixel)")

        // Voice pins carry their inset from creation, matched to the image.
        let pin = VoicePin(n: 1, x: 0.42, y: 0.13, aspectRatio: aspect)
        precondition(pin.insetRect != nil)
        precondition(pin.n == 1 && abs(pin.x - 0.42) < 1e-9 && abs(pin.y - 0.13) < 1e-9)

        // Shape annotations keep normalized coordinates through coding.
        let shape = MarkupAnnotations.Shape.arrow(.init(from: .zero, to: CGPoint(x: 1, y: 1)))
        let encoded = try JSONEncoder().encode(shape)
        let decoded = try JSONDecoder().decode(MarkupAnnotations.Shape.self, from: encoded)
        precondition(decoded == shape)
    }

    /// The manifest wire format: exact keys, ISO 8601 round trips, and
    /// sha256 integrity checks.
    static func manifestIntegrity() throws {
        let part = Data("part-one-bytes".utf8)
        let capture = MobileBatchManifest.Capture(
            id: "cap-01", file: "cap-01.webp", codec: "webp",
            width: 1568, height: 832, bytes: part.count,
            sha256: MobileBatchManifest.sha256Hex(part), longEdge: 1568,
            pins: [.init(n: 1, x: 0.42, y: 0.13, text: "align this row")],
            insets: [.init(forPin: 1, rect: [0.38, 0.08, 0.20, 0.12], scale: 2,
                           file: "cap-01-inset-01.webp")])
        let manifest = MobileBatchManifest(device: "iPhone", captures: [capture])
        precondition(manifest.version == 1)

        // Known answer: sha256 of "abc".
        precondition(MobileBatchManifest.sha256Hex(Data("abc".utf8)) ==
                     "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

        // The wire format keeps the contract's exact keys.
        let data = try manifest.encoded()
        let text = String(decoding: data, as: UTF8.self)
        for key in ["\"batchId\"", "\"captures\"", "\"createdAt\"", "\"device\"", "\"forPin\"",
                    "\"insets\"", "\"longEdge\"", "\"n\"", "\"pins\"", "\"rect\"", "\"scale\"",
                    "\"sha256\"", "\"version\""] {
            precondition(text.contains(key), "manifest is missing \(key)")
        }
        let decoded = try MobileBatchManifest.decoded(from: data)
        precondition(decoded == manifest, "ISO 8601 round trip must be exact")

        // Integrity: matching parts verify; tampered or missing parts throw.
        try manifest.verify(parts: ["cap-01.webp": part, "cap-01-inset-01.webp": Data("inset".utf8)])
        var tampered = part
        tampered[0] ^= 0xFF
        precondition(expectThrow { try manifest.verify(parts: ["cap-01.webp": tampered]) },
                     "tampered part must fail verification")
        precondition(expectThrow { try manifest.verify(parts: [:]) },
                     "missing part must fail verification")

        // Batch ids stay stable across the wire.
        precondition(manifest.batchId == decoded.batchId)

        // Sender names carry no personal data and never come back empty.
        let device = MobileBatchManifest.deviceName()
        precondition(["iPhone", "iPad", "Mobile"].contains(device), "got \(device)")
    }

    /// Secret detection across every pattern family, with synthetic
    /// credentials assembled at runtime so no real-looking secret is ever
    /// stored in source.
    static func redactorPatterns() {
        let key = "sk-" + String(repeating: "K", count: 30)
        let token = "ghp_" + String(repeating: "B", count: 30)
        let jwt = "eyJ" + String(repeating: "b", count: 12) + "."
            + String(repeating: "c", count: 12) + "." + String(repeating: "d", count: 12)
        let aws = "AKIA" + String(repeating: "Q", count: 16)
        let line = MobileSmartRedactor.TextLine(
            text: "key \(key) token \(token) jwt \(jwt) aws \(aws)",
            x: 0.1, y: 0.2, width: 0.8, height: 0.02)
        let kinds = Set(MobileSmartRedactor.redactions(in: [line]).map(\.kind))
        precondition(kinds.contains(.apiKey) && kinds.contains(.token), "got \(kinds)")
        precondition(MobileSmartRedactor.redactions(in: [line]).allSatisfy { $0.x >= 0 && $0.x <= 1 })

        // Plain text redacts nothing.
        let clean = MobileSmartRedactor.TextLine(text: "ship the release notes",
                                                 x: 0, y: 0, width: 1, height: 0.02)
        precondition(MobileSmartRedactor.redactions(in: [clean]).isEmpty)

        // Contacts are detected separately.
        let contact = MobileSmartRedactor.TextLine(
            text: "call +1 555 010 2030 or write to qa@example.com",
            x: 0, y: 0, width: 1, height: 0.02)
        let contactKinds = Set(MobileSmartRedactor.redactions(in: [contact]).map(\.kind))
        precondition(contactKinds.contains(.phone) && contactKinds.contains(.email),
                     "got \(contactKinds)")

        // Kind display names stay user-facing.
        precondition(MobileSmartRedactor.Kind.apiKey.displayName == "API key")
    }

    /// The Agent Toolkit shim: portable files still compile here (the
    /// macOS branch of the platform writer), target migration keeps
    /// working, and the shared encoder still produces exact-size parts.
    static func agentToolkitShim() throws {
        precondition(AgentToolkitSettings.Target(persistedValue: "claude") == .claude)
        precondition(AgentToolkitSettings.Target(persistedValue: "Generic LLM") == .generic)
        precondition(AgentToolkitSettings.Target(persistedValue: "nope") == nil)

        // Sections are the platform-neutral Markdown every writer uses.
        let section = AgentCaptureBatch.section(
            for: .capture(.init(image: .init(parts: [], originalBytes: 2048, skippedParts: 0),
                                text: "recognized text")),
            index: 0, metadata: true)
        precondition(section == "## Capture 1\n\nrecognized text\n\nBytes: 2048 original, 0 compact.",
                     "got \(section)")

        let image = try png(width: 256, height: 192)
        let result = try AgentImageEncoder.encode(image, longEdge: 32)
        precondition(result.parts.count == 1 && result.skippedParts == 0)
        precondition(result.compactBytes < image.count)
        guard let part = result.parts.first,
              let source = CGImageSourceCreateWithData(part.bytes as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            preconditionFailure("compact part did not decode with readable dimensions")
        }
        precondition(width == 32 && height == 24, "exact-size guarantee broken: \(width)x\(height)")
    }

    // MARK: Helpers

    private static func png(width: Int, height: Int) throws -> Data {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw NSError(domain: "BetterShotMobileCoreCheck", code: 1)
        }
        context.setFillColor(CGColor(red: 1, green: 0.5, blue: 0.25, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            throw NSError(domain: "BetterShotMobileCoreCheck", code: 2)
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "BetterShotMobileCoreCheck", code: 3)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "BetterShotMobileCoreCheck", code: 4)
        }
        return output as Data
    }

    @discardableResult
    private static func expectThrow(_ body: () throws -> Void) -> Bool {
        do {
            try body()
            return false
        } catch {
            return true
        }
    }
}
