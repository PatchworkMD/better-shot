import Foundation
import UIKit

/// Builds a deliverable mobile batch: compact Agent Toolkit parts for each
/// capture, numbered Voice Pins with 2x detail insets, optional on-device
/// OCR, and auto-redaction applied before any encoding. Redaction fails
/// closed: if Vision cannot verify its scan, the export throws instead of
/// shipping unredacted pixels. The finished batch feeds the pasteboard
/// writer, the share sheet, and the deck sender, and its manifest verifies
/// every part's sha256 before anything is sent. Encoding runs off the main
/// actor so preparing a large selection never hitches the reel.
enum MobileBatchExporter {
    struct Input {
        let id: String
        let image: UIImage
        let originalBytes: Int
        var pins: [VoicePin]
        let redact: Bool
        let includeOCR: Bool
    }

    struct ExportedCapture {
        let id: String
        let manifestCapture: MobileBatchManifest.Capture
        let pasteItem: AgentCaptureBatch.Item
    }

    struct ExportedBatch: Identifiable {
        let manifest: MobileBatchManifest
        let captures: [ExportedCapture]
        let originalBytes: Int
        let compactBytes: Int
        /// Part file name to part bytes: every tile of every capture plus
        /// its insets.
        let images: [String: Data]
        /// Items ready for the shared multi-item pasteboard writer.
        let pasteItems: [AgentCaptureBatch.Item]

        var batchId: String { manifest.batchId }
        var id: String { batchId }

        var shareItems: [Any] {
            MobileCaptureShare.items(from: pasteItems) { UIImage(data: $0) }
        }
    }

    /// Encodes the whole batch in input order. Order is the paste order and
    /// the deck order. Every ordered tile of a tall capture becomes a part
    /// file — nothing is dropped to `.first` — and every tile and inset is
    /// hashed into the manifest.
    static func export(_ inputs: [Input], target: AgentToolkitSettings.Target,
                       options: MobileAgentPreferences.ExportOptions,
                       tileTallCaptures: Bool = true) async throws -> ExportedBatch? {
        try Task.checkCancellation()
        guard !inputs.isEmpty else { return nil }
        let longEdge = options.longEdge

        var captures: [ExportedCapture] = []
        var manifestCaptures: [MobileBatchManifest.Capture] = []
        var pasteItems: [AgentCaptureBatch.Item] = []
        var images: [String: Data] = [:]
        var totalOriginal = 0
        var totalCompact = 0

        for (index, input) in inputs.enumerated() {
            try Task.checkCancellation()
            let tag = String(format: "cap-%02d", index + 1)

            // Bake any non-upright orientation once so redaction boxes,
            // detail crops, and the raw encoder all see the same displayed
            // pixel grid.
            var working = Self.normalized(input.image)

            // Auto-redaction runs on the raw pixels before any lossy step,
            // and fails closed: a detection failure stops the export.
            if input.redact {
                guard let cgImage = working.cgImage else {
                    throw MobileSmartRedactor.RedactionError.detectionFailed
                }
                let covers = try MobileSmartRedactor.safeRedactions {
                    try MobileSmartRedactor.detectSecretLines(in: cgImage)
                }
                if !covers.isEmpty {
                    working = Self.applyingRedactions(working, covers)
                }
            }

            try Task.checkCancellation()
            guard let sourceImage = working.cgImage,
                  let result = try? AgentImageEncoder.encode(sourceImage, longEdge: longEdge, target: target,
                                                              tileTallCaptures: tileTallCaptures),
                  let firstTile = result.parts.first else { continue }

            // Every ordered tile becomes a part file: the first keeps the
            // capture's own name, later tiles append their index, so tall
            // scroll captures never lose content to `.first`.
            var tileEntries: [(part: AgentImageEncoder.Part, file: String)] = []
            for (partIndex, part) in result.parts.enumerated() {
                let file = partIndex == 0
                    ? "\(tag).\(Self.fileExtension(for: part.type))"
                    : String(format: "%@-tile-%02d.%@", tag, partIndex + 1,
                             Self.fileExtension(for: part.type))
                tileEntries.append((part, file))
            }
            let parentFile = tileEntries[0].file
            let pixelsWide = working.cgImage?.width ?? Int(working.size.width)
            let pixelsHigh = working.cgImage?.height ?? Int(working.size.height)

            // Detail insets: full-resolution crops around each pin, in pin
            // order, so tiny interface text stays legible after the long
            // edge cap. Insets paste after their parent image.
            var insetParts: [AgentImageEncoder.Part] = []
            var insets: [MobileBatchManifest.Inset] = []
            for pin in input.pins {
                guard let insetRect = pin.insetRect,
                      let crop = Self.crop(working, to: insetRect),
                      let cropImage = crop.cgImage,
                      let cropResult = try? AgentImageEncoder.encode(cropImage, longEdge: nil, target: target),
                      let cropPart = cropResult.parts.first else { continue }
                let insetFile = String(format: "%@-inset-%02d.%@",
                                        tag, pin.n, Self.fileExtension(for: cropPart.type))
                insetParts.append(cropPart)
                insets.append(MobileBatchManifest.Inset(forPin: pin.n, rect: insetRect.values,
                                                        scale: 2, file: insetFile,
                                                        codec: Self.codecName(for: cropPart.type),
                                                        bytes: cropPart.bytes.count,
                                                        sha256: MobileBatchManifest.sha256Hex(cropPart.bytes)))
            }

            // Markdown context: OCR summary first, then numbered pins in
            // speaking order.
            let pins = input.pins.map { pin in
                let text = input.redact ? MobileSmartRedactor.redactedText(pin.text) : pin.text
                return MobileBatchManifest.Pin(n: pin.n, x: pin.x, y: pin.y, text: text)
            }
            var lines: [String] = []
            if input.includeOCR {
                let recognized = (try? AgentOCRRecognizer.recognize(firstTile.bytes)) ?? ""
                let text = input.redact ? MobileSmartRedactor.redactedText(recognized) : recognized
                if !text.isEmpty { lines.append(text) }
            }
            for pin in pins where !pin.text.isEmpty {
                lines.append("\(pin.n). \(pin.text)")
            }
            let markdown = lines.joined(separator: "\n")

            var orderedParts = result.parts
            orderedParts.append(contentsOf: insetParts)
            for entry in tileEntries {
                images[entry.file] = entry.part.bytes
                totalCompact += entry.part.bytes.count
            }
            for (part, inset) in zip(insetParts, insets) {
                images[inset.file] = part.bytes
                totalCompact += part.bytes.count
            }
            totalOriginal += input.originalBytes

            let pasteCapture = AgentCaptureBatch.Capture(
                image: .init(parts: orderedParts,
                             originalBytes: input.originalBytes,
                             skippedParts: result.skippedParts),
                text: markdown)
            let manifestCapture = MobileBatchManifest.Capture(
                id: tag,
                file: parentFile,
                codec: Self.codecName(for: firstTile.type),
                width: pixelsWide,
                height: pixelsHigh,
                bytes: firstTile.bytes.count,
                sha256: MobileBatchManifest.sha256Hex(firstTile.bytes),
                longEdge: longEdge,
                tiles: tileEntries.map { entry in
                    MobileBatchManifest.Tile(file: entry.file,
                                             codec: Self.codecName(for: entry.part.type),
                                             bytes: entry.part.bytes.count,
                                             sha256: MobileBatchManifest.sha256Hex(entry.part.bytes))
                },
                pins: pins,
                insets: insets)
            manifestCaptures.append(manifestCapture)
            captures.append(ExportedCapture(id: input.id,
                                             manifestCapture: manifestCapture,
                                             pasteItem: .capture(pasteCapture)))
            pasteItems.append(.capture(pasteCapture))
        }

        guard !manifestCaptures.isEmpty else { return nil }
        let manifest = MobileBatchManifest(device: MobileBatchManifest.deviceName(),
                                            captures: manifestCaptures)
        return ExportedBatch(manifest: manifest, captures: captures,
                             originalBytes: totalOriginal, compactBytes: totalCompact,
                             images: images, pasteItems: pasteItems)
    }
}

