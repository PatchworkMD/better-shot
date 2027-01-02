import CoreGraphics
import Foundation
import ImageIO
import Network
import os
import SwiftUI
import UniformTypeIdentifiers

@main
struct BetterShotMobileCoreCheck {
    static func main() async throws {
        detailInsetCropper()
        try committedShapeRendering()
        wysiwygCoordinateSpaceParity()
        preparedShareItems()
        try await deckConnectionReadiness()
        try manifestIntegrity()
        redactorPatterns()
        try redactionFailClosed()
        preferencesControlExportOptions()
        onboardingAndDrawingDefaults()
        try agentToolkitShim()
        try chunkedHTTPBody()
        proofCardMetrics()
        batchCacheKey()
        relayURLValidation()
        print("PASS inset math, committed shapes, WYSIWYG shape parity, share context, deck connection deadlines and cancellation, manifest integrity, fail-closed redaction, export preferences, onboarding, drawing defaults, Agent Toolkit, HTTP decoding, Proof Cards, batch cache invalidation, and relay URL validation")
    }

    /// Detail insets: bounds clamping, aspect-keeping 2x zoom crops, and
    /// normalized-to-pixel mapping.
    static func detailInsetCropper() {
        // A centered pin in a 1568x832 landscape capture keeps the source
        // aspect: the long edge halves at 2x zoom.
        let rect = DetailInsetCropper.insetRect(for: .init(x: 0.5, y: 0.5), zoom: 2)
        let landscape = DetailInsetCropper.pixelRect(for: rect, pixelsWide: 1568, pixelsHigh: 832)
        precondition(landscape == CGRect(x: 392, y: 208, width: 784, height: 416))
        let portrait = DetailInsetCropper.pixelRect(for: rect, pixelsWide: 1000, pixelsHigh: 2000)
        precondition(portrait == CGRect(x: 250, y: 500, width: 500, height: 1000),
                     "2x portrait inset must preserve the source aspect ratio: \(portrait)")

        // Edge pins slide the crop inside the image instead of clipping it.
        let corner = DetailInsetCropper.insetRect(for: .init(x: 0.02, y: 0.05), zoom: 2)
        precondition(corner.x == 0 && corner.y == 0, "got \(corner)")
        precondition(abs(corner.width - 0.5) < 1e-9, "got \(corner.width)")

        // Pin anchors themselves clamp to the unit square.
        let wild = DetailInsetCropper.Pin(x: -3, y: 9)
        precondition(wild.x == 0 && wild.y == 1, "got \(wild)")
        let edge = DetailInsetCropper.insetRect(for: wild)
        let edgePixels = DetailInsetCropper.pixelRect(for: edge, pixelsWide: 1000, pixelsHigh: 2000)
        precondition(edgePixels == CGRect(x: 0, y: 1000, width: 500, height: 1000))

        // A pin with a radius grows the inset until it covers the callout.
        let wide = DetailInsetCropper.insetRect(for: .init(x: 0.5, y: 0.5, radius: 0.3), zoom: 4)
        precondition(wide.width >= 0.6 - 1e-9 && wide.height >= 0.6 - 1e-9, "got \(wide)")

        // Voice pins carry their inset from creation, matched to the image.
        let pin = VoicePin(n: 1, x: 0.42, y: 0.13)
        precondition(pin.insetRect != nil)
        precondition(pin.n == 1 && abs(pin.x - 0.42) < 1e-9 && abs(pin.y - 0.13) < 1e-9)
    }

