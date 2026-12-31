import UIKit
import UniformTypeIdentifiers

@MainActor
enum ProofCardRenderer {
    enum RenderingError: Error {
        case missingImage
    }

    static func shareItems(for inputs: [MobileBatchExporter.Input], target: AgentToolkitSettings.Target,
                           options: MobileAgentPreferences.ExportOptions,
                           showWordmark: Bool = false) async throws -> [ProofCardPNG] {
        let redactedInputs = inputs.map {
            MobileBatchExporter.Input(id: $0.id, image: $0.image, originalBytes: $0.originalBytes,
                                      pins: $0.pins, redact: true, includeOCR: false)
        }
        guard let batch = try await MobileBatchExporter.export(redactedInputs, target: target,
                                                                options: options, tileTallCaptures: false),
              batch.captures.count == inputs.count else {
            throw RenderingError.missingImage
        }
        try batch.manifest.verify(parts: batch.images)
        return try zip(batch.captures, inputs).map { exported, input in
            let capture = exported.manifestCapture
            guard let bytes = batch.images[capture.file],
                  let preview = UIImage(data: bytes), let pixels = preview.cgImage else {
                throw RenderingError.missingImage
            }
            let detail: UIImage?
            if let inset = capture.insets.first {
                detail = batch.images[inset.file].flatMap { UIImage(data: $0) }
            } else {
                guard !input.pins.contains(where: { $0.insetRect != nil }) else {
                    throw RenderingError.missingImage
                }
                let center = DetailInsetCropper.clampedCenteredRect(centerX: 0.5, centerY: 0.5,
                                                                    width: 0.5, height: 0.5)
                detail = MobileBatchExporter.crop(preview, to: center)
            }
            guard let detail else { throw RenderingError.missingImage }
            let metrics = ProofCardMetrics(originalBytes: input.originalBytes, compactBytes: bytes.count,
                                           width: pixels.width, height: pixels.height)
            return ProofCardPNG(data: render(preview: preview, detail: detail, metrics: metrics,
                                             showWordmark: showWordmark))
        }
    }

    private static func render(preview: UIImage, detail: UIImage, metrics: ProofCardMetrics,
                               showWordmark: Bool) -> Data {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { context in
            let ink = UIColor(red: 0.11, green: 0.15, blue: 0.14, alpha: 1)
            let muted = UIColor(red: 0.29, green: 0.34, blue: 0.31, alpha: 1)
            UIColor(red: 0.97, green: 0.96, blue: 0.93, alpha: 1).setFill()
            context.fill(bounds)
            text("Proof Card", at: CGPoint(x: 64, y: 48), font: .systemFont(ofSize: 64, weight: .bold), color: ink)
            if showWordmark {
                text("BetterShot", at: CGPoint(x: 1002, y: 70), font: .systemFont(ofSize: 24, weight: .medium), color: muted)
            }
            panel(preview, title: "Redacted compact preview", x: 64, color: muted)
            panel(detail, title: "2× detail", x: 616, color: muted)
            muted.setFill()
            context.fill(CGRect(x: 64, y: 722, width: 1072, height: 1))
            text("Savings Receipt", at: CGPoint(x: 64, y: 750),
                 font: .systemFont(ofSize: 25, weight: .semibold), color: muted)
            text(metrics.receipt, at: CGPoint(x: 64, y: 792),
                 font: .monospacedDigitSystemFont(ofSize: 34, weight: .semibold), color: ink)
        }
    }

    private static func panel(_ image: UIImage, title: String, x: CGFloat, color: UIColor) {
        text(title, at: CGPoint(x: x, y: 158), font: .systemFont(ofSize: 25, weight: .semibold), color: color)
        let frame = CGRect(x: x, y: 204, width: 520, height: 480)
        UIColor.white.setFill()
        UIBezierPath(roundedRect: frame, cornerRadius: 16).fill()
        let scale = min(488 / image.size.width, 448 / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                              width: size.width, height: size.height))
    }

    private static func text(_ text: String, at point: CGPoint, font: UIFont, color: UIColor) {
        (text as NSString).draw(at: point, withAttributes: [.font: font, .foregroundColor: color])
    }
}

final class ProofCardPNG: NSObject, UIActivityItemSource {
    let data: Data

    init(data: Data) {
        self.data = data
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        data
    }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        data
    }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                dataTypeIdentifierForActivityType activityType: UIActivity.ActivityType?) -> String {
        UTType.png.identifier
    }
}
