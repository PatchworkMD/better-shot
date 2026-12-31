import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@main
struct BetterShotMobileCoreCheck {
    static func main() throws {
        try detailInsetCropper()
        try manifestIntegrity()
        redactorPatterns()
        try redactionFailClosed()
        preferencesControlExportOptions()
        onboardingAndDrawingDefaults()
        try agentToolkitShim()
        try chunkedHTTPBody()
        proofCardMetrics()
        batchCacheKey()
        print("PASS mobile inset math, manifest integrity, fail-closed redaction, live export preferences, onboarding persistence, phone and iPad drawing defaults, Agent Toolkit invariants, HTTP decoding, Proof Card metrics, and batch cache invalidation")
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
    /// sha256 integrity checks for every tile and every inset.
    static func manifestIntegrity() throws {
        let tileOne = Data("tile-one-bytes".utf8)
        let tileTwo = Data("tile-two-bytes".utf8)
        let insetPart = Data("inset-one-bytes".utf8)
        let capture = MobileBatchManifest.Capture(
            id: "cap-01", file: "cap-01.webp", codec: "webp",
            width: 1568, height: 8320, bytes: tileOne.count,
            sha256: MobileBatchManifest.sha256Hex(tileOne), longEdge: 1568,
            tiles: [
                .init(file: "cap-01.webp", codec: "webp", bytes: tileOne.count,
                      sha256: MobileBatchManifest.sha256Hex(tileOne)),
                .init(file: "cap-01-tile-02.webp", codec: "webp", bytes: tileTwo.count,
                      sha256: MobileBatchManifest.sha256Hex(tileTwo)),
            ],
            pins: [.init(n: 1, x: 0.42, y: 0.13, text: "align this row")],
            insets: [.init(forPin: 1, rect: [0.38, 0.08, 0.20, 0.12], scale: 2,
                           file: "cap-01-inset-01.webp", codec: "webp",
                           bytes: insetPart.count,
                           sha256: MobileBatchManifest.sha256Hex(insetPart))])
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
                    "\"sha256\"", "\"tiles\"", "\"version\""] {
            precondition(text.contains(key), "manifest is missing \(key)")
        }
        precondition(text.contains("cap-01-tile-02.webp"),
                     "every ordered tile is recorded, not just the first")
        let decoded = try MobileBatchManifest.decoded(from: data)
        precondition(decoded == manifest, "ISO 8601 round trip must be exact")

        // Integrity: every tile and every inset verifies against its hash.
        let goodParts = ["cap-01.webp": tileOne, "cap-01-tile-02.webp": tileTwo,
                         "cap-01-inset-01.webp": insetPart]
        try manifest.verify(parts: goodParts)

        // Tampered tile bytes fail verification.
        var tamperedTile = tileTwo
        tamperedTile[0] ^= 0xFF
        var tamperedTileParts = goodParts
        tamperedTileParts["cap-01-tile-02.webp"] = tamperedTile
        precondition(expectThrow { try manifest.verify(parts: tamperedTileParts) },
                     "tampered tile must fail verification")

        // Tampered inset bytes fail verification — hash, not presence.
        var tamperedInset = insetPart
        tamperedInset[0] ^= 0xFF
        var tamperedInsetParts = goodParts
        tamperedInsetParts["cap-01-inset-01.webp"] = tamperedInset
        precondition(expectThrow { try manifest.verify(parts: tamperedInsetParts) },
                     "tampered inset must fail verification")

        // Missing tiles and insets fail verification.
        var missingTileParts = goodParts
        missingTileParts.removeValue(forKey: "cap-01-tile-02.webp")
        precondition(expectThrow { try manifest.verify(parts: missingTileParts) },
                     "missing tile must fail verification")
        var missingInsetParts = goodParts
        missingInsetParts.removeValue(forKey: "cap-01-inset-01.webp")
        precondition(expectThrow { try manifest.verify(parts: missingInsetParts) },
                     "missing inset must fail verification")
        precondition(expectThrow { try manifest.verify(parts: [:]) },
                     "missing part must fail verification")

        // Pre-tile manifests (no "tiles", no per-inset hash) still decode
        // and verify through the compat fields.
        let legacyJSON = """
        {"batchId":"legacy","createdAt":"2026-12-30T00:00:00Z","captures":[{"bytes":13,"codec":"webp","file":"cap-01.webp","height":832,"id":"cap-01","insets":[{"file":"cap-01-inset-01.webp","forPin":1,"rect":[0.38,0.08,0.2,0.12],"scale":2}],"longEdge":1568,"pins":[{"n":1,"text":"legacy pin","x":0.42,"y":0.13}],"sha256":"\(MobileBatchManifest.sha256Hex(tileOne))","width":1568}],"device":"iPhone","version":1}
        """
        let legacy = try MobileBatchManifest.decoded(from: Data(legacyJSON.utf8))
        precondition(legacy.captures[0].tiles == nil && legacy.captures[0].insets[0].sha256 == nil,
                     "legacy manifest should decode without the new fields")
        try legacy.verify(parts: ["cap-01.webp": tileOne, "cap-01-inset-01.webp": insetPart])
        precondition(expectThrow { try legacy.verify(parts: ["cap-01.webp": tileOne]) },
                     "legacy presence-only inset check must still catch a missing part")

        // Batch ids stay stable across the wire.
        precondition(manifest.batchId == decoded.batchId)

        // Sender names carry no personal data and never come back empty.
        let device = MobileBatchManifest.deviceName()
        precondition(["iPhone", "iPad", "Mobile"].contains(device), "got \(device)")
    }

