import Foundation
import Observation
import Photos
import UIKit

/// The latest screenshots straight from the photo library. The initial
/// fetch reads asset metadata only, so the reel is on screen immediately;
/// full image data loads lazily per capture when it is needed. Nothing in
/// this store ever writes back to the photo library.
@MainActor
@Observable
final class ScreenshotLibraryStore {
    struct Screenshot: Identifiable, Equatable {
        let id: String
        let asset: PHAsset
        let createdAt: Date

        static func == (lhs: Screenshot, rhs: Screenshot) -> Bool { lhs.id == rhs.id }
    }

    private(set) var screenshots: [Screenshot] = []
    private(set) var authorization: PHAuthorizationStatus = .notDetermined

    /// Selected asset local identifiers in selection order; that order is
    /// the paste order and the deck order.
    var orderedSelection: [String] = []

    private let manager = PHCachingImageManager()

    /// Requests photo access and fetches the latest screenshots. Authorized
    /// and limited libraries both surface the reel.
    func loadLatest() async {
        authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard authorization == .authorized || authorization == .limited else { return }
        refetch()
    }

    private func refetch() {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaSubtypes & %d",
                                         PHAssetMediaSubtype.photoScreenshot.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 60
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var latest: [Screenshot] = []
        latest.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            latest.append(Screenshot(id: asset.localIdentifier, asset: asset,
                                     createdAt: asset.creationDate ?? .distantPast))
        }
        screenshots = latest
        orderedSelection = orderedSelection.filter { id in latest.contains { $0.id == id } }
    }

    /// Badge (1-based) for an asset id, or nil when unselected.
    func badge(for id: String) -> Int? {
        orderedSelection.firstIndex(of: id).map { $0 + 1 }
    }

    /// Toggles selection, appending at the end so order matches taps.
    func toggle(_ id: String) {
        if let index = orderedSelection.firstIndex(of: id) {
            orderedSelection.remove(at: index)
        } else {
            orderedSelection.append(id)
        }
    }

    func clearSelection() {
        orderedSelection = []
    }

    /// Selected screenshots in selection order.
    var selected: [Screenshot] {
        orderedSelection.compactMap { id in screenshots.first { $0.id == id } }
    }

    /// Full-resolution file data for one screenshot: the exact bytes Agent
    /// Toolkit encodes from, with all original metadata still attached so
    /// the encoder's metadata strip is the only copy that crosses to AI
    /// targets.
    func imageData(for screenshot: Screenshot) async -> Data? {
        await Self.requestImageData(manager, asset: screenshot.asset)
    }

    /// A display-size thumbnail for the reel.
    func image(for screenshot: Screenshot, targetSize: CGSize) async -> UIImage? {
        await Self.requestImage(manager, asset: screenshot.asset, targetSize: targetSize)
    }

    /// The full-resolution image for markup.
    func fullImage(for screenshot: Screenshot) async -> UIImage? {
        await Self.requestImage(manager, asset: screenshot.asset,
                                targetSize: CGSize(width: 8192, height: 8192))
    }
}

extension ScreenshotLibraryStore {
    /// Obj-C image callbacks stay in nonisolated scopes so none inherit
    /// MainActor isolation, and high-quality delivery guarantees exactly
    /// one completion per request.
    nonisolated private static func requestImageData(_ manager: PHImageManager,
                                                     asset: PHAsset) async -> Data? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = false
            options.deliveryMode = .highQualityFormat
            options.isSynchronous = false
            manager.requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
    }

    nonisolated private static func requestImage(_ manager: PHImageManager, asset: PHAsset,
                                                 targetSize: CGSize) async -> UIImage? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = false
            options.deliveryMode = .highQualityFormat
            options.isSynchronous = false
            manager.requestImage(for: asset, targetSize: targetSize, contentMode: .aspectFit,
                                 options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }
}
