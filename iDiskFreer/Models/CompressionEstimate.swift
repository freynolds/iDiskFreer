import AVFoundation
import CoreAudio
import Foundation

struct CompressionSourceMetadata: Sendable, Equatable {
    var duration: TimeInterval?
    var pixelWidth: Int?
    var pixelHeight: Int?
    var frameRate: Float?
    var originalByteCount: Int64?
    var videoCodec: String?
    var videoBitrate: Double?
    var audioCodec: String?
    var audioBitrate: Double?
    var audioFormatID: UInt32?
    var notes: [String]

    static func fromInventoryItem(_ item: InventoryItem) -> CompressionSourceMetadata {
        var notes: [String] = []
        if item.duration == nil {
            notes.append("Video length is unknown until the file is local.")
        }
        if item.pixelWidth == nil || item.pixelHeight == nil {
            notes.append("Video dimensions are unknown until the file is local.")
        }
        notes.append("Frames per second and track bitrates are unknown until the file is local.")
        return CompressionSourceMetadata(
            duration: item.duration,
            pixelWidth: item.pixelWidth,
            pixelHeight: item.pixelHeight,
            frameRate: nil,
            originalByteCount: item.byteCount,
            videoCodec: nil,
            videoBitrate: nil,
            audioCodec: nil,
            audioBitrate: nil,
            audioFormatID: nil,
            notes: notes
        )
    }
}

struct CompressionEstimate: Sendable, Equatable {
    var originalByteCount: Int64?
    var estimatedByteCount: Int64?
    var estimatedSavings: Int64?
    var originalVideoCodec: String
    var originalVideoBitrate: Double?
    var targetVideoBitrate: Int?
    var frameRate: Float?
    var duration: TimeInterval?
    var outputWidth: Int?
    var outputHeight: Int?
    var originalAudioCodec: String?
    var originalAudioBitrate: Double?
    var targetAudioBitrate: Int?
    var notes: [String]

    static func make(
        metadata: CompressionSourceMetadata,
        settings: CompressionSettings,
        codec: VideoCodecChoice
    ) -> CompressionEstimate {
        var notes = metadata.notes
        let duration = metadata.duration ?? 0
        let sourceWidth = metadata.pixelWidth ?? 1920
        let sourceHeight = metadata.pixelHeight ?? 1080
        if metadata.pixelWidth == nil || metadata.pixelHeight == nil {
            notes.append("Output size assumes 1920 × 1080 until dimensions are known.")
        }

        let output = VideoCompressionService.outputSize(
            for: CGSize(width: sourceWidth, height: sourceHeight),
            resolution: settings.resolution
        )
        let frameRate = metadata.frameRate ?? 30
        if metadata.frameRate == nil {
            notes.append("Frames per second unknown until the file is local; estimate assumes 30 fps.")
        }

        let targetVideoBitrate = VideoCompressionService.videoBitrate(
            width: Int(output.width),
            height: Int(output.height),
            frameRate: frameRate,
            quality: settings.quality,
            codec: codec
        )

        var originalVideoBitrate = metadata.videoBitrate
        if originalVideoBitrate == nil, let bytes = metadata.originalByteCount, duration > 0 {
            originalVideoBitrate = Double(bytes) * 8 / duration
            notes.append("Original bitrate is estimated from file size and video length.")
        }

        let audioFormat = metadata.audioFormatID.map { AudioFormatID($0) }
        let targetAudioBitrate = VideoCompressionService.audioBitrate(
            for: settings.audio,
            sourceFormat: audioFormat,
            sourceBitrate: metadata.audioBitrate
        )
        let effectiveAudioBitrate: Double?
        if let targetAudioBitrate {
            effectiveAudioBitrate = Double(targetAudioBitrate)
        } else if let audioBitrate = metadata.audioBitrate {
            effectiveAudioBitrate = audioBitrate
        } else if settings.audio == .aac128 {
            effectiveAudioBitrate = 128_000
        } else if settings.audio == .aac64 {
            effectiveAudioBitrate = 64_000
        } else {
            effectiveAudioBitrate = 128_000
            if metadata.audioBitrate == nil {
                notes.append("Audio bitrate unknown until the file is local; estimate assumes AAC 128 kbps.")
            }
        }

        var estimatedByteCount: Int64?
        if duration > 0 {
            let videoBytes = Double(targetVideoBitrate) * duration / 8
            let audioBytes = (effectiveAudioBitrate ?? 0) * duration / 8
            estimatedByteCount = Int64((videoBytes + audioBytes).rounded())
        } else if let original = metadata.originalByteCount, let originalVideoBitrate, originalVideoBitrate > 0 {
            let ratio = min(Double(targetVideoBitrate) / originalVideoBitrate, 1)
            estimatedByteCount = Int64((Double(original) * ratio).rounded())
            notes.append("Video length is unknown, so result size is scaled from the original file size.")
        }

        let savings: Int64?
        if let original = metadata.originalByteCount, let estimatedByteCount {
            savings = max(original - estimatedByteCount, 0)
        } else if duration > 0 {
            savings = VideoCompressionService.estimatedSavingsBytes(
                originalBitrate: originalVideoBitrate,
                targetBitrate: Double(targetVideoBitrate),
                duration: duration
            )
        } else {
            savings = nil
        }

        return CompressionEstimate(
            originalByteCount: metadata.originalByteCount,
            estimatedByteCount: estimatedByteCount,
            estimatedSavings: savings,
            originalVideoCodec: metadata.videoCodec ?? "Unknown until the file is local",
            originalVideoBitrate: originalVideoBitrate,
            targetVideoBitrate: targetVideoBitrate,
            frameRate: metadata.frameRate,
            duration: metadata.duration,
            outputWidth: Int(output.width),
            outputHeight: Int(output.height),
            originalAudioCodec: metadata.audioCodec,
            originalAudioBitrate: metadata.audioBitrate,
            targetAudioBitrate: targetAudioBitrate ?? effectiveAudioBitrate.map { Int($0.rounded()) },
            notes: Array(Set(notes)).sorted()
        )
    }
}
