import AVKit
import Photos
import QuickLookThumbnailing
import SwiftUI
import UIKit

struct MediaPreviewView: View {
    let item: InventoryItem
    @Environment(InventoryStore.self) private var store

    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var isPlayingPreview = false
    @State private var status = "Loading preview…"
    @State private var failed = false
    @State private var accessedFolderURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            preview
                .frame(maxWidth: .infinity)
                .frame(minHeight: 220)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: isPlayingPreview ? 0 : 12))
            if failed {
                CopyableErrorView(title: "Preview failed", message: status)
            } else {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .task(id: item.id) {
            if player != nil || image != nil || failed {
                return
            }
            await loadPreview()
        }
        .onDisappear {
            player?.pause()
            if let accessedFolderURL {
                accessedFolderURL.stopAccessingSecurityScopedResource()
            }
        }
    }

    @ViewBuilder
    private var preview: some View {
        if isPlayingPreview, let player {
            PlayerView(player: player)
                .frame(height: 240)
        } else if let image {
            ZStack(alignment: .bottomTrailing) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                if player != nil {
                    Button("Play preview") {
                        isPlayingPreview = true
                        player?.play()
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(10)
                }
            }
        } else if failed {
            Image(systemName: item.kind.systemImage)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
        } else {
            ProgressView()
        }
    }

    private func loadPreview() async {
        failed = false
        image = nil
        player = nil

        if let identifier = item.photoLocalIdentifier {
            await loadPhotoPreview(identifier: identifier)
            return
        }

        await loadFilePreview()
    }

    private func loadPhotoPreview(identifier: String) async {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        guard let asset = assets.firstObject else {
            failed = true
            status = "This Photos item is no longer available."
            return
        }

        if asset.mediaType == .video {
            status = "Loading a low-quality video preview. The original is not downloaded."
            image = await requestPreviewImage(asset)
            if let playerItem = await requestPreviewVideo(asset) {
                player = AVPlayer(playerItem: playerItem)
                status = image == nil
                    ? "Low-quality video preview is ready to play. The original was not downloaded."
                    : "Low-quality video preview. The original was not downloaded."
            } else {
                failed = image == nil
                status = failed
                    ? "Could not load a video preview."
                    : "Video preview image only. The original was not downloaded."
                if failed {
                    AppLog.shared.error("video preview failed identifier=\(identifier)")
                }
            }
            return
        }

        status = "Loading a low-quality image preview. The original is not downloaded."
        image = await requestPreviewImage(asset)
        failed = image == nil
        status = failed
            ? "Could not load an image preview."
            : "Low-quality image preview. The original was not downloaded."
        if failed {
            AppLog.shared.error("image preview failed identifier=\(identifier)")
        }
    }

    private func loadFilePreview() async {
        guard let relativePath = item.relativePath else {
            failed = true
            status = "No file path is available for preview."
            return
        }

        do {
            let folderURL = try store.resolvedFolderURL()
            if folderURL.startAccessingSecurityScopedResource() {
                accessedFolderURL = folderURL
            }
            let fileURL = DriveInventoryService.previewURL(folderURL: folderURL, relativePath: relativePath)
            AppLog.shared.info("preview file url=\(fileURL.absoluteString) cloud=\(item.cloudAvailability.rawValue)")

            if let thumbnail = await fileThumbnail(for: fileURL) {
                image = thumbnail
            }

            if item.kind == .videoFile, item.cloudAvailability != .cloudOnly {
                player = AVPlayer(url: fileURL)
                status = image == nil
                    ? "Local video preview is ready to play. iCloud-only videos are not fully downloaded."
                    : "Local video preview. iCloud-only videos are not fully downloaded."
                failed = image == nil && player == nil
                return
            }

            if image != nil {
                status = item.cloudAvailability == .cloudOnly
                    ? "Thumbnail preview only. The full iCloud file was not downloaded."
                    : "File preview."
                return
            }

            failed = true
            status = item.cloudAvailability == .cloudOnly
                ? "No thumbnail is available without downloading the iCloud file."
                : "No preview is available for this file."
        } catch {
            failed = true
            status = ErrorText.detailed(error, context: "File preview failed")
            AppLog.shared.error(error, context: "File preview failed")
        }
    }

    private func requestPreviewImage(_ asset: PHAsset) async -> UIImage? {
        // fastFormat is the low-quality path and avoids the original when it can.
        // Some libraries, including the simulator sample library, return PHPhotosError 3303
        // for that spec, so fall back to opportunistic, which can still return a smaller image.
        for mode in [PHImageRequestOptionsDeliveryMode.fastFormat, .opportunistic] {
            if let image = await requestImage(asset, deliveryMode: mode) {
                AppLog.shared.info(
                    "preview image loaded mode=\(mode.rawValue) size=\(Int(image.size.width))x\(Int(image.size.height))"
                )
                return image
            }
            AppLog.shared.info("preview image mode=\(mode.rawValue) returned no image")
        }
        return nil
    }

    private func requestImage(
        _ asset: PHAsset,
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
                targetSize: CGSize(width: 900, height: 900),
                contentMode: .aspectFit,
                options: options
            ) { image, info in
                let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if cancelled {
                    resumeOnce.run { continuation.resume(returning: nil) }
                    return
                }
                if let error = info?[PHImageErrorKey] as? Error {
                    AppLog.nonisolatedError(
                        error,
                        context: "preview image request failed mode=\(deliveryMode.rawValue)"
                    )
                }
                if let image {
                    resumeOnce.run { continuation.resume(returning: image) }
                    return
                }
                if !degraded {
                    resumeOnce.run { continuation.resume(returning: nil) }
                }
            }
        }
    }

    private func requestPreviewVideo(_ asset: PHAsset) async -> AVPlayerItem? {
        for mode in [PHVideoRequestOptionsDeliveryMode.fastFormat, .mediumQualityFormat] {
            if let playerItem = await requestVideo(asset, deliveryMode: mode) {
                AppLog.shared.info("preview video loaded mode=\(mode.rawValue)")
                return playerItem
            }
            AppLog.shared.info("preview video mode=\(mode.rawValue) returned no player item")
        }
        return nil
    }

    private func requestVideo(
        _ asset: PHAsset,
        deliveryMode: PHVideoRequestOptionsDeliveryMode
    ) async -> AVPlayerItem? {
        await withCheckedContinuation { continuation in
            let resumeOnce = ResumeOnce()
            let options = PHVideoRequestOptions()
            options.deliveryMode = deliveryMode
            options.isNetworkAccessAllowed = true
            let requestID = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { playerItem, info in
                if let error = info?[PHImageErrorKey] as? Error {
                    AppLog.nonisolatedError(
                        error,
                        context: "preview video request failed mode=\(deliveryMode.rawValue)"
                    )
                }
                resumeOnce.run {
                    continuation.resume(returning: playerItem)
                }
            }
            Task {
                try? await Task.sleep(for: .seconds(8))
                resumeOnce.run {
                    PHImageManager.default().cancelImageRequest(requestID)
                    AppLog.nonisolatedError("preview video request timed out mode=\(deliveryMode.rawValue)")
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func fileThumbnail(for url: URL) async -> UIImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 900, height: 900),
            scale: 2,
            representationTypes: .thumbnail
        )
        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, error in
                if let error {
                    AppLog.nonisolatedError(error, context: "QLThumbnailGenerator failed")
                }
                continuation.resume(returning: representation?.uiImage)
            }
        }
    }
}

private struct PlayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.togglePlayback))
        view.addGestureRecognizer(tap)
        context.coordinator.player = player
        return view
    }

    func updateUIView(_ view: PlayerContainerView, context: Context) {
        view.playerLayer.player = player
        context.coordinator.player = player
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator: NSObject {
        var player: AVPlayer?

        @objc func togglePlayback() {
            guard let player else { return }
            if player.timeControlStatus == .playing {
                player.pause()
            } else {
                if let duration = player.currentItem?.duration, duration.isNumeric,
                   player.currentTime() >= duration {
                    player.seek(to: .zero)
                }
                player.play()
            }
        }
    }
}

private final class PlayerContainerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }
}

final class ResumeOnce: @unchecked Sendable {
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