    static func committedShapeRendering() throws {
        let shapes: [MarkupAnnotations.Shape] = [
            .arrow(.init(from: CGPoint(x: 0.10, y: 0.10), to: CGPoint(x: 0.65, y: 0.10))),
            .circle(.init(center: CGPoint(x: 0.65, y: 0.55), radius: 0.15)),
            .redaction(.init(rect: CGRect(x: 0.10, y: 0.75, width: 0.30, height: 0.15)))
        ]
        // Drag clamping used by both live preview and committed annotations.
        precondition(MarkupAnnotations.clampedPoint(CGPoint(x: -0.25, y: 1.4)) == CGPoint(x: 0, y: 1))
        let clampedRect = MarkupAnnotations.clampedUnitRect(from: CGPoint(x: 1.3, y: 0.8),
                                                            to: CGPoint(x: 0.4, y: -0.1))
        precondition(abs(clampedRect.minX - 0.4) < 1e-9 && abs(clampedRect.minY) < 1e-9
                     && abs(clampedRect.width - 0.6) < 1e-9 && abs(clampedRect.height - 0.8) < 1e-9,
                     "clamped unit rect mismatch: \(clampedRect)")
        let data = try JSONEncoder().encode(shapes)
        let decoded = try JSONDecoder().decode([MarkupAnnotations.Shape].self, from: data)
        precondition(decoded == shapes)

        // The canvas and export use this renderer in top-left coordinates.
        // Check the same committed shapes at two non-square resolutions.
        for width in [200, 400] {
            let height = width * 2
            let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            guard let context = CGContext(data: nil, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo),
                  let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else {
                preconditionFailure("Unable to create shape test bitmap")
            }
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            let frame = CGRect(x: 0, y: 0, width: width, height: height)
            func render(_ annotations: [MarkupAnnotations.Shape]) {
                context.clear(frame)
                MarkupAnnotations.render(annotations: annotations, in: context,
                                         pixelsWide: Double(width), pixelsHigh: Double(height))
            }
            func pixel(_ x: Int, _ y: Int) -> [UInt8] {
                let offset = y * context.bytesPerRow + x * 4
                return Array(UnsafeBufferPointer(start: pixels + offset, count: 4))
            }
            let arrowX = width * 65 / 100
            let arrowY = height / 10
            let circleY = height * 55 / 100
            let radius = width * 15 / 100
            let boxX = width / 4
            let boxY = height * 82 / 100

            render(decoded)
            precondition(pixel(width / 3, arrowY)[3] == 255, "Missing arrow shaft")
            precondition(pixel(arrowX - 7, arrowY + 7)[3] > 0, "Missing arrowhead")
            precondition(pixel(arrowX, circleY - radius)[3] == 255, "Wrong short-side circle radius")
            precondition(pixel(arrowX + radius, circleY)[3] == 255)
            precondition(pixel(arrowX, circleY)[3] == 0, "The circle should be hollow")
            precondition(pixel(boxX, boxY) == [0, 0, 0, 255], "Redaction must be opaque black")

            render(Array(decoded.dropLast()))
            precondition(pixel(boxX, boxY)[3] == 0 && pixel(width / 3, arrowY)[3] == 255)
            render([])
            precondition(pixel(width / 3, arrowY)[3] == 0)
        }
    }