    /// Secret detection across every pattern family, with synthetic
    /// credentials assembled at runtime so no real-looking secret is ever
    /// stored in source. Every matched line is covered by one full-line
    /// box with padding, not a character-count slice.
    static func redactorPatterns() {
        let key = "sk-" + String(repeating: "K", count: 30)
        let token = "ghp_" + String(repeating: "B", count: 30)
        let jwt = "eyJ" + String(repeating: "b", count: 12) + "."
            + String(repeating: "c", count: 12) + "." + String(repeating: "d", count: 12)
        let aws = "AKIA" + String(repeating: "Q", count: 16)
        let lines = [
            MobileSmartRedactor.TextLine(text: "key \(key)", x: 0.1, y: 0.2, width: 0.8, height: 0.02),
            MobileSmartRedactor.TextLine(text: "token \(token)", x: 0.05, y: 0.3, width: 0.9, height: 0.02),
            MobileSmartRedactor.TextLine(text: "jwt \(jwt) aws \(aws)", x: 0, y: 0.4, width: 1, height: 0.02),
        ]
        let redactions = MobileSmartRedactor.redactions(in: lines)
        precondition(redactions.count == lines.count,
                     "one full-line cover per matched line: \(redactions)")
        let kinds = Set(redactions.map(\.kind))
        precondition(kinds.contains(.apiKey) && kinds.contains(.token), "got \(kinds)")

        // Full-line padded coverage: each cover spans its whole line's
        // bounding box, whatever the font's variable widths did to
        // character proportions.
        for (line, cover) in zip(lines, redactions) {
            precondition(cover.x <= line.x + 1e-9 && cover.y <= line.y + 1e-9,
                         "cover must start before the line: \(cover) for \(line)")
            precondition(cover.x + cover.width >= line.x + line.width - 1e-9
                         && cover.y + cover.height >= line.y + line.height - 1e-9,
                         "cover must span the full line box: \(cover) for \(line)")
            precondition(cover.x >= 0 && cover.y >= 0 && cover.x + cover.width <= 1.0000001
                         && cover.y + cover.height <= 1.0000001,
                         "cover must clamp to the unit square: \(cover)")
        }

        // Padding clamps instead of overflowing on a full-width line:
        // 8% width padding clamps to the unit square, and 8% height
        // padding on each side grows a 0.5-high line to 0.54.
        let wide = MobileSmartRedactor.TextLine(text: "wide \(key)", x: 0, y: 0, width: 1, height: 0.5)
        let wideCover = MobileSmartRedactor.redactions(in: [wide]).first
        precondition(wideCover?.x == 0 && wideCover?.y == 0
                     && abs((wideCover?.width ?? 0) - 1) < 1e-9
                     && abs((wideCover?.height ?? 0) - 0.54) < 1e-9,
                     "got \(String(describing: wideCover))")

        // A full-height line clamps the other way: padding stops at the
        // unit square instead of overflowing past the image edge.
        let tall = MobileSmartRedactor.TextLine(text: "tall \(key)", x: 0, y: 0, width: 0.5, height: 1)
        let tallCover = MobileSmartRedactor.redactions(in: [tall]).first
        precondition(tallCover?.x == 0 && tallCover?.y == 0
                     && abs((tallCover?.width ?? 0) - 0.54) < 1e-9
                     && abs((tallCover?.height ?? 0) - 1) < 1e-9,
                     "got \(String(describing: tallCover))")

        // Plain text redacts nothing.
        let clean = MobileSmartRedactor.TextLine(text: "ship the release notes",
                                                 x: 0, y: 0, width: 1, height: 0.02)
        precondition(MobileSmartRedactor.redactions(in: [clean]).isEmpty)

        // Contacts are detected: one cover for the whole line.
        let contact = MobileSmartRedactor.TextLine(
            text: "call +1 555 010 2030 or write to qa@example.com",
            x: 0, y: 0, width: 1, height: 0.02)
        let contactCovers = MobileSmartRedactor.redactions(in: [contact])
        precondition(contactCovers.count == 1, "one cover per line: \(contactCovers)")

        // Kind display names stay user-facing.
        precondition(MobileSmartRedactor.Kind.apiKey.displayName == "API key")
    }

