import SwiftUI

struct BatchCompressionView: View {
    let items: [InventoryItem]
    let skippedCount: Int

    @Environment(InventoryStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var index = 0
    @State private var settings = CompressionSettings(quality: CompressionQuality.restored())
    @State private var phase: Phase = .ready
    @State private var result: CompressionResult?
    @State private var errorMessage: String?
    @State private var handledCount = 0
    @State private var progress = CompressionProgress.checkingSpace()
    @State private var isCancelling = false

    private enum Phase {
        case ready
        case compressing
        case review
        case failed
        case cancelled
        case finished
    }

    var body: some View {
        Group {
            if phase == .review, let result, items.indices.contains(index) {
                CompressionReviewView(
                    item: items[index],
                    result: result,
                    nextItem: CompressionBatch.nextItem(in: items, after: index),
                    batchTitle: "Video \(index + 1) of \(items.count)",
                    canAdvanceBatch: CompressionBatch.nextItem(in: items, after: index) != nil,
                    onReplaceSucceeded: { advance() },
                    onDiscard: { advance() },
                    onAdvanceBatch: { advance() },
                    dismissAfterDiscard: false
                )
                .environment(store)
            } else {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            phaseContent
                        }
                        .padding(16)
                    }
                    .navigationTitle("Compress videos")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(phase == .finished || phase == .cancelled ? "Done" : "Close") {
                                dismiss()
                            }
                            .disabled(phase == .compressing)
                        }
                    }
                    .interactiveDismissDisabled(phase == .compressing || phase == .review)
                }
            }
        }
        .task {
            settings.quality = CompressionQuality.restored()
        }
        .onAppear {
            store.isBatchCompressionPresented = true
            store.log.info("batch compression opened count=\(items.count) skipped=\(skippedCount) names=\(items.map(\.name).joined(separator: ","))")
        }
    }

    @ViewBuilder
    private var phaseContent: some View {
        switch phase {
        case .ready:
            readyContent
        case .compressing:
            compressingContent
        case .review:
            EmptyView()
        case .failed:
            failedContent
        case .cancelled:
            cancelledContent
        case .finished:
            finishedContent
        }
    }

    private var readyContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("\(items.count) \(items.count == 1 ? "video" : "videos") will be compressed one at a time.")
            if skippedCount > 0 {
                Text("\(skippedCount) selected \(skippedCount == 1 ? "item is" : "items are") not videos and will be skipped.")
                    .foregroundStyle(.secondary)
            }
            Text("The next video downloads while you review the current one, including while Photos asks you to delete the original. Downloading is usually the slow part.")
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

            Button("Start") {
                Task { await compressCurrent() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(items.isEmpty || store.isCompressing)
        }
    }

    private var compressingContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(store.compressionItemName.isEmpty ? "Compressing…" : store.compressionItemName)
                .font(.headline)
            ProgressView(value: progress.fraction)
            Text("\(progress.percent)%")
                .font(.headline)
            Text(progress.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("Video \(min(index + 1, items.count)) of \(items.count). Stay in the app until this video finishes.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button(isCancelling || store.isCancellingCompression ? "Cancelling…" : "Cancel", role: .destructive) {
                isCancelling = true
                store.cancelCompression(waitingInQueue: progress.phase == .queued)
            }
            .disabled(isCancelling || store.isCancellingCompression)
        }
    }

    private var cancelledContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Compression cancelled. The original was kept.")
            Text("Stopped after \(handledCount) of \(items.count) \(items.count == 1 ? "video" : "videos").")
                .foregroundStyle(.secondary)
            Button("Done") {
                dismiss()
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var failedContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let errorMessage {
                CopyableErrorView(title: "Compression failed", message: errorMessage)
            }
            if items.indices.contains(index) {
                Text(items[index].name)
                    .font(.headline)
            }
            Button("Skip this video") {
                advance()
            }
            .buttonStyle(.borderedProminent)
            Button("Stop batch", role: .destructive) {
                dismiss()
            }
        }
    }

    private var finishedContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Finished the batch. \(handledCount) of \(items.count) \(items.count == 1 ? "video was" : "videos were") reviewed.")
            Button("Done") {
                dismiss()
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func compressCurrent() async {
        guard items.indices.contains(index) else {
            phase = .finished
            return
        }
        phase = .compressing
        errorMessage = nil
        result = nil
        isCancelling = false
        progress = .checkingSpace()
        let item = items[index]
        store.log.info("batch compression starting index=\(index + 1) of \(items.count) name=\(item.name)")
        do {
            let compressed = try await store.compress(item: item, settings: settings, presentsStayScreen: false) { value in
                Task { @MainActor in
                    progress = value
                }
            }
            result = compressed
            phase = .review
            store.log.info("batch compression showing review name=\(item.name) output=\(compressed.outputURL.lastPathComponent)")
            store.prepareCompressionReview()
            if let next = CompressionBatch.nextItem(in: items, after: index) {
                store.prefetchDownload(of: next)
            }
        } catch {
            store.cancelPrefetch()
            if VideoCompressionError.isCancelled(error) {
                phase = .cancelled
            } else {
                errorMessage = ErrorText.detailed(error, context: "Compression failed")
                phase = .failed
            }
        }
        isCancelling = false
    }

    private func advance() {
        let finished = items.indices.contains(index) ? items[index] : nil
        let next = CompressionBatch.nextItem(in: items, after: index)
        if let result {
            store.discardCompressedResult(result)
            self.result = nil
        }
        if let finished {
            store.releaseFinishedBatchDownload(for: finished, keeping: next)
        }
        handledCount += 1
        index += 1
        errorMessage = nil
        if index >= items.count {
            phase = .finished
            store.cancelPrefetch()
        } else {
            phase = .compressing
            Task { await compressCurrent() }
        }
    }
}
