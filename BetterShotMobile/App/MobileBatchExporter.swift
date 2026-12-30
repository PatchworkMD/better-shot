import Foundation
import UIKit

/// Builds a deliverable mobile batch: compact Agent Toolkit parts for each
/// capture, numbered Voice Pins with 2x detail insets, optional on-device
/// OCR, and auto-redaction applied before any encoding. The finished batch
/// feeds the pasteboard writer, the share sheet, and the deck sender, and
/// its manifest verifies every part's sha256 before anything is sent.
/// Encoding runs off the main actor so preparing a large selection never
/// hitches the reel.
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
        /// Part file name to part bytes: parent images and insets.
        let images: [String: Data]
        /// Items ready for the shared multi-item pasteboard writer.
        let pasteItems: [AgentCaptureBatch.Item]

        var batchId: String { manifest.batchId }
        var id: String { batchId }
    }

    /// Encodes the whole batch in input order. Order is the paste order and
    /// the deck order.
    static func export(_ inputs: [Input], target: AgentToolkitSettings.Target,
                       longEdge: Int = AgentToolkitSettings.defaultLongEdge) async -> ExportedBatch? {
        guard !inputs.isEmpty else { return nil }

        var captures: [ExportedCapture] = []
        var manifestCaptures: [MobileBatchManifest.Capture] = []
        var pasteItems: [AgentCaptureBatch.Item] = []
        var images: [String: Data] = [:]
        var totalOriginal = 0
        var totalCompact = 0

        for (index, input) in inputs.enumerated() {
            let tag = String(format: "cap-%02d", index + 1)

            // Auto-redaction runs on the raw pixels before any lossy step.
            var working = input.image
            if input.redact, let cgImage = working.cgImage {
                let secretLines = (try? MobileSmartRedactor.detectSecretLines(in: cgImage)) ?? []
                if !secretLines.isEmpty {
                    working = Self.applyingRedactions(working, redactions(in: secretLines))
                }
            }

            guard let sourceData = working.jpegData(compressionQuality: 0.95) ?? working.pngData(),
                  let result = try? AgentImageEncoder.encode(sourceData, longEdge: longEdge, target: target),
                  let parent = result.parts.first else { continue }

            let parentFile = "\(tag).\(Self.fileExtension(for: parent.type))"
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
                      let cropData = crop.jpegData(compressionQuality: 0.95) ?? crop.pngData(),
                      let cropResult = try? AgentImageEncoder.encode(cropData, longEdge: nil, target: target),
                      let cropPart = cropResult.parts.first else { continue }
                let insetFile = String(format: "%@-inset-%02d.%@",
                                       tag, pin.n, Self.fileExtension(for: cropPart.type))
                insetParts.append(cropPart)
                insets.append(MobileBatchManifest.Inset(forPin: pin.n, rect: insetRect.values,
                                                        scale: 2, file: insetFile))
            }

            // Markdown context: OCR summary first, then numbered pins in
            // speaking order.
            var lines: [String] = []
            if input.includeOCR {
                let recognized = (try? AgentOCRRecognizer.recognize(parent.bytes)) ?? ""
                if !recognized.isEmpty { lines.append(recognized) }
            }
            for pin in input.pins where !pin.text.isEmpty {
                lines.append("\(pin.n). \(pin.text)")
            }
            let markdown = lines.joined(separator: "\n")

            var orderedParts = result.parts
            orderedParts.append(contentsOf: insetParts)
            for (part, file) in [(parent, parentFile)] + Array(zip(insetParts, insets.map(\.file))) {
                images[file] = part.bytes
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
                codec: Self.codecName(for: parent.type),
                width: pixelsWide,
                height: pixelsHigh,
                bytes: parent.bytes.count,
                sha256: MobileBatchManifest.sha256Hex(parent.bytes),
                longEdge: longEdge,
                pins: input.pins.map { MobileBatchManifest.Pin(n: $0.n, x: $0.x, y: $0.y, text: $0.text) },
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
    /// Redaction rects from recognized secret lines, converted into the
    /// renderer's rect type.
    nonisolated static func redactions(in lines: [MobileSmartRedactor.TextLine]) -> [MobileSmartRedactor.Redaction] {
        MobileSmartRedactor.redactions(in: lines)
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