    /// 1:1 WYSIWYG parity between point-space preview (390x844 @ 3x) and
    /// native pixel export (1170x2532 @ 1x) for arrows, circles, and redactions.
    static func wysiwygCoordinateSpaceParity() {
        let arrow = MarkupAnnotations.Shape.arrow(.init(from: CGPoint(x: 0.10, y: 0.10),
                                                        to: CGPoint(x: 0.65, y: 0.10)))
        let circle = MarkupAnnotations.Shape.circle(.init(center: CGPoint(x: 0.65, y: 0.55),
                                                          radius: 0.15))
        let redaction = MarkupAnnotations.Shape.redaction(.init(rect: CGRect(x: 0.10, y: 0.75,
                                                                           width: 0.30, height: 0.15)))

        func renderBitmap(backingWidth: Int, backingHeight: Int, ctmScale: Double,
                          logicalWidth: Double, logicalHeight: Double, renderScale: Double,
                          shapes: [MarkupAnnotations.Shape]) -> [UInt8] {
            let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            guard let context = CGContext(data: nil, width: backingWidth, height: backingHeight,
                                          bitsPerComponent: 8, bytesPerRow: backingWidth * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo),
                  let data = context.data?.assumingMemoryBound(to: UInt8.self) else {
                preconditionFailure("Unable to create WYSIWYG parity bitmap")
            }
            context.clear(CGRect(x: 0, y: 0, width: backingWidth, height: backingHeight))
            context.translateBy(x: 0, y: CGFloat(backingHeight))
            context.scaleBy(x: ctmScale, y: -ctmScale)
            MarkupAnnotations.render(annotations: shapes, in: context,
                                     pixelsWide: logicalWidth, pixelsHigh: logicalHeight,
                                     scale: renderScale)
            return Array(UnsafeBufferPointer(start: data, count: backingHeight * context.bytesPerRow))
        }

        func alpha(in buffer: [UInt8], width: Int, x: Int, y: Int) -> UInt8 {
            buffer[(y * width + x) * 4 + 3]
        }

        // Compare each shape family and the combined stack between 390x844 @ 3x
        // point preview (CTM 3x, scale 3) and 1170x2532 @ 1x pixel export (CTM 1x, scale 1),
        // and verify unscaled 390x844 (scale 1) diverges with a 12px stroke vs 4.68px.
        for shapes in [[arrow], [circle], [redaction], [arrow, circle, redaction]] {
            let exportPixels = renderBitmap(backingWidth: 1170, backingHeight: 2532, ctmScale: 1,
                                            logicalWidth: 1170, logicalHeight: 2532, renderScale: 1,
                                            shapes: shapes)
            let preview3xPixels = renderBitmap(backingWidth: 1170, backingHeight: 2532, ctmScale: 3,
                                               logicalWidth: 390, logicalHeight: 844, renderScale: 3,
                                               shapes: shapes)
            precondition(preview3xPixels == exportPixels,
                         "390x844 @ 3x preview and 1170x2532 @ 1x export must be pixel-identical")

            if shapes.contains(arrow) {
                let preview1xPixels = renderBitmap(backingWidth: 1170, backingHeight: 2532, ctmScale: 3,
                                                   logicalWidth: 390, logicalHeight: 844, renderScale: 1,
                                                   shapes: shapes)
                precondition(preview1xPixels != exportPixels,
                             "Unscaled 390x844 @ 1x preview must diverge from 1170x2532 export")
                let shaftX = 350
                let shaftY = Int((0.10 * 2532.0).rounded())
                precondition(alpha(in: exportPixels, width: 1170, x: shaftX, y: shaftY) == 255)
                precondition(alpha(in: exportPixels, width: 1170, x: shaftX, y: shaftY + 4) == 0,
                             "4.68px export stroke must not spill 4px from shaft center")
                precondition(alpha(in: preview3xPixels, width: 1170, x: shaftX, y: shaftY + 4) == 0,
                             "390x844 @ 3x preview stroke must match 4.68px export")
                precondition(alpha(in: preview1xPixels, width: 1170, x: shaftX, y: shaftY + 4) == 255,
                             "Unscaled 390x844 @ 1x preview inflates stroke to 12px on 3x canvas")
            }

            if shapes.contains(circle) {
                let preview1xPixels = renderBitmap(backingWidth: 1170, backingHeight: 2532, ctmScale: 3,
                                                   logicalWidth: 390, logicalHeight: 844, renderScale: 1,
                                                   shapes: shapes)
                let ringTopX = Int((0.65 * 1170.0).rounded())
                let ringTopY = Int((0.55 * 2532.0 - 0.15 * 1170.0).rounded())
                precondition(alpha(in: exportPixels, width: 1170, x: ringTopX, y: ringTopY) == 255)
                precondition(alpha(in: exportPixels, width: 1170, x: ringTopX, y: ringTopY + 4) == 0)
                precondition(alpha(in: preview3xPixels, width: 1170, x: ringTopX, y: ringTopY + 4) == 0)
                precondition(alpha(in: preview1xPixels, width: 1170, x: ringTopX, y: ringTopY + 4) == 255)
            }
        }

        // Minimum floor parity: when the 4px floor triggers (e.g. 200x400 @ 3x vs 600x1200 @ 1x),
        // scaling the floor keeps preview and export identical as well.
        let smallExport = renderBitmap(backingWidth: 600, backingHeight: 1200, ctmScale: 1,
                                       logicalWidth: 600, logicalHeight: 1200, renderScale: 1,
                                       shapes: [arrow, circle, redaction])
        let smallPreview3x = renderBitmap(backingWidth: 600, backingHeight: 1200, ctmScale: 3,
                                          logicalWidth: 200, logicalHeight: 400, renderScale: 3,
                                          shapes: [arrow, circle, redaction])
        precondition(smallPreview3x == smallExport,
                     "200x400 @ 3x preview and 600x1200 @ 1x export must keep floor parity")
    }