extension MobileBatchExporter {
    /// Bakes a non-upright orientation into upright pixels once, matching
    /// the displayed grid that redaction and inset coordinates use.
    nonisolated private static func normalized(_ image: UIImage) -> UIImage {
        guard image.imageOrientation != .up else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(at: .zero)
        }
    }

    /// Draws solid boxes over every secret before the first lossy encode.
    /// Solid coverage instead of blur: a blur can bleed recognizable edges
    /// of short strings, and redaction must never leak.
    nonisolated static func applyingRedactions(_ image: UIImage,
                                                _ redactions: [MobileSmartRedactor.Redaction]) -> UIImage {
        guard !redactions.isEmpty else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.image { context in
            image.draw(at: .zero)
            context.cgContext.setFillColor(UIColor.black.cgColor)
            for redaction in redactions {
                let rect = CGRect(x: redaction.x * image.size.width,
                                  y: redaction.y * image.size.height,
                                  width: redaction.width * image.size.width,
                                  height: redaction.height * image.size.height)
                context.cgContext.fill(rect)
            }
        }
    }

    /// Crops a full-resolution image to a normalized rect.
    nonisolated static func crop(_ image: UIImage, to rect: DetailInsetCropper.NormalizedRect) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        let pixelRect = DetailInsetCropper.pixelRect(for: rect, pixelsWide: cgImage.width,
                                                     pixelsHigh: cgImage.height)
        guard let cropped = cgImage.cropping(to: pixelRect) else { return nil }
        return UIImage(cgImage: cropped)
    }

    nonisolated static func fileExtension(for type: String) -> String {
        switch type {
        case "public.png": "png"
        case "public.jpeg", "public.jpg": "jpg"
        case "org.webp": "webp"
        case "public.heic": "heic"
        default: "img"
        }
    }

    nonisolated static func codecName(for type: String) -> String {
        switch type {
        case "public.png": "png"
        case "public.jpeg", "public.jpg": "jpeg"
        case "org.webp": "webp"
        case "public.heic": "heic"
        default: "image"
        }
    }
}