    /// Redaction fails closed: a detection error must stop the export,
    /// never fall back to an empty cover list that would ship unredacted
    /// pixels.
    static func redactionFailClosed() throws {
        do {
            _ = try MobileSmartRedactor.safeRedactions {
                throw NSError(domain: "BetterShotMobileCoreCheck", code: 1)
            }
            preconditionFailure("safeRedactions must fail closed on a detection error")
        } catch let error as MobileSmartRedactor.RedactionError {
            precondition(error == .detectionFailed, "got \(error)")
        }
        precondition(expectThrow {
            _ = try MobileSmartRedactor.safeRedactions {
                throw MobileSmartRedactor.RedactionError.detectionFailed
            }
        }, "the wrapped error must surface as the fail-closed error")

        // The success path passes covers through.
        let key = "sk-" + String(repeating: "K", count: 30)
        let line = MobileSmartRedactor.TextLine(text: "key \(key)",
                                                 x: 0, y: 0, width: 1, height: 0.02)
        let lines = [line]
        let covers = try MobileSmartRedactor.safeRedactions { lines }
        precondition(covers.count == 1 && covers[0].kind == .apiKey, "got \(covers)")
    }

    /// Every Settings toggle reaches the exporter options live: long edge,
    /// OCR, metadata, and auto-redaction are read at export time, so the
    /// preferences control the exporter without a relaunch.
    static func preferencesControlExportOptions() {
        let suiteName = "BetterShotMobileCoreCheck.preferences"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("could not create an isolated defaults suite")
        }
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Unset keys fall back to the shipped defaults.
        var options = MobileAgentPreferences.ExportOptions(defaults: defaults)
        precondition(options == MobileAgentPreferences.ExportOptions(),
                     "unset preferences must keep the defaults: \(options)")

