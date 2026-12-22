import SwiftUI

struct VideoCompressionView: View {
    let item: InventoryItem
    var onReplaceSucceeded: (() -> Void)?
    @Environment(InventoryStore.self) private var store

    @State private var settings = CompressionSettings(quality: CompressionQuality.restored())
    @State private var isCompressing = false
    @State private var progress = CompressionProgress.checkingSpace()
    @State private var status = "The original is not downloaded until compression starts."
    @State private var result: CompressionResult?
    @State private var errorMessage: String?
    @State private var showReview = false
    @State private var codecName = VideoCompressionService.preferredCodec().name
    @State private var metadata: CompressionSourceMetadata?
    @State private var isLoadingMetadata = true
    @State private var isCancelling = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Compress video")
                .font(.headline)
                .foregroundStyle(.secondary)

            Picker("Quality", selection: $settings.quality) {
                ForEach(CompressionQuality.allCases) { quality in
                    Text(quality.title).tag(quality)
                }
            }
            .onChange(of: settings.quality) { _, quality in
                quality.persist()
            }
            Picker("Size", selection: $settings.resolution) {
                ForEach(CompressionResolution.allCases) { resolution in
                    Text(resolution.title).tag(resolution)
                }
            }
            Picker("Audio", selection: $settings.audio) {
                ForEach(CompressionAudioMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }

            LabeledContent("Target codec", value: codecName)
            LabeledContent("Original size", value: item.formattedSize)
            estimateSection

            if let result {
                LabeledContent("Compressed size", value: ByteFormatting.string(for: result.compressedByteCount))
                LabeledContent("Output", value: "\(result.outputWidth) × \(result.outputHeight)")

                Text("Video")
                    .font(.subheadline.weight(.semibold))
                LabeledContent("Original codec", value: result.originalVideoCodec)
                LabeledContent("Original bitrate", value: VideoCompressionService.bitrateLabel(result.originalVideoBitrate))
                LabeledContent("Target bitrate", value: VideoCompressionService.bitrateLabel(Double(result.targetVideoBitrate)))
                LabeledContent("Estimated savings", value: ByteFormatting.string(for: result.estimatedVideoSavings))

                Text("Audio")
                    .font(.subheadline.weight(.semibold))
                if let originalAudioCodec = result.originalAudioCodec {
                    LabeledContent("Original codec", value: originalAudioCodec)
                    LabeledContent("Original bitrate", value: VideoCompressionService.bitrateLabel(result.originalAudioBitrate))
                    LabeledContent(
                        "Target bitrate",
                        value: VideoCompressionService.bitrateLabel(result.targetAudioBitrate.map(Double.init))
                    )
                    LabeledContent("Estimated savings", value: ByteFormatting.string(for: result.estimatedAudioSavings))
                } else {
                    Text("No audio track")
                        .foregroundStyle(.secondary)
                }
            }

            if isCompressing {
                ProgressView(value: progress.fraction)
                Text("\(progress.percent)%")
                    .font(.headline)
                Text(progress.message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("Stay on this screen so compression can finish. Leaving the app may pause the work unless iOS grants background processing.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button(isCancelling || store.isCancellingCompression ? "Cancelling…" : "Cancel", role: .destructive) {
                    isCancelling = true
                    store.cancelCompression(waitingInQueue: progress.phase == .queued)
                }
                .disabled(isCancelling || store.isCancellingCompression)
            } else {
                Button("Compress") {
                    store.stopPreviewPlayback()
                    Task { await compress() }
                }
                .buttonStyle(.borderedProminent)
            }

            if result != nil {
                Button("Review compressed video") {
                    openReview()
                }
                .buttonStyle(.borderedProminent)
            }

            if !isCompressing, status == "Compression cancelled. The original was kept." {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let errorMessage {
                CopyableErrorView(title: "Compression failed", message: errorMessage)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .fullScreenCover(isPresented: $showReview) {
            if let result {
                CompressionReviewView(
                    item: item,
                    result: result,
                    onReplaceSucceeded: {
                        showReview = false
                        onReplaceSucceeded?()
                    },
                    onDiscard: {
                        self.result = nil
                        status = "Discarded the compressed video. The original was kept."
                    }
                )
                .environment(store)
            }
        }
        .task {
            settings.quality = CompressionQuality.restored()
            codecName = VideoCompressionService.preferredCodec().name
            metadata = .fromInventoryItem(item)
            metadata = await VideoCompressionService.loadSourceMetadata(for: item)
            isLoadingMetadata = false
        }
    }

    private var estimate: CompressionEstimate {
        CompressionEstimate.make(
            metadata: metadata ?? .fromInventoryItem(item),
            settings: settings,
            codec: VideoCompressionService.preferredCodec()
        )
    }

    @ViewBuilder
    private var estimateSection: some View {
        Text("Estimate before compression")
            .font(.subheadline.weight(.semibold))
        if isLoadingMetadata {
            Text("Reading video details without downloading the full original…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        LabeledContent("Original codec", value: estimate.originalVideoCodec)
        LabeledContent("Original bitrate", value: VideoCompressionService.bitrateLabel(estimate.originalVideoBitrate))
        LabeledContent("Frames per second", value: estimate.frameRate.map { String(format: "%.2f", $0) } ?? "Unknown until local")
        LabeledContent("Video length", value: estimate.duration.map { String(format: "%.1f s", $0) } ?? "Unknown until local")
        LabeledContent("Target bitrate", value: VideoCompressionService.bitrateLabel(estimate.targetVideoBitrate.map(Double.init)))
        if let width = estimate.outputWidth, let height = estimate.outputHeight {
            LabeledContent("Estimated output", value: "\(width) × \(height)")
        }
        LabeledContent("Estimated result size", value: ByteFormatting.string(for: estimate.estimatedByteCount))
        LabeledContent("Estimated savings", value: ByteFormatting.string(for: estimate.estimatedSavings))
        if let audioCodec = estimate.originalAudioCodec {
            LabeledContent("Original audio", value: audioCodec)
            LabeledContent("Original audio bitrate", value: VideoCompressionService.bitrateLabel(estimate.originalAudioBitrate))
            LabeledContent("Target audio bitrate", value: VideoCompressionService.bitrateLabel(estimate.targetAudioBitrate.map(Double.init)))
        }
        ForEach(estimate.notes, id: \.self) { note in
            Text(note)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func compress() async {
        store.stopPreviewPlayback()
        isCompressing = true
        isCancelling = false
        errorMessage = nil
        result = nil
        showReview = false
        progress = .checkingSpace()
        status = progress.message
        do {
            let compressed = try await store.compress(item: item, settings: settings) { value in
                Task { @MainActor in
                    progress = value
                    status = value.message
                }
            }
            result = compressed
            status = "Compression finished."
            store.refreshCacheSize()
            openReview()
        } catch {
            if VideoCompressionError.isCancelled(error) {
                errorMessage = nil
                status = "Compression cancelled. The original was kept."
            } else {
                errorMessage = ErrorText.detailed(error, context: "Compression failed")
                store.log.error(error, context: "Compression failed")
            }
        }
        isCompressing = false
        isCancelling = false
    }

    private func openReview() {
        store.stopPreviewPlayback()
        store.prepareCompressionReview()
        showReview = true
    }
}

struct CompressionStayOnScreenView: View {
    @Environment(InventoryStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Compressing \(store.compressionItemName)")
                .font(.title2.weight(.semibold))
            ProgressView(value: store.compressionProgress.fraction)
            Text("\(store.compressionProgress.percent)%")
                .font(.largeTitle.weight(.semibold))
            Text(store.compressionProgress.message)
                .font(.body)
            Text("Stay on this screen so compression can finish.")
                .font(.headline)
            Text("Leaving iDiskFreer can pause the work. iOS may keep a user-started compression running in the background and show one system progress card, but it can also stop the job. Closing the app from the app switcher cancels it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let note = store.compressionBackgroundNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if store.compressionQueueCount > 0 {
                Text("\(store.compressionQueueCount) more compression\(store.compressionQueueCount == 1 ? "" : "s") waiting in the queue.")
                    .font(.footnote)
            }
            Button(store.isCancellingCompression ? "Cancelling…" : "Cancel", role: .destructive) {
                store.cancelCompression(waitingInQueue: false)
            }
            .buttonStyle(.bordered)
            .disabled(store.isCancellingCompression)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(.systemBackground))
        .interactiveDismissDisabled(true)
    }
}
