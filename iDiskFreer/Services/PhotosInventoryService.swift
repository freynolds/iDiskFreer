import Foundation
import Photos

enum PhotosAccessState: String, Sendable {
    case notDetermined
    case denied
    case restricted
    case limited
    case authorized

    var canReadLibrary: Bool {
        self == .authorized || self == .limited
    }

    var title: String {
        switch self {
        case .notDetermined: "Photos access not requested"
        case .denied: "Photos access denied"
        case .restricted: "Photos access restricted"
        case .limited: "Limited Photos access"
        case .authorized: "Full Photos access"
        }
    }
}

struct PhotosScanProgress: Sendable {
    let completed: Int
    let total: Int
}

enum PhotosInventoryService {
    static func currentAccess() -> PhotosAccessState {
        map(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    static func requestAccess() async -> PhotosAccessState {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return map(status)
    }

    static func scan(
        progress: @escaping @Sendable (PhotosScanProgress) -> Void
    ) async throws -> [InventoryItem] {
        try Task.checkCancellation()

        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let fetch = PHAsset.fetchAssets(with: options)
        let total = fetch.count
        var items: [InventoryItem] = []
        items.reserveCapacity(total)

        for index in 0..<total {
            try Task.checkCancellation()
            let asset = fetch.object(at: index)
            items.append(item(from: asset))
            if index == total - 1 || index.isMultiple(of: 25) {
                progress(PhotosScanProgress(completed: index + 1, total: total))
            }
        }

        if total == 0 {
            progress(PhotosScanProgress(completed: 0, total: 0))
        }

        return items
    }

    private static func item(from asset: PHAsset) -> InventoryItem {
        let resources = PHAssetResource.assetResources(for: asset)
        let sizes = resources.compactMap(\.dataSize)
        let byteCount: Int64? = sizes.isEmpty ? nil : sizes.reduce(0, +).int64Value
        let filename = resources.compactMap(\.filename).first ?? defaultName(for: asset)

        return InventoryItem(
            id: "photo:\(asset.localIdentifier)",
            source: .photos,
            name: filename,
            kind: kind(for: asset),
            byteCount: byteCount,
            createdAt: asset.creationDate,
            modifiedAt: asset.modificationDate,
            duration: asset.mediaType == .video ? asset.duration : nil,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            isFavorite: asset.isFavorite,
            cloudAvailability: .unknown,
            relativePath: nil,
            photoLocalIdentifier: asset.localIdentifier,
            fileURLString: nil,
            recordingDevice: nil
        )
    }

    static func deleteAssets(localIdentifiers: [String]) async throws {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: localIdentifiers, options: nil)
        var assets: [PHAsset] = []
        fetch.enumerateObjects { asset, _, _ in
            assets.append(asset)
        }
        guard !assets.isEmpty else { return }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets as NSArray)
        }
    }

    private static func kind(for asset: PHAsset) -> InventoryKind {
        let subtypes = asset.mediaSubtypes
        if subtypes.contains(.videoScreenRecording) { return .screenRecording }
        if subtypes.contains(.photoScreenshot) { return .screenshot }
        if subtypes.contains(.photoLive) { return .livePhoto }
        if subtypes.contains(.photoPanorama) { return .panorama }
        if asset.mediaType == .video { return .video }
        return .photo
    }

    private static func defaultName(for asset: PHAsset) -> String {
        switch asset.mediaType {
        case .video: "Video"
        case .audio: "Audio"
        default: "Photo"
        }
    }

    private static func map(_ status: PHAuthorizationStatus) -> PhotosAccessState {
        switch status {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .authorized: .authorized
        case .limited: .limited
        @unknown default: .denied
        }
    }
}

private extension Int {
    var int64Value: Int64 { Int64(self) }
}