        // Every toggle flips its exporter option.
        defaults.set(2048, forKey: AgentToolkitSettings.longEdgeKey)
        defaults.set(false, forKey: AgentToolkitSettings.includeOCRKey)
        defaults.set(false, forKey: AgentToolkitSettings.includeMetadataKey)
        defaults.set(false, forKey: MobileAgentPreferences.autoRedactKey)
        options = MobileAgentPreferences.ExportOptions(defaults: defaults)
        precondition(options.longEdge == 2048, "long edge: \(options)")
        precondition(!options.includeOCR, "OCR: \(options)")
        precondition(!options.includeMetadata, "metadata: \(options)")
        precondition(!options.autoRedact, "auto-redact: \(options)")
    }

    static func onboardingAndDrawingDefaults() {
        let suiteName = "BetterShotMobileCoreCheck.onboarding"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("could not create an isolated defaults suite")
        }
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let onboardingKey = MobileAgentPreferences.onboardingCompleteKey
        func onboarding() -> AppStorage<Bool> {
            AppStorage(wrappedValue: MobileAgentPreferences.onboardingCompleteDefault, onboardingKey, store: defaults)
        }
        precondition(!onboarding().wrappedValue, "onboarding should appear on first launch")
        onboarding().wrappedValue = true
        precondition(onboarding().wrappedValue, "Skip and Start should persist completion")
        onboarding().wrappedValue = false
        precondition(!onboarding().wrappedValue, "Replay should show onboarding again")

        let pencilKey = MobileAgentPreferences.pencilOnlyKey
        func drawingInput(isPhone: Bool) -> AppStorage<Bool> {
            AppStorage(wrappedValue: MobileAgentPreferences.pencilOnlyDefault(isPhone: isPhone),
                       pencilKey, store: defaults)
        }
        precondition(!drawingInput(isPhone: true).wrappedValue, "iPhone should allow finger drawing")
        precondition(drawingInput(isPhone: false).wrappedValue, "iPad should default to Pencil Only")
        drawingInput(isPhone: true).wrappedValue = true
        precondition(drawingInput(isPhone: true).wrappedValue, "honor an explicit Pencil Only preference")
        drawingInput(isPhone: false).wrappedValue = false
        precondition(!drawingInput(isPhone: false).wrappedValue, "honor an explicit finger input preference")
    }

    static func chunkedHTTPBody() throws {
        let single = try DeckHTTPBody.decodeChunked(Data("4\r\nsent\r\n0\r\n\r\n".utf8))
        precondition(single == Data("sent".utf8))
        let multi = try DeckHTTPBody.decodeChunked(
            Data("2;ext=value\r\nse\r\n2\r\nnt\r\n0\r\nX-Test: done\r\n\r\n".utf8))
        precondition(multi == Data("sent".utf8))
        let partial = try DeckHTTPBody.decodeChunked(Data("4\r\nsent\r\n0\r\n".utf8))
        precondition(partial == nil)
        for malformed in ["nope\r\n", "4\r\nsentXX0\r\n\r\n"] {
            do {
                _ = try DeckHTTPBody.decodeChunked(Data(malformed.utf8))
                preconditionFailure("Accepted malformed chunk framing")
            } catch DeckSendError.malformedResponse {}
        }
    }

    static func proofCardMetrics() {
        let normal = ProofCardMetrics(originalBytes: 11_400_000, compactBytes: 310_000,
                                      width: 1_180, height: 750)
        precondition(normal.percentChange == -97 && normal.visionTokens == 1_180)
        let empty = ProofCardMetrics(originalBytes: 0, compactBytes: 0, width: 0, height: 0)
        precondition(empty.percentChange == nil && empty.visionTokens == 0)
        let larger = ProofCardMetrics(originalBytes: 100, compactBytes: 125, width: 751, height: 1)
        precondition(larger.percentChange == 25 && larger.visionTokens == 2)
        let extreme = ProofCardMetrics(originalBytes: 1, compactBytes: Int.max, width: Int.max, height: Int.max)
        precondition(extreme.percentChange?.isFinite == true && extreme.visionTokens == Int.max)
    }

    static func batchCacheKey() {
        let selection = ["capture-a", "capture-b"]
        let key = BatchCacheKey(selection: selection, target: .generic, options: .init())
        precondition(key == BatchCacheKey(selection: selection, target: .generic, options: .init()))
        precondition(key != BatchCacheKey(selection: selection, target: .claude, options: .init()))
        precondition(key != BatchCacheKey(selection: Array(selection.reversed()), target: .generic, options: .init()))
        for options: MobileAgentPreferences.ExportOptions in [
            .init(longEdge: 2048), .init(includeOCR: false),
            .init(includeMetadata: false), .init(autoRedact: false)
        ] {
            precondition(key != BatchCacheKey(selection: selection, target: .generic, options: options))
        }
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
