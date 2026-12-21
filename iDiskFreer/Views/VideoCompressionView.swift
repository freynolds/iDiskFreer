import SwiftUI

struct VideoCompressionView: View {
    let item: InventoryItem
    @Environment(InventoryStore.self) private var store

    @State private var settings = CompressionSettings()
    @State private var isCompressing = false
    @State private var progress = CompressionProgress.checkingSpace()
    @State private var status = "The original is not downloaded until compression starts."
    @State private var result: CompressionResult?
    @State private var errorMessage: String?
    @State private var confirmReplace = false
    @State private var codecName = VideoCompressionService.preferredCodec().name
    @State private var metadata: CompressionSourceMetadata?
    @State private var isLoadingMetadata = true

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
            } else {
                Button("Compress") {
                    store.stopPreviewPlayback()
                    Task { await compress() }
                }
                .buttonStyle(.borderedProminent)
            }

            if result != nil {
                Button("Save smaller copy") {
                    Task { await saveCopy() }
                }
                .disabled(store.isSavingCompression)
                Button("Replace original", role: .destructive) {
                    confirmReplace = true
                }
                .disabled(store.isSavingCompression)
            }

            if let errorMessage {
                CopyableErrorView(title: "Compression failed", message: errorMessage)
            }
            if let error = store.compressionError {
                CopyableErrorView(title: "Save failed", message: error)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .confirmationDialog(
            "Replace the original with the compressed video?",
            isPresented: $confirmReplace,
            titleVisibility: .visible
        ) {
            Button("Replace original", role: .destructive) {
                Task { await replaceOriginal() }
            }
        } message: {
            Text(replaceMessage)
        }
        .task {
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

    private var replaceMessage: String {
        if item.source == .photos {
            return "The compressed video replaces this Photos item. The original is not kept. Photos may still hold earlier versions until the library updates."
        }
        return "The compressed video replaces the file in the chosen folder. The original file is removed."
    }

    private func compress() async {
        store.stopPreviewPlayback()
        isCompressing = true
        errorMessage = nil
        result = nil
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
        } catch {
            errorMessage = ErrorText.detailed(error, context: "Compression failed")
            store.log.error(error, context: "Compression failed")
        }
        isCompressing = false
    }

    private func saveCopy() async {
        guard let result else { return }
        await store.saveCompressedCopy(of: item, result: result)
        if store.compressionError == nil {
            status = "Saved a smaller copy. The original was kept."
        }
    }

    private func replaceOriginal() async {
        guard let result else { return }
        await store.replaceOriginal(item, with: result)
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
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(.systemBackground))
        .interactiveDismissDisabled(true)
    }
}
