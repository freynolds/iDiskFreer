import AVKit
import Photos
import SwiftUI

struct CompressionReviewView: View {
    let item: InventoryItem
    let result: CompressionResult
    var nextItem: InventoryItem?
    var batchTitle: String?
    var canAdvanceBatch = false
    var onReplaceSucceeded: () -> Void
    var onDiscard: () -> Void
    var onAdvanceBatch: (() -> Void)?
    var dismissAfterDiscard = true

    @Environment(InventoryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var originalPlayer: AVPlayer?
    @State private var compressedPlayer: AVPlayer?
    @State private var originalStatus = "Loading the original…"
    @State private var compressedStatus = "Loading the compressed video…"
    @State private var originalFailed = false
    @State private var compressedFailed = false
    @State private var confirmReplace = false
    @State private var didSaveCopy = false
    @State private var accessedFolderURL: URL?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(introText)
                        .foregroundStyle(.secondary)

                    comparisonPlayers
                    playbackControls

                    LabeledContent("Original size", value: ByteFormatting.string(for: result.originalByteCount))
                    LabeledContent("Compressed size", value: ByteFormatting.string(for: result.compressedByteCount))
                    LabeledContent("Output", value: "\(result.outputWidth) × \(result.outputHeight)")
                    LabeledContent("Codec", value: result.codecName)

                    if store.isSavingCompression {
                        ProgressView(value: store.compressionSaveProgress.fraction)
                        Text("\(store.compressionSaveProgress.percent)%")
                            .font(.headline)
                        Text(store.compressionSaveProgress.message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text("Stay on this screen until saving finishes. If Photos asks you to delete the original, confirm that dialog.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if store.replaceDeleteCancelled, item.source == .photos {
                        Button("Delete original", role: .destructive) {
                            Task { await deleteOriginal() }
                        }
                        .buttonStyle(.borderedProminent)
                        if canAdvanceBatch {
                            Button("Next video") {
                                advanceBatch()
                            }
                            .buttonStyle(.bordered)
                        }
                        Button("Discard", role: .destructive) {
                            discard()
                        }
                    } else {
                        Button("Replace video", role: .destructive) {
                            confirmReplace = true
                        }
                        .buttonStyle(.borderedProminent)

                        Button("Save both") {
                            Task { await saveBoth() }
                        }
                        .buttonStyle(.bordered)
                        .disabled(didSaveCopy)

                        if canAdvanceBatch, didSaveCopy {
                            Button("Next video") {
                                advanceBatch()
                            }
                            .buttonStyle(.bordered)
                        }

                        Button("Discard", role: .destructive) {
                            discard()
                        }
                    }

                    nextDownloadStatus

                    if !store.isSavingCompression, let message = store.compressionSaveMessage {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    if let error = store.compressionError {
                        CopyableErrorView(title: "Save failed", message: error)
                    }
                    if originalFailed {
                        CopyableErrorView(title: "Original preview failed", message: originalStatus)
                    }
                    if compressedFailed {
                        CopyableErrorView(title: "Compressed preview failed", message: compressedStatus)
                    }
                }
                .padding(16)
            }
            .navigationTitle(batchTitle ?? "Review compression")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        stopPlayback()
                        dismiss()
                    }
                    .disabled(store.isSavingCompression)
                }
            }
            .interactiveDismissDisabled(store.isSavingCompression)
            .confirmationDialog(
                item.source == .photos
                    ? "Save the compressed video and delete the original?"
                    : "Replace the original with the compressed video?",
                isPresented: $confirmReplace,
                titleVisibility: .visible
            ) {
                Button(item.source == .photos ? "Save and delete" : "Replace video", role: .destructive) {
                    Task { await replaceVideo() }
                }
            } message: {
                Text(replaceMessage)
            }
            .task {
                store.stopPreviewPlayback()
                if let nextItem {
                    store.prefetchDownload(of: nextItem)
                }
                await loadPlayers()
            }
            .onDisappear {
                stopPlayback()
                if let accessedFolderURL {
                    accessedFolderURL.stopAccessingSecurityScopedResource()
                }
            }
            .onChange(of: store.previewPlaybackStopID) {
                pausePlayers()
            }
        }
    }

    private var comparisonPlayers: some View {
        VStack(alignment: .leading, spacing: 12) {
            playerBlock(title: "Original", player: originalPlayer, status: originalStatus, failed: originalFailed)
            playerBlock(title: "Compressed", player: compressedPlayer, status: compressedStatus, failed: compressedFailed)
        }
    }

    private func playerBlock(title: String, player: AVPlayer?, status: String, failed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            Group {
                if let player {
                    VideoPlayer(player: player)
                        .frame(height: 200)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                } else if failed {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    ProgressView(status)
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .background(Color.secondary.opacity(0.08))
            if !failed {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var playbackControls: some View {
        HStack(spacing: 12) {
            Button("Play both") {
                playBoth()
            }
            .buttonStyle(.borderedProminent)
            .disabled(originalPlayer == nil && compressedPlayer == nil)
            Button("Pause both") {
                pausePlayers()
            }
            .buttonStyle(.bordered)
            Button("Restart") {
                restartBoth()
            }
            .buttonStyle(.bordered)
        }
    }

    private var introText: String {
        if let batchTitle {
            return "\(batchTitle). Compare this video, then save or replace it. The next video downloads while you decide."
        }
        return "Compare the original and the compressed video before you keep either one."
    }

    @ViewBuilder
    private var nextDownloadStatus: some View {
        if let name = store.nextDownloadItemName {
            VStack(alignment: .leading, spacing: 8) {
                Text("Next video: \(name)")
                    .font(.subheadline.weight(.semibold))
                if let progress = store.nextDownloadProgress {
                    ProgressView(value: progress.fraction)
                    Text(progress.message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let note = store.nextDownloadNote {
                    if store.nextDownloadProgress == nil {
                        CopyableErrorView(title: "Next download is waiting", message: note)
                    } else {
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var replaceMessage: String {
        if item.source == .photos {
            return "This saves the compressed video as a new Photos item, then asks Photos to delete the original. The original goes to Recently Deleted. Space is fully freed after you empty Recently Deleted."
        }
        return "The compressed video replaces the file in the chosen folder. The original file is removed."
    }

    private func loadPlayers() async {
        compressedFailed = false
        originalFailed = false
        compressedStatus = "Compressed result is ready to play."
        let compressed = AVPlayer(url: result.outputURL)
        compressed.isMuted = true
        compressedPlayer = compressed
        store.registerPreviewPlayer(compressed)

        if let originalURL = result.originalURL, FileManager.default.fileExists(atPath: originalURL.path) {
            if item.source == .files, let folder = try? store.resolvedFolderURL() {
                if folder.startAccessingSecurityScopedResource() {
                    accessedFolderURL = folder
                }
            }
            let original = AVPlayer(url: originalURL)
            originalPlayer = original
            store.registerPreviewPlayer(original)
            originalStatus = "Original video is ready to play. Compression already made this copy local."
            return
        }

        await loadLowQualityOriginal()
    }

    private func loadLowQualityOriginal() async {
        originalStatus = "Loading a low-quality original preview. The full original is not downloaded again."
        if let identifier = item.photoLocalIdentifier {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
            guard let asset = assets.firstObject else {
                originalFailed = true
                originalStatus = "This Photos item is no longer available."
                return
            }
            if let playerItem = await requestPreviewVideo(asset) {
                let original = AVPlayer(playerItem: playerItem)
                originalPlayer = original
                store.registerPreviewPlayer(original)
                originalStatus = "Low-quality original preview. The full original was not downloaded again."
            } else {
                originalFailed = true
                originalStatus = "Could not load a preview of the original video."
            }
            return
        }

        originalFailed = true
        originalStatus = "The original file is not available for playback."
    }

    private func requestPreviewVideo(_ asset: PHAsset) async -> AVPlayerItem? {
        for mode in [PHVideoRequestOptionsDeliveryMode.fastFormat, .mediumQualityFormat] {
            if let playerItem = await requestVideo(asset, deliveryMode: mode) {
                return playerItem
            }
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
            PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { playerItem, _ in
                resumeOnce.run {
                    continuation.resume(returning: playerItem)
                }
            }
        }
    }

    private func playBoth() {
        originalPlayer?.play()
        compressedPlayer?.play()
        syncCompressedToOriginal()
    }

    private func pausePlayers() {
        originalPlayer?.pause()
        compressedPlayer?.pause()
    }

    private func restartBoth() {
        originalPlayer?.seek(to: .zero)
        compressedPlayer?.seek(to: .zero)
        playBoth()
    }

    private func syncCompressedToOriginal() {
        guard let originalPlayer, let compressedPlayer else { return }
        let time = originalPlayer.currentTime()
        compressedPlayer.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func stopPlayback() {
        pausePlayers()
        if let originalPlayer {
            store.unregisterPreviewPlayer(originalPlayer)
        }
        if let compressedPlayer {
            store.unregisterPreviewPlayer(compressedPlayer)
        }
        originalPlayer = nil
        compressedPlayer = nil
    }

    private func saveBoth() async {
        store.stopPreviewPlayback()
        pausePlayers()
        let saved = await store.saveCompressedCopy(of: item, result: result)
        if saved {
            didSaveCopy = true
        }
    }

    private func replaceVideo() async {
        store.stopPreviewPlayback()
        pausePlayers()
        let replaced = await store.replaceOriginal(item, with: result, prefetching: nextItem)
        if replaced {
            stopPlayback()
            onReplaceSucceeded()
        }
    }

    private func deleteOriginal() async {
        store.stopPreviewPlayback()
        pausePlayers()
        let deleted = await store.deleteOriginalPhoto(item, prefetching: nextItem)
        if deleted {
            stopPlayback()
            onReplaceSucceeded()
        }
    }

    private func advanceBatch() {
        stopPlayback()
        onAdvanceBatch?()
    }

    private func discard() {
        stopPlayback()
        store.discardCompressedResult(result)
        onDiscard()
        if dismissAfterDiscard {
            dismiss()
        }
    }
}
