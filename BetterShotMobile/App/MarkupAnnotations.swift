import CoreGraphics
import Foundation

/// Vector markup beyond PencilKit ink: smart arrows, circles, and redaction
/// boxes, stored in normalized 0-1 coordinates (top-left origin) so markup
/// survives any render size, and rendered at full resolution on export.
enum MarkupAnnotations {
    /// A straight arrow from one normalized point to another.
    struct Arrow: Codable, Equatable, Sendable {
        var from: CGPoint
        var to: CGPoint
    }

    /// A circle whose radius is normalized against the image's short side.
    struct Circle: Codable, Equatable, Sendable {
        var center: CGPoint
        var radius: Double
    }

    /// A solid redaction box covering its normalized rect.
    struct Redaction: Codable, Equatable, Sendable {
        var rect: CGRect
    }

    enum Shape: Codable, Equatable, Sendable {
        case arrow(Arrow)
        case circle(Circle)
        case redaction(Redaction)
    }

    /// Clamps a normalized coordinate to the unit square [0, 1].
    static func clampedPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
    }

    /// Builds a normalized top-left rect between two clamped unit points.
    static func clampedUnitRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        let p1 = clampedPoint(a)
        let p2 = clampedPoint(b)
        return CGRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y),
                      width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
    }

    /// Draws shapes into a CGContext at full resolution. Coordinates are
    /// normalized 0-1 (top-left origin); `scale` is the coordinate-space
    /// scale factor (e.g. `image.scale` when rendering in points, `1` when
    /// rendering directly in native pixels) so minimum stroke and arrowhead
    /// floors stay strictly scale-invariant between preview and export.
    static func render(annotations: [Shape], in context: CGContext,
                       pixelsWide: Double, pixelsHigh: Double,
                       scale: Double = 1) {
        let resolvedScale = scale > 0 ? scale : 1
        let stroke = max(4 / resolvedScale, pixelsWide * 0.004)
        for shape in annotations {
            switch shape {
            case .arrow(let arrow):
                let from = CGPoint(x: arrow.from.x * pixelsWide, y: arrow.from.y * pixelsHigh)
                let to = CGPoint(x: arrow.to.x * pixelsWide, y: arrow.to.y * pixelsHigh)
                context.setStrokeColor(CGColor(red: 1, green: 0.23, blue: 0.19, alpha: 1))
                context.setLineWidth(stroke)
                context.setLineCap(.round)
                context.move(to: from)
                context.addLine(to: to)
                context.strokePath()
                let head = max(stroke * 3, 12 / resolvedScale)
                let angle = atan2(to.y - from.y, to.x - from.x)
                for spread in [Double.pi * 0.75, -Double.pi * 0.75] {
                    let tip = CGPoint(x: to.x + cos(angle + spread) * head,
                                      y: to.y + sin(angle + spread) * head)
                    context.move(to: to)
                    context.addLine(to: tip)
                }
                context.strokePath()
            case .circle(let circle):
                let shortSide = min(pixelsWide, pixelsHigh)
                let radius = circle.radius * shortSide
                let rect = CGRect(x: circle.center.x * pixelsWide - radius,
                                  y: circle.center.y * pixelsHigh - radius,
                                  width: radius * 2, height: radius * 2)
                context.setStrokeColor(CGColor(red: 1, green: 0.23, blue: 0.19, alpha: 1))
                context.setLineWidth(stroke)
                context.strokeEllipse(in: rect)
            case .redaction(let redaction):
                let rect = CGRect(x: redaction.rect.minX * pixelsWide,
                                  y: redaction.rect.minY * pixelsHigh,
                                  width: redaction.rect.width * pixelsWide,
                                  height: redaction.rect.height * pixelsHigh)
                context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
                context.fill(rect)
            }
        }
    }
}

/// One numbered voice pin attached to a capture, placed in speaking order.
/// Coordinates are normalized 0-1 with a top-left origin; the inset rect is
/// generated at creation so every pin carries a 2x cropped detail inset
/// with matching aspect ratio.
struct VoicePin: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let n: Int
    let x: Double
    let y: Double
    var text: String
    var insetRect: DetailInsetCropper.NormalizedRect?

    init(n: Int, x: Double, y: Double, radius: Double = 0, text: String = "") {
        self.id = UUID()
        self.n = max(1, n)
        self.x = x
        self.y = y
        self.text = text
        self.insetRect = DetailInsetCropper.insetRect(for: .init(x: x, y: y, radius: radius))
    }
}
