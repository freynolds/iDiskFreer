import Photos
import SwiftUI
import UIKit

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var didResume = false

    func run(_ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !didResume else { return }
        didResume = true
        body()
    }
}

struct PhotoThumbnailView: View {
    let localIdentifier: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 44, height: 44)
        .background(Color.secondary.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: localIdentifier) {
            image = await loadThumbnail()
        }
    }

    private func loadThumbnail() async -> UIImage? {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = assets.firstObject else { return nil }

        if let image = await requestImage(for: asset, deliveryMode: .highQualityFormat) {
            return image
        }
        return await requestImage(for: asset, deliveryMode: .opportunistic)
    }

    private func requestImage(
        for asset: PHAsset,
        deliveryMode: PHImageRequestOptionsDeliveryMode
    ) async -> UIImage? {
        await withCheckedContinuation { continuation in
            let resumeOnce = ResumeOnce()
            let options = PHImageRequestOptions()
            options.deliveryMode = deliveryMode
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: 120, height: 120),
                contentMode: .aspectFill,
                options: options
            ) { image, info in
                let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                if cancelled {
                    resumeOnce.run { continuation.resume(returning: nil) }
                    return
                }
                resumeOnce.run {
                    continuation.resume(returning: image)
                }
            }
        }
    }
}
