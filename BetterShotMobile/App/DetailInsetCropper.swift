import CoreGraphics
import Foundation

/// Geometry for 2x cropped detail insets around numbered voice pins. All
/// coordinates are normalized 0-1 with a top-left origin against the full
/// image, so a pin survives any card size on the receiving deck. Each
/// inset keeps the source aspect ratio: its long edge is `1 / zoom` of the
/// source long edge, so a 2x inset carries the pixels language models need
/// to read small interface text after the parent image hits its long-edge
/// budget.
enum DetailInsetCropper {
    /// Normalized 0-1 rectangle with a top-left origin.
    struct NormalizedRect: Codable, Equatable, Sendable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        /// The wire order the deck receiver expects: `[x, y, w, h]`.
        var values: [Double] { [x, y, width, height] }
    }

    /// A pin's spatial anchor: the normalized center, optionally widened by
    /// a radius so an inset covers the whole callout region it marks.
    struct Pin: Equatable, Sendable {
        let x: Double
        let y: Double
        let radius: Double

        init(x: Double, y: Double, radius: Double = 0) {
            self.x = min(max(x, 0), 1)
            self.y = min(max(y, 0), 1)
            self.radius = min(max(radius, 0), 0.5)
        }
    }

    /// The normalized inset rect for `pin` in a `width / height` source,
    /// zoomed `zoom` times (>= 1) and clamped to the image bounds.
    static func insetRect(for pin: Pin, aspectRatio: Double, zoom: Double = 2) -> NormalizedRect {
        let zoom = max(1, zoom)
        let ratio = min(max(aspectRatio, 0.1), 10)
        // The long edge shrinks by the zoom factor; the short edge follows
        // the source aspect so the crop is never stretched.
        let longEdge = 1 / zoom
        var width: Double
        var height: Double
        if ratio >= 1 {
            width = longEdge
            height = longEdge / ratio
        } else {
            height = longEdge
            width = longEdge * ratio
        }
        // A pin with a radius grows the crop until it covers the callout,
        // capped at the full image.
        let minimum = pin.radius * 2
        if minimum > 0 {
            let scale = min(1 / max(width, height), max(1, minimum / min(width, height)))
            width *= scale
            height *= scale
        }
        return clampedCenteredRect(centerX: pin.x, centerY: pin.y, width: width, height: height)
    }

    /// The rect a pin's radius already covers exactly, for pins dropped on
    /// an existing callout instead of a fresh center point.
    static func rect(around pin: Pin) -> NormalizedRect {
        clampedCenteredRect(centerX: pin.x, centerY: pin.y,
                            width: pin.radius * 2, height: pin.radius * 2)
    }

    /// Centers a rect on a point, then slides it inside the 0-1 bounds
    /// without changing its size, so no detail is lost to clipping.
    static func clampedCenteredRect(centerX: Double, centerY: Double,
                                    width: Double, height: Double) -> NormalizedRect {
        let width = min(max(width, 0), 1)
        let height = min(max(height, 0), 1)
        let x = min(max(centerX - width / 2, 0), 1 - width)
        let y = min(max(centerY - height / 2, 0), 1 - height)
        return NormalizedRect(x: x, y: y, width: width, height: height)
    }

    /// The pixel crop rect for a normalized rect, rounded out to whole
    /// pixels, clamped to the image bounds, and never empty.
    static func pixelRect(for rect: NormalizedRect, pixelsWide: Int, pixelsHigh: Int) -> CGRect {
        let wide = max(1, pixelsWide)
        let high = max(1, pixelsHigh)
        let x = Int((rect.x * Double(wide)).rounded(.down))
        let y = Int((rect.y * Double(high)).rounded(.down))
        let width = Int((rect.width * Double(wide)).rounded(.up))
        let height = Int((rect.height * Double(high)).rounded(.up))
        let clampedX = min(max(x, 0), wide - 1)
        let clampedY = min(max(y, 0), high - 1)
        let clampedWidth = min(max(1, width), wide - clampedX)
        let clampedHeight = min(max(1, height), high - clampedY)
        return CGRect(x: clampedX, y: clampedY, width: clampedWidth, height: clampedHeight)
    }
}