    static func preparedShareItems() {
        let first = Data([1])
        let inset = Data([2])
        let context = "OCR: Settings\n1. Open this panel"
        let image = AgentImageEncoder.Result(parts: [.init(bytes: first, type: "public.png"),
                                                      .init(bytes: inset, type: "public.png")],
                                             originalBytes: 20, skippedParts: 0)
        let items = MobileCaptureShare.items(from: [.capture(.init(image: image, text: context))]) { $0 }
        precondition(items.count == 3 && items[0] as? Data == first && items[1] as? Data == inset)
        precondition(items[2] as? String == context, "Share lost OCR or the numbered Voice Pin")

        let blank = AgentCaptureBatch.Item.capture(.init(image: image, text: " \n"))
        precondition(MobileCaptureShare.items(from: [blank]) { $0 }.count == 2)
        let text = MobileSmartRedactor.redactedText("1. Open this panel\n2. Contact test@example.invalid")
        let batch = MobileCaptureShare.items(from: [blank, .capture(.init(image: image, text: text))]) { $0 }
        precondition(batch.count == 5 && batch.last as? String == "## Capture 2\n\n1. Open this panel\n[Redacted]")
    }

    static func deckConnectionReadiness() async throws {
        try await DeckConnection.waitUntilReady(timeout: 1, cancel: {
            preconditionFailure("A ready connection must stay open")
        }) { _, update in
            update(.preparing)
            update(.ready)
            update(.cancelled)
        }

        for state in [NWConnection.State.waiting(.posix(.ENETUNREACH)), .failed(.posix(.ECONNREFUSED))] {
            let cancellations = OSAllocatedUnfairLock(initialState: 0)
            do {
                try await DeckConnection.waitUntilReady(timeout: 1, cancel: {
                    cancellations.withLock { $0 += 1 }
                }) { _, update in
                    update(state)
                    update(.ready)
                }
                preconditionFailure("An unreachable deck must fail before becoming ready")
            } catch is NWError {
                precondition(cancellations.withLock { $0 } == 1)
            }
        }

        let timeouts = OSAllocatedUnfairLock(initialState: 0)
        do {
            try await DeckConnection.waitUntilReady(timeout: 0.01, cancel: {
                timeouts.withLock { $0 += 1 }
            }) { _, _ in }
            preconditionFailure("A silent connection must time out")
        } catch DeckSendError.timeout {
            precondition(timeouts.withLock { $0 } == 1)
        }

        let started = AsyncStream<Void>.makeStream()
        let cancellations = OSAllocatedUnfairLock(initialState: 0)
        let attempt = Task {
            try await DeckConnection.waitUntilReady(timeout: 1, cancel: {
                cancellations.withLock { $0 += 1 }
            }) { _, _ in
                started.continuation.finish()
            }
        }
        var events = started.stream.makeAsyncIterator()
        _ = await events.next()
        attempt.cancel()
        do {
            try await attempt.value
            preconditionFailure("Cancelling the task must release the waiter")
        } catch is CancellationError {
            precondition(cancellations.withLock { $0 } == 1)
        }

        let alreadyCancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await DeckConnection.waitUntilReady(timeout: 1, cancel: {}) { _, _ in
                preconditionFailure("An already cancelled task must not start a connection")
            }
        }
        do {
            try await alreadyCancelled.value
            preconditionFailure("An already cancelled task must throw")
        } catch is CancellationError {}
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

    static func relayURLValidation() {
        precondition(MobileAgentPreferences.validatedRelayURL("") == nil)
        precondition(MobileAgentPreferences.validatedRelayURL("   ") == nil)
        precondition(MobileAgentPreferences.validatedRelayURL("relay.example.invalid/v1/batch") == nil)
        precondition(MobileAgentPreferences.validatedRelayURL("ftp://relay.example.invalid/v1/batch") == nil)
        precondition(MobileAgentPreferences.validatedRelayURL("https://") == nil)
        precondition(MobileAgentPreferences.validatedRelayURL("  https://relay.example.invalid/v1/batch  ")?
            .absoluteString == "https://relay.example.invalid/v1/batch")
        precondition(MobileAgentPreferences.validatedRelayURL("http://127.0.0.1:8080/v1/batch")?
            .absoluteString == "http://127.0.0.1:8080/v1/batch")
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
