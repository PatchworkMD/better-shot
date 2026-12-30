import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Encodes compact, metadata-free image copies for Agent Toolkit paste
/// targets. Orientation is baked into sRGB pixels while EXIF, GPS, and XMP
/// are dropped, smaller sources are never upscaled, and tall scroll captures
/// are split into ordered vertical tiles with overlap plus an explicit
/// truncation count instead of silent drops.
enum AgentImageEncoder {
    struct Part: Sendable {
        let bytes: Data
        let type: String
    }

    struct Result: Sendable {
        let parts: [Part]
        let originalBytes: Int
        let skippedParts: Int

        nonisolated var compactBytes: Int { parts.reduce(0) { $0 + $1.bytes.count } }
    }

    enum EncodingError: Error {
        case unreadable, encodingFailed
    }

    /// Codec writers ImageIO reports for this Mac, discovered once at first use.
    nonisolated static let availableCodecs: Set<String> = Set(
        (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
    )

    /// The codec names the Automatic choice can pick for `target` on this Mac.
    nonisolated static func codecSummary(for target: AgentToolkitSettings.Target) -> String {
        var names = ["JPEG", "PNG"]
        if target.additionalCodecs.contains(.webP), availableCodecs.contains(UTType.webP.identifier) {
            names.append("WebP")
        }
        if target.additionalCodecs.contains(.heic), availableCodecs.contains(UTType.heic.identifier) {
            names.append("HEIC")
        }
        return "Automatic (" + names.joined(separator: " · ") + ")"
    }

    nonisolated static func encode(_ bytes: Data, longEdge: Int?,
                                   target: AgentToolkitSettings.Target = .generic,
                                   maximumParts: Int = 12,
                                   tileTallCaptures: Bool = true) throws -> Result {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = properties[kCGImagePropertyPixelWidth] as? Int,
              let rawHeight = properties[kCGImagePropertyPixelHeight] as? Int,
              rawWidth > 0, rawHeight > 0 else { throw EncodingError.unreadable }

        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let rotated = (5...8).contains(orientation)
        let width = rotated ? rawHeight : rawWidth
        let height = rotated ? rawWidth : rawHeight
        let budget = max(1, longEdge ?? max(width, height))
        // Tall captures tile vertically at the width budget instead of shrinking
        // the whole capture to unreadability; everything else keeps one part.
        let tiles = tileTallCaptures && longEdge != nil && height / 3 >= width
        let scale = min(1, Double(budget) / Double(tiles ? width : max(width, height)))
        let maximum = max(1, Int((Double(max(width, height)) * scale).rounded(.down)))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximum,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw EncodingError.unreadable
        }
        return try encodePrepared(image, budget: budget, tiles: tiles, target: target,
                                  maximumParts: maximumParts,
                                  opaque: image.alphaInfo.isOpaque,
                                  originalBytes: bytes.count)
    }

    /// Encodes raw in-memory pixels directly, without a lossy pre-encode.
    /// `orientation` is normalized once while scaling into the prepared
    /// image; scale, tiling, codec candidates, and the decodable-size check
    /// stay identical to the byte overload. Transparent pixels stay on the
    /// lossless PNG fallback.
    nonisolated static func encode(_ image: CGImage,
                                   orientation: CGImagePropertyOrientation = .up,
                                   longEdge: Int?,
                                   target: AgentToolkitSettings.Target = .generic,
                                   maximumParts: Int = 12,
                                   tileTallCaptures: Bool = true) throws -> Result {
        guard image.width > 0, image.height > 0 else { throw EncodingError.unreadable }
        let rotated = (5...8).contains(Int(orientation.rawValue))
        let width = rotated ? image.height : image.width
        let height = rotated ? image.width : image.height
        let budget = max(1, longEdge ?? max(width, height))
        let tiles = tileTallCaptures && longEdge != nil && height / 3 >= width
        let scale = min(1, Double(budget) / Double(tiles ? width : max(width, height)))
        let maximum = max(1, Int((Double(max(width, height)) * scale).rounded(.down)))
        let prepared = try preparedImage(image, orientation: orientation,
                                         orientedWidth: width, orientedHeight: height,
                                         maximum: maximum)
        return try encodePrepared(prepared.image, budget: budget, tiles: tiles, target: target,
                                  maximumParts: maximumParts, opaque: prepared.opaque,
                                  originalBytes: image.bytesPerRow * image.height)
    }

