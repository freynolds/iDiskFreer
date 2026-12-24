import Foundation

enum CompressionPhase: String, Sendable {
    case checkingSpace
    case downloading
    case opening
    case encoding
    case finishing
    case queued
}

struct CompressionProgress: Sendable, Equatable {
    var phase: CompressionPhase
    var completedBytes: Int64?
    var totalBytes: Int64?
    var fraction: Double
    var stepIndex: Int
    var stepCount: Int
    var stepName: String

    var percent: Int {
        Int((min(max(fraction, 0), 1) * 100).rounded())
    }

    var message: String {
        switch phase {
        case .checkingSpace:
            return "Checking free space before downloading…"
        case .downloading, .opening:
            return transferMessage
        case .encoding, .finishing:
            return "Step \(stepIndex) of \(stepCount): \(stepName) — \(percent)%"
        case .queued:
            return stepName
        }
    }

    private var transferMessage: String {
        let verb = phase == .opening ? "Opening" : "Downloading"
        if let completedBytes, let totalBytes, totalBytes > 0 {
            return "\(verb) \(Self.megabytes(completedBytes)) of \(Self.megabytes(totalBytes)) (\(percent)%)"
        }
        if let completedBytes {
            return "\(verb) \(Self.megabytes(completedBytes)) (\(percent)%)"
        }
        if let totalBytes, totalBytes > 0 {
            let estimated = Int64((Double(totalBytes) * min(max(fraction, 0), 1)).rounded())
            return "\(verb) \(Self.megabytes(estimated)) of \(Self.megabytes(totalBytes)) (\(percent)%)"
        }
        return "\(verb) the original… \(percent)%"
    }

    static func megabytes(_ bytes: Int64) -> String {
        String(format: "%.1f MB", Double(max(bytes, 0)) / 1_000_000)
    }

    static func checkingSpace() -> CompressionProgress {
        CompressionProgress(
            phase: .checkingSpace,
            completedBytes: nil,
            totalBytes: nil,
            fraction: 0,
            stepIndex: 0,
            stepCount: 0,
            stepName: "Checking free space"
        )
    }

    static func transfer(
        phase: CompressionPhase,
        completedBytes: Int64?,
        totalBytes: Int64?,
        fraction: Double
    ) -> CompressionProgress {
        CompressionProgress(
            phase: phase,
            completedBytes: completedBytes,
            totalBytes: totalBytes,
            fraction: fraction,
            stepIndex: 0,
            stepCount: 0,
            stepName: phase == .opening ? "Opening" : "Downloading"
        )
    }

    static func encoding(step: Int, of count: Int, name: String, fraction: Double) -> CompressionProgress {
        CompressionProgress(
            phase: step >= count ? .finishing : .encoding,
            completedBytes: nil,
            totalBytes: nil,
            fraction: fraction,
            stepIndex: step,
            stepCount: count,
            stepName: name
        )
    }

    static func queued(_ message: String) -> CompressionProgress {
        CompressionProgress(
            phase: .queued,
            completedBytes: nil,
            totalBytes: nil,
            fraction: 0,
            stepIndex: 0,
            stepCount: 0,
            stepName: message
        )
    }
}

struct CompressionSaveProgress: Sendable, Equatable {
    var fraction: Double
    var message: String
    var completedBytes: Int64?
    var totalBytes: Int64?

    var percent: Int {
        Int((min(max(fraction, 0), 1) * 100).rounded())
    }

    static func step(_ message: String, fraction: Double) -> CompressionSaveProgress {
        CompressionSaveProgress(
            fraction: fraction,
            message: message,
            completedBytes: nil,
            totalBytes: nil
        )
    }

    static func bytes(_ verb: String, copied: Int64, total: Int64, fraction: Double) -> CompressionSaveProgress {
        let percent = Int((min(max(fraction, 0), 1) * 100).rounded())
        let message: String
        if total > 0 {
            message = "\(verb) \(CompressionProgress.megabytes(copied)) of \(CompressionProgress.megabytes(total)) (\(percent)%)"
        } else {
            message = "\(verb) \(CompressionProgress.megabytes(copied)) (\(percent)%)"
        }
        return CompressionSaveProgress(
            fraction: fraction,
            message: message,
            completedBytes: copied,
            totalBytes: total > 0 ? total : nil
        )
    }
}

struct CompressionSpaceReservation: Equatable, Sendable {
    var downloadBytes: Int64
    var compressedCopyBytes: Int64
    var marginBytes: Int64
    var fallbackNote: String?

    var totalBytes: Int64 {
        downloadBytes + compressedCopyBytes + marginBytes
    }
}

enum CompressionSpaceCheck {
    static let safetyMarginBytes: Int64 = 200_000_000
    static let unknownOriginalFallbackBytes: Int64 = 1_073_741_824

    static func needsDownload(_ item: InventoryItem) -> Bool {
        if item.source == .photos {
            return true
        }
        return item.cloudAvailability != .local
    }

    static func originalBytes(for item: InventoryItem) -> Int64 {
        item.byteCount ?? unknownOriginalFallbackBytes
    }

    static func reservation(
        for item: InventoryItem,
        settings: CompressionSettings = CompressionSettings()
    ) -> CompressionSpaceReservation {
        let original = originalBytes(for: item)
        let download = needsDownload(item) ? original : 0
        let margin = max(safetyMarginBytes, original / 10)
        let estimate = CompressionEstimate.make(
            metadata: .fromInventoryItem(item),
            settings: settings,
            codec: VideoCompressionService.preferredCodec()
        )
        if let estimated = estimate.estimatedByteCount, estimated > 0 {
            return CompressionSpaceReservation(
                downloadBytes: download,
                compressedCopyBytes: estimated,
                marginBytes: margin,
                fallbackNote: nil
            )
        }

        let compressedCopy = max(original / 2, 1)
        let fallback: String
        if item.byteCount == nil {
            fallback = "The original size and the compressed size could not be estimated, so the download reserve uses 1 GB and the compressed-copy reserve uses half of that."
        } else {
            fallback = "The compressed size could not be estimated, so the compressed-copy reserve uses half the original size."
        }
        return CompressionSpaceReservation(
            downloadBytes: download,
            compressedCopyBytes: compressedCopy,
            marginBytes: margin,
            fallbackNote: fallback
        )
    }

    static func requiredBytes(
        for item: InventoryItem,
        settings: CompressionSettings = CompressionSettings()
    ) -> Int64 {
        reservation(for: item, settings: settings).totalBytes
    }

    static func blockMessage(
        for item: InventoryItem,
        availableBytes: Int64?,
        settings: CompressionSettings = CompressionSettings()
    ) -> String? {
        let reservation = reservation(for: item, settings: settings)
        let needed = reservation.totalBytes
        guard let availableBytes else {
            return "iDiskFreer could not read free space on this iPhone. Remove items from the phone before using compression."
        }
        guard availableBytes < needed else { return nil }
        var message = """
        This iPhone does not have enough free space to download this video and hold the compressed copy. \
        Compression needs about \(ByteFormatting.string(for: needed)), and about \(ByteFormatting.string(for: availableBytes)) is free. \
        Remove items from the phone before using compression.
        """
        if let fallback = reservation.fallbackNote {
            message += " \(fallback)"
        }
        return message
    }
}

enum BatchDownloadCleanup {
    static func shouldDelete(finishedURL: URL, keeping keptURLs: [URL]) -> Bool {
        guard AppCacheService.contains(finishedURL) else { return false }
        let finished = finishedURL.standardizedFileURL.path
        return keptURLs.contains { $0.standardizedFileURL.path == finished } == false
    }
}