    /// Splits the oriented, scaled image into ordered vertical tiles and
    /// encodes each one independently.
    nonisolated private static func encodePrepared(_ image: CGImage, budget: Int, tiles: Bool,
                                                   target: AgentToolkitSettings.Target,
                                                   maximumParts: Int, opaque: Bool,
                                                   originalBytes: Int) throws -> Result {
        var parts: [Part] = []
        let tileHeight = tiles ? min(budget, image.height) : image.height
        let overlap = min(48, max(32, tileHeight / 4))
        let step = max(1, tileHeight - overlap)
        let count = 1 + max(0, (image.height - tileHeight + step - 1) / step)
        for index in 0..<min(max(1, maximumParts), count) {
            let y = index * step
            guard let crop = image.cropping(to: CGRect(x: 0, y: y, width: image.width,
                                                       height: min(tileHeight, image.height - y))) else {
                throw EncodingError.encodingFailed
            }
            parts.append(try smallestEncoding(crop, target: target, opaque: opaque))
        }
        return Result(parts: parts, originalBytes: originalBytes, skippedParts: count - parts.count)
    }

    /// Applies EXIF orientation and the long-edge budget in one Core Graphics
    /// pass, matching the oriented thumbnail dimensions of the ImageIO path,
    /// and reports whether the drawn pixels stay opaque so JPEG remains a
    /// candidate for alpha-carrying but fully opaque captures.
    nonisolated private static func preparedImage(_ image: CGImage,
                                                  orientation: CGImagePropertyOrientation,
                                                  orientedWidth: Int, orientedHeight: Int,
                                                  maximum: Int) throws -> (image: CGImage, opaque: Bool) {
        let fitted = fittedSize(width: orientedWidth, height: orientedHeight, maximum: maximum)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: fitted.width, height: fitted.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw EncodingError.encodingFailed
        }
        let bounds = CGRect(x: 0, y: 0, width: fitted.width, height: fitted.height)
        context.clear(bounds)
        context.interpolationQuality = .high
        // Destination bitmap starts top-left; scale into oriented space, apply
        // EXIF orientation, then undo Quartz's bottom-left image placement.
        context.translateBy(x: 0, y: CGFloat(fitted.height))
        context.scaleBy(x: 1, y: -1)
        context.scaleBy(x: CGFloat(fitted.width) / CGFloat(orientedWidth),
                        y: CGFloat(fitted.height) / CGFloat(orientedHeight))
        context.concatenate(orientationTransform(orientation,
                                                 width: image.width, height: image.height))
        context.translateBy(x: 0, y: CGFloat(image.height))
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let opaque = image.alphaInfo.isOpaque
            || alphaIsOpaque(context, width: fitted.width, height: fitted.height)
        guard let prepared = context.makeImage() else { throw EncodingError.encodingFailed }
        return (prepared, opaque)
    }

    /// Aspect-fits the oriented image inside `maximum`, keeping the long edge
    /// at the same rounded-down pixel budget ImageIO's thumbnail path uses.
    nonisolated private static func fittedSize(width: Int, height: Int,
                                               maximum: Int) -> (width: Int, height: Int) {
        if width >= height {
            let fittedWidth = max(1, min(width, maximum))
            let fittedHeight = max(1, Int((Double(height) * Double(fittedWidth) / Double(width)).rounded()))
            return (fittedWidth, fittedHeight)
        }
        let fittedHeight = max(1, min(height, maximum))
        let fittedWidth = max(1, Int((Double(width) * Double(fittedHeight) / Double(height)).rounded()))
        return (fittedWidth, fittedHeight)
    }

    /// Maps source top-left pixel coordinates into the oriented top-left
    /// grid for every EXIF orientation value.
    nonisolated private static func orientationTransform(_ orientation: CGImagePropertyOrientation,
                                                         width: Int, height: Int) -> CGAffineTransform {
        let w = CGFloat(width)
        let h = CGFloat(height)
        switch orientation {
        case .up:
            return .identity
        case .upMirrored:
            return CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case .down:
            return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case .downMirrored:
            return CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        case .leftMirrored:
            return CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case .right:
            return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        case .rightMirrored:
            return CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w)
        case .left:
            return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        default:
            return .identity
        }
    }

    /// Scans the premultiplied-last sRGB buffer's alpha byte so opaque
    /// images with an alpha channel still keep JPEG as a candidate.
    nonisolated private static func alphaIsOpaque(_ context: CGContext, width: Int, height: Int) -> Bool {
        guard let data = context.data else { return false }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = context.bytesPerRow
        for row in 0..<height {
            let pixels = bytes + row * bytesPerRow
            for column in 0..<width where pixels[column * 4 + 3] != 255 {
                return false
            }
        }
        return true
    }

    /// Redraws into sRGB to strip metadata and bake orientation, then keeps
    /// the smallest encoding that decodes back at the exact pixel size.
    /// Lossless PNG stays the fallback so transparency is never flattened.
    nonisolated private static func smallestEncoding(_ image: CGImage,
                                                     target: AgentToolkitSettings.Target,
                                                     opaque: Bool) throws -> Part {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw EncodingError.encodingFailed
        }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.clear(bounds)
        context.draw(image, in: bounds)
        guard let pixels = context.makeImage() else { throw EncodingError.encodingFailed }

        var best: Part?
        for (type, properties) in candidates(for: target, opaque: opaque) {
            guard let part = encode(pixels, as: type, properties: properties),
                  decodable(part, width: pixels.width, height: pixels.height) else { continue }
            if best == nil || part.bytes.count < best!.bytes.count { best = part }
        }
        guard let best else { throw EncodingError.encodingFailed }
        return best
    }

    /// Sharp text keeps JPEG near 0.90; WebP and HEIC join only when this
    /// Mac can write them and the target profile accepts them.
    nonisolated private static func candidates(for target: AgentToolkitSettings.Target,
                                               opaque: Bool) -> [(UTType, [CFString: Any])] {
        var list: [(UTType, [CFString: Any])] = [
            (.png, [:]),
        ]
        if opaque {
            list.append((.jpeg, [kCGImageDestinationLossyCompressionQuality: 0.90]))
        }
        for codec in target.additionalCodecs where availableCodecs.contains(codec.identifier) {
            list.append((codec, [kCGImageDestinationLossyCompressionQuality: 0.90]))
        }
        return list
    }

    nonisolated private static func encode(_ image: CGImage, as type: UTType,
                                           properties: [CFString: Any]) -> Part? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Part(bytes: data as Data, type: type.identifier)
    }

    /// "Smallest" only counts when the produced bytes decode back at the
    /// requested size, so a writer that silently fails cannot win by emitting nothing.
    nonisolated private static func decodable(_ part: Part, width: Int, height: Int) -> Bool {
        guard let source = CGImageSourceCreateWithData(part.bytes as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == width,
              properties[kCGImagePropertyPixelHeight] as? Int == height else { return false }
        return true
    }
}

private extension CGImageAlphaInfo {
    /// Whether the image carries no usable alpha channel; JPEG cannot keep
    /// transparency, so it is only a candidate for fully opaque pixels.
    nonisolated var isOpaque: Bool {
        switch self {
        case .none, .noneSkipFirst, .noneSkipLast: true
        default: false
        }
    }
}
