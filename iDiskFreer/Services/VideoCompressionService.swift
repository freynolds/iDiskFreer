import AVFoundation
import CoreMedia
import Foundation
import Photos
import VideoToolbox

enum CompressionQuality: String, CaseIterable, Identifiable, Sendable {
    case high
    case balanced
    case small

    var id: String { rawValue }

    var title: String {
        switch self {
        case .high: "High"
        case .balanced: "Balanced"
        case .small: "Small"
        }
    }

    var hevcBitsPerPixel: Double {
        switch self {
        case .high: 0.10
        case .balanced: 0.06
        case .small: 0.035
        }
    }
}

enum CompressionResolution: String, CaseIterable, Identifiable, Sendable {
    case original
    case p1080
    case p720
    case p480

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: "Original"
        case .p1080: "1080p"
        case .p720: "720p"
        case .p480: "480p"
        }
    }

    var maxLongSide: Int? {
        switch self {
        case .original: nil
        case .p1080: 1920
        case .p720: 1280
        case .p480: 854
        }
    }
}

enum CompressionAudioMode: String, CaseIterable, Identifiable, Sendable {
    case automatic
    case keep
    case aac128
    case aac64

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .keep: "Keep original"
        case .aac128: "AAC 128 kbps"
        case .aac64: "AAC 64 kbps"
        }
    }
}

struct CompressionSettings: Sendable {
    var quality: CompressionQuality = .balanced
    var resolution: CompressionResolution = .p1080
    var audio: CompressionAudioMode = .automatic
}

struct VideoCodecChoice: Sendable, Equatable {
    let codec: AVVideoCodecType
    let name: String

    static let hevc = VideoCodecChoice(codec: .hevc, name: "HEVC")
    static let h264 = VideoCodecChoice(codec: .h264, name: "H.264")
}

struct CompressionResult: Sendable {
    let outputURL: URL
    let originalByteCount: Int64
    let compressedByteCount: Int64
    let codecName: String
    let audioSummary: String
    let outputWidth: Int
    let outputHeight: Int
    let originalVideoCodec: String
    let originalVideoBitrate: Double?
    let targetVideoBitrate: Int
    let estimatedVideoSavings: Int64?
    let originalAudioCodec: String?
    let originalAudioBitrate: Double?
    let targetAudioBitrate: Int?
    let estimatedAudioSavings: Int64?
}

enum VideoCompressionError: LocalizedError {
    case notAVideo
    case sourceUnavailable
    case noVideoTrack
    case writerFailed(String)
    case cancelled
    case insufficientSpace(String)

    var errorDescription: String? {
        switch self {
        case .notAVideo:
            "Only videos can be compressed."
        case .sourceUnavailable:
            "The original video could not be opened."
        case .noVideoTrack:
            "This file has no video track to compress."
        case .writerFailed(let message):
            message
        case .cancelled:
            "Compression was cancelled."
        case .insufficientSpace(let message):
            message
        }
    }
}

enum VideoCompressionService {
    static func preferredCodec() -> VideoCodecChoice {
        if canEncode(kCMVideoCodecType_HEVC) {
            return .hevc
        }
        return .h264
    }

    static func strongerCodecIfWritable() -> VideoCodecChoice? {
        // AV1 compresses more than HEVC, but this SDK's AVAssetWriter codec list
        // has no AV1 type, so the app must not offer it.
        nil
    }

    static func canEncode(_ codec: CMVideoCodecType) -> Bool {
        var encoderList: CFArray?
        let status = VTCopyVideoEncoderList(nil, &encoderList)
        guard status == noErr, let encoders = encoderList as? [[String: Any]] else {
            return codec == kCMVideoCodecType_HEVC
                ? AVAssetExportSession.allExportPresets().contains(AVAssetExportPresetHEVC1920x1080)
                : true
        }
        return encoders.contains { entry in
            (entry[kVTVideoEncoderList_CodecType as String] as? Int).map { CMVideoCodecType($0) } == codec
        }
    }

    static func outputSize(for source: CGSize, resolution: CompressionResolution) -> CGSize {
        let width = abs(source.width)
        let height = abs(source.height)
        guard width > 0, height > 0 else {
            return CGSize(width: 1280, height: 720)
        }
        let longSide = max(width, height)
        let scale: CGFloat
        if let maxLongSide = resolution.maxLongSide, longSide > CGFloat(maxLongSide) {
            scale = CGFloat(maxLongSide) / longSide
        } else {
            scale = 1
        }
        return CGSize(
            width: even(Int((width * scale).rounded())),
            height: even(Int((height * scale).rounded()))
        )
    }

    static func videoBitrate(
        width: Int,
        height: Int,
        frameRate: Float,
        quality: CompressionQuality,
        codec: VideoCodecChoice
    ) -> Int {
        let fps = Double(max(frameRate, 24))
        let pixels = Double(max(width, 2) * max(height, 2))
        var bitsPerPixel = quality.hevcBitsPerPixel
        if codec.codec == .h264 {
            bitsPerPixel *= 1.6
        }
        let bitrate = Int(pixels * fps * bitsPerPixel)
        return min(max(bitrate, 400_000), 40_000_000)
    }

    static func shouldCompressAudio(formatID: AudioFormatID?, estimatedBitrate: Double?) -> Bool {
        guard let formatID else { return false }
        if formatID != kAudioFormatMPEG4AAC {
            return true
        }
        if let estimatedBitrate, estimatedBitrate > 160_000 {
            return true
        }
        return false
    }

    static func estimatedSavingsBytes(originalBitrate: Double?, targetBitrate: Double?, duration: TimeInterval) -> Int64? {
        guard let originalBitrate, let targetBitrate, originalBitrate > 0, duration > 0 else {
            return nil
        }
        let savedBits = max(0, originalBitrate - targetBitrate) * duration
        return Int64((savedBits / 8).rounded())
    }

    static func bitrateLabel(_ bitsPerSecond: Double?) -> String {
        guard let bitsPerSecond, bitsPerSecond > 0 else { return "Unknown" }
        if bitsPerSecond >= 1_000_000 {
            return String(format: "%.1f Mbps", bitsPerSecond / 1_000_000)
        }
        return String(format: "%.0f kbps", bitsPerSecond / 1_000)
    }

    static func videoCodecName(for subtype: FourCharCode?) -> String {
        guard let subtype else { return "Unknown" }
        switch subtype {
        case kCMVideoCodecType_HEVC, 0x68766331, 0x68657631: // hvc1, hev1
            return "HEVC"
        case kCMVideoCodecType_H264, 0x61766331, 0x61766333: // avc1, avc3
            return "H.264"
        case kCMVideoCodecType_AppleProRes422:
            return "ProRes 422"
        case kCMVideoCodecType_AppleProRes4444:
            return "ProRes 4444"
        default:
            return fourCC(subtype)
        }
    }

    static func audioCodecName(for formatID: AudioFormatID?) -> String {
        guard let formatID else { return "Unknown" }
        switch formatID {
        case kAudioFormatMPEG4AAC:
            return "AAC"
        case kAudioFormatMPEG4AAC_HE:
            return "HE-AAC"
        case kAudioFormatLinearPCM:
            return "Linear PCM"
        case kAudioFormatAppleLossless:
            return "Apple Lossless"
        case kAudioFormatAC3:
            return "AC-3"
        case kAudioFormatEnhancedAC3:
            return "E-AC-3"
        case kAudioFormatMPEGLayer3:
            return "MP3"
        default:
            return fourCC(formatID)
        }
    }

    static func audioBitrate(for mode: CompressionAudioMode, sourceFormat: AudioFormatID?, sourceBitrate: Double?) -> Int? {
        switch mode {
        case .keep:
            return nil
        case .aac128:
            return 128_000
        case .aac64:
            return 64_000
        case .automatic:
            return shouldCompressAudio(formatID: sourceFormat, estimatedBitrate: sourceBitrate) ? 128_000 : nil
        }
    }

    static func compress(
        asset: AVAsset,
        originalByteCount: Int64,
        settings: CompressionSettings,
        outputURL: URL,
        cancelFlag: CompressionCancelFlag,
        progress: @escaping @Sendable (CompressionProgress) -> Void
    ) async throws -> CompressionResult {
        let box = AssetBox(asset)
        return try await Task.detached(priority: .userInitiated) {
            try compressSynchronously(
                asset: box.asset,
                originalByteCount: originalByteCount,
                settings: settings,
                outputURL: outputURL,
                cancelFlag: cancelFlag,
                progress: progress
            )
        }.value
    }

    static func loadPhotoAsset(
        localIdentifier: String,
        expectedBytes: Int64?,
        cancelFlag: CompressionCancelFlag,
        progress: @escaping @Sendable (CompressionProgress) -> Void
    ) async throws -> AVAsset {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = fetch.firstObject else {
            throw VideoCompressionError.sourceUnavailable
        }
        progress(.transfer(phase: .downloading, completedBytes: 0, totalBytes: expectedBytes, fraction: 0))
        return try await withCheckedThrowingContinuation { continuation in
            let resumeOnce = ResumeOnce()
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .original
            options.progressHandler = { value, _, stop, _ in
                if cancelFlag.isCancelled {
                    stop.pointee = true
                    return
                }
                let completed = expectedBytes.map { Int64((Double($0) * value).rounded()) }
                progress(.transfer(phase: .downloading, completedBytes: completed, totalBytes: expectedBytes, fraction: value))
            }
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                if cancelFlag.isCancelled {
                    resumeOnce.run { continuation.resume(throwing: VideoCompressionError.cancelled) }
                    return
                }
                if let error = info?[PHImageErrorKey] as? Error {
                    resumeOnce.run { continuation.resume(throwing: error) }
                    return
                }
                guard let avAsset else {
                    resumeOnce.run { continuation.resume(throwing: VideoCompressionError.sourceUnavailable) }
                    return
                }
                progress(.transfer(phase: .downloading, completedBytes: expectedBytes, totalBytes: expectedBytes, fraction: 1))
                let box = AssetBox(avAsset)
                resumeOnce.run { continuation.resume(returning: box.asset) }
            }
        }
    }

    static func prepareFileForCompression(
        folderURL: URL,
        relativePath: String,
        expectedBytes: Int64?,
        cancelFlag: CompressionCancelFlag,
        progress: @escaping @Sendable (CompressionProgress) -> Void
    ) async throws -> URL {
        try cancelFlag.throwIfCancelled()
        let fileURL = DriveInventoryService.fileURL(folderURL: folderURL, relativePath: relativePath)
        let values = try? fileURL.resourceValues(forKeys: [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
            .fileSizeKey,
            .fileAllocatedSizeKey,
        ])
        let total = expectedBytes ?? values?.fileSize.map(Int64.init)
        if values?.isUbiquitousItem == true, values?.ubiquitousItemDownloadingStatus == .notDownloaded {
            AppLog.nonisolatedInfo("compress downloading iCloud file \(relativePath)")
            progress(.transfer(phase: .downloading, completedBytes: 0, totalBytes: total, fraction: 0))
            try FileManager.default.startDownloadingUbiquitousItem(at: fileURL)
            try await waitForDownload(fileURL, totalBytes: total, cancelFlag: cancelFlag, progress: progress)
        } else {
            let size = values?.fileAllocatedSize.map(Int64.init) ?? values?.fileSize.map(Int64.init) ?? total
            progress(.transfer(phase: .opening, completedBytes: size, totalBytes: size ?? total, fraction: 1))
        }
        try cancelFlag.throwIfCancelled()
        return fileURL
    }

    static func savePhotoCopy(from url: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .video, fileURL: url, options: nil)
        }
    }

    static func replacePhoto(localIdentifier: String, compressedURL: URL) async throws {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = fetch.firstObject else {
            throw VideoCompressionError.sourceUnavailable
        }
        guard asset.canPerform(.content) else {
            try await savePhotoCopy(from: compressedURL)
            try await PhotosInventoryService.deleteAssets(localIdentifiers: [localIdentifier])
            return
        }

        let input = try await requestEditingInput(for: asset)
        let output = PHContentEditingOutput(contentEditingInput: input)
        if FileManager.default.fileExists(atPath: output.renderedContentURL.path) {
            try FileManager.default.removeItem(at: output.renderedContentURL)
        }
        try FileManager.default.copyItem(at: compressedURL, to: output.renderedContentURL)
        output.adjustmentData = PHAdjustmentData(
            formatIdentifier: "com.freynolds.iDiskFreer.compress",
            formatVersion: "1",
            data: Data("hevc".utf8)
        )
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: asset).contentEditingOutput = output
        }
    }

    static func saveFileCopy(folderURL: URL, relativePath: String, compressedURL: URL) throws -> String {
        let original = DriveInventoryService.fileURL(folderURL: folderURL, relativePath: relativePath)
        let directory = original.deletingLastPathComponent()
        let stem = original.deletingPathExtension().lastPathComponent
        var candidate = "\(stem)-compressed.mov"
        var index = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
            candidate = "\(stem)-compressed-\(index).mov"
            index += 1
        }
        let destination = directory.appendingPathComponent(candidate)
        try coordinatedWrite(to: destination) { url in
            try FileManager.default.copyItem(at: compressedURL, to: url)
        }
        let parent = (relativePath as NSString).deletingLastPathComponent
        return parent.isEmpty ? candidate : "\(parent)/\(candidate)"
    }

    static func replaceFile(folderURL: URL, relativePath: String, compressedURL: URL) throws {
        let destination = DriveInventoryService.fileURL(folderURL: folderURL, relativePath: relativePath)
        try coordinatedWrite(to: destination) { url in
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: compressedURL)
            } else {
                try FileManager.default.copyItem(at: compressedURL, to: url)
            }
        }
    }

    private static func compressSynchronously(
        asset: AVAsset,
        originalByteCount: Int64,
        settings: CompressionSettings,
        outputURL: URL,
        cancelFlag: CompressionCancelFlag,
        progress: @escaping @Sendable (CompressionProgress) -> Void
    ) throws -> CompressionResult {
        let stepCount = 5
        try cancelFlag.throwIfCancelled()
        progress(.encoding(step: 1, of: stepCount, name: "Reading video tracks", fraction: 0))
        let semaphore = DispatchSemaphore(value: 0)
        var loadedTracks: [AVAssetTrack] = []
        var loadError: Error?
        asset.loadTracks(withMediaType: .video) { tracks, error in
            loadedTracks = tracks ?? []
            loadError = error
            semaphore.signal()
        }
        semaphore.wait()
        if let loadError { throw loadError }
        guard let videoTrack = loadedTracks.first else {
            throw VideoCompressionError.noVideoTrack
        }

        var audioTracks: [AVAssetTrack] = []
        let audioSemaphore = DispatchSemaphore(value: 0)
        asset.loadTracks(withMediaType: .audio) { tracks, _ in
            audioTracks = tracks ?? []
            audioSemaphore.signal()
        }
        audioSemaphore.wait()
        try cancelFlag.throwIfCancelled()
        progress(.encoding(step: 2, of: stepCount, name: "Preparing the encoder", fraction: 0))

        let naturalSize = videoTrack.naturalSize
        let transform = videoTrack.preferredTransform
        let rendered = naturalSize.applying(transform)
        let sourceSize = CGSize(width: abs(rendered.width), height: abs(rendered.height))
        let outputSize = outputSize(for: sourceSize, resolution: settings.resolution)
        let codec = preferredCodec()
        let frameRate = videoTrack.nominalFrameRate
        let bitrate = videoBitrate(
            width: Int(outputSize.width),
            height: Int(outputSize.height),
            frameRate: frameRate,
            quality: settings.quality,
            codec: codec
        )

        let audioTrack = audioTracks.first
        let audioFormat = audioFormatID(for: audioTrack)
        let audioSourceBitrate = audioTrack.map { Double($0.estimatedDataRate) }
        let originalVideoBitrate = Double(videoTrack.estimatedDataRate)
        let originalVideoCodec = videoCodecName(for: videoSubtype(for: videoTrack))
        let durationSeconds = max(CMTimeGetSeconds(asset.duration), 0)
        let targetAudioBitrate = audioBitrate(
            for: settings.audio,
            sourceFormat: audioFormat,
            sourceBitrate: audioSourceBitrate
        )
        let effectiveTargetAudioBitrate = targetAudioBitrate.map(Double.init) ?? audioSourceBitrate
        let estimatedVideoSavings = estimatedSavingsBytes(
            originalBitrate: originalVideoBitrate,
            targetBitrate: Double(bitrate),
            duration: durationSeconds
        )
        let estimatedAudioSavings = estimatedSavingsBytes(
            originalBitrate: audioSourceBitrate,
            targetBitrate: effectiveTargetAudioBitrate,
            duration: durationSeconds
        )
        let audioSummary: String
        if audioTrack == nil {
            audioSummary = "No audio track"
        } else if let targetAudioBitrate {
            audioSummary = "Target audio AAC \(targetAudioBitrate / 1000) kbps"
        } else {
            audioSummary = "Keeping the original audio bitrate"
        }

        AppLog.nonisolatedInfo(
            "compress start codec=\(codec.name) size=\(Int(outputSize.width))x\(Int(outputSize.height)) bitrate=\(bitrate) audio=\(audioSummary)"
        )

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }

        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)

        let readerVideo = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ]
        )
        readerVideo.alwaysCopiesSampleData = false
        guard reader.canAdd(readerVideo) else {
            throw VideoCompressionError.writerFailed("Could not read the video track.")
        }
        reader.add(readerVideo)

        let writerVideo = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: codec.codec,
                AVVideoWidthKey: Int(outputSize.width),
                AVVideoHeightKey: Int(outputSize.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitrate,
                    AVVideoExpectedSourceFrameRateKey: frameRate > 0 ? frameRate : 30,
                ],
            ]
        )
        writerVideo.expectsMediaDataInRealTime = false
        writerVideo.transform = transform
        guard writer.canAdd(writerVideo) else {
            throw VideoCompressionError.writerFailed("This device cannot write \(codec.name) video.")
        }
        writer.add(writerVideo)

        var readerAudio: AVAssetReaderTrackOutput?
        var writerAudio: AVAssetWriterInput?
        if let audioTrack {
            if let targetAudioBitrate {
                let output = AVAssetReaderTrackOutput(
                    track: audioTrack,
                    outputSettings: [
                        AVFormatIDKey: kAudioFormatLinearPCM,
                        AVLinearPCMIsFloatKey: false,
                        AVLinearPCMBitDepthKey: 16,
                        AVLinearPCMIsNonInterleaved: false,
                    ]
                )
                let input = AVAssetWriterInput(
                    mediaType: .audio,
                    outputSettings: [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 44_100,
                        AVNumberOfChannelsKey: 2,
                        AVEncoderBitRateKey: targetAudioBitrate,
                    ]
                )
                readerAudio = output
                writerAudio = input
            } else {
                let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
                let hint = audioTrack.formatDescriptions.first.map { $0 as! CMFormatDescription }
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
                readerAudio = output
                writerAudio = input
            }
            if let readerAudio, let writerAudio, reader.canAdd(readerAudio), writer.canAdd(writerAudio) {
                reader.add(readerAudio)
                writer.add(writerAudio)
            } else {
                readerAudio = nil
                writerAudio = nil
            }
        }

        try cancelFlag.throwIfCancelled()
        progress(.encoding(step: 3, of: stepCount, name: "Encoding video", fraction: 0))

        guard reader.startReading() else {
            throw reader.error ?? VideoCompressionError.writerFailed("Could not start reading the video.")
        }
        guard writer.startWriting() else {
            throw writer.error ?? VideoCompressionError.writerFailed("Could not start writing the compressed video.")
        }
        writer.startSession(atSourceTime: .zero)

        let duration = max(CMTimeGetSeconds(asset.duration), 0.1)
        let videoQueue = DispatchQueue(label: "com.freynolds.iDiskFreer.compress.video")
        let audioQueue = DispatchQueue(label: "com.freynolds.iDiskFreer.compress.audio")
        let group = DispatchGroup()
        let failure = CompressionFailure()
        let videoDone = CompressionFailure()
        let audioDone = CompressionFailure()

        group.enter()
        writerVideo.requestMediaDataWhenReady(on: videoQueue) {
            while writerVideo.isReadyForMoreMediaData {
                if reader.status == .failed {
                    failure.store(reader.error)
                    finishInput(writerVideo, group: group, done: videoDone)
                    return
                }
                if cancelFlag.isCancelled {
                    failure.store(VideoCompressionError.cancelled)
                    finishInput(writerVideo, group: group, done: videoDone)
                    return
                }
                guard let sample = readerVideo.copyNextSampleBuffer() else {
                    finishInput(writerVideo, group: group, done: videoDone)
                    return
                }
                let time = CMSampleBufferGetPresentationTimeStamp(sample)
                let fraction = min(max(CMTimeGetSeconds(time) / duration, 0), 0.99)
                progress(.encoding(step: 3, of: stepCount, name: "Encoding video", fraction: fraction))
                if !writerVideo.append(sample) {
                    failure.store(writer.error)
                    finishInput(writerVideo, group: group, done: videoDone)
                    return
                }
            }
        }

        if let readerAudio, let writerAudio {
            group.enter()
            progress(.encoding(step: 4, of: stepCount, name: "Encoding audio", fraction: 0.5))
            writerAudio.requestMediaDataWhenReady(on: audioQueue) {
                while writerAudio.isReadyForMoreMediaData {
                    if cancelFlag.isCancelled {
                        failure.store(VideoCompressionError.cancelled)
                        finishInput(writerAudio, group: group, done: audioDone)
                        return
                    }
                    guard let sample = readerAudio.copyNextSampleBuffer() else {
                        finishInput(writerAudio, group: group, done: audioDone)
                        return
                    }
                    if !writerAudio.append(sample) {
                        failure.store(writer.error)
                        finishInput(writerAudio, group: group, done: audioDone)
                        return
                    }
                }
            }
        }

        group.wait()
        try cancelFlag.throwIfCancelled()
        progress(.encoding(step: 5, of: stepCount, name: "Finishing the compressed file", fraction: 0.99))

        let finish = DispatchSemaphore(value: 0)
        writer.finishWriting {
            finish.signal()
        }
        finish.wait()

        if let error = failure.error ?? writer.error ?? reader.error {
            throw error
        }
        guard writer.status == .completed else {
            throw VideoCompressionError.writerFailed("The compressed video was not written.")
        }

        let compressedSize = (try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        progress(.encoding(step: 5, of: stepCount, name: "Finishing the compressed file", fraction: 1))
        AppLog.nonisolatedInfo(
            "compress finished original=\(originalByteCount) compressed=\(compressedSize) codec=\(codec.name)"
        )
        return CompressionResult(
            outputURL: outputURL,
            originalByteCount: originalByteCount,
            compressedByteCount: compressedSize,
            codecName: codec.name,
            audioSummary: audioSummary,
            outputWidth: Int(outputSize.width),
            outputHeight: Int(outputSize.height),
            originalVideoCodec: originalVideoCodec,
            originalVideoBitrate: originalVideoBitrate > 0 ? originalVideoBitrate : nil,
            targetVideoBitrate: bitrate,
            estimatedVideoSavings: estimatedVideoSavings,
            originalAudioCodec: audioTrack == nil ? nil : audioCodecName(for: audioFormat),
            originalAudioBitrate: audioSourceBitrate.flatMap { $0 > 0 ? $0 : nil },
            targetAudioBitrate: targetAudioBitrate ?? audioSourceBitrate.map { Int($0.rounded()) },
            estimatedAudioSavings: audioTrack == nil ? nil : estimatedAudioSavings
        )
    }

    private static func waitForDownload(
        _ fileURL: URL,
        totalBytes: Int64?,
        cancelFlag: CompressionCancelFlag,
        progress: @escaping @Sendable (CompressionProgress) -> Void
    ) async throws {
        for _ in 0..<600 {
            try Task.checkCancellation()
            try cancelFlag.throwIfCancelled()
            let values = try fileURL.resourceValues(forKeys: [
                .ubiquitousItemDownloadingStatusKey,
                .ubiquitousItemIsDownloadingKey,
                .fileSizeKey,
                .fileAllocatedSizeKey,
                .totalFileAllocatedSizeKey,
            ])
            let downloaded = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
            let total = totalBytes ?? (values.fileSize.map(Int64.init))
            let fraction: Double
            if let total, total > 0 {
                fraction = min(max(Double(downloaded) / Double(total), 0), 0.99)
            } else {
                fraction = downloaded > 0 ? 0.5 : 0
            }
            progress(.transfer(phase: .downloading, completedBytes: downloaded, totalBytes: total, fraction: fraction))
            if values.ubiquitousItemDownloadingStatus == .current || values.ubiquitousItemDownloadingStatus == .downloaded {
                progress(.transfer(phase: .downloading, completedBytes: total ?? downloaded, totalBytes: total ?? downloaded, fraction: 1))
                return
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw VideoCompressionError.writerFailed("The iCloud video did not finish downloading.")
    }

    private static func requestEditingInput(for asset: PHAsset) async throws -> PHContentEditingInput {
        try await withCheckedThrowingContinuation { continuation in
            let resumeOnce = ResumeOnce()
            let options = PHContentEditingInputRequestOptions()
            options.isNetworkAccessAllowed = true
            asset.requestContentEditingInput(with: options) { input, info in
                if let input {
                    let box = EditingInputBox(input)
                    resumeOnce.run { continuation.resume(returning: box.input) }
                    return
                }
                let error = (info[PHContentEditingInputErrorKey] as? Error) ?? VideoCompressionError.sourceUnavailable
                resumeOnce.run { continuation.resume(throwing: error) }
            }
        }
    }

    private static func coordinatedWrite(to url: URL, body: (URL) throws -> Void) throws {
        var coordinatorError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinatorError) { writableURL in
            do {
                try body(writableURL)
            } catch {
                writeError = error
            }
        }
        if let coordinatorError { throw coordinatorError }
        if let writeError { throw writeError }
    }

    private static func videoSubtype(for track: AVAssetTrack) -> FourCharCode? {
        guard let description = track.formatDescriptions.first else { return nil }
        return CMFormatDescriptionGetMediaSubType(description as! CMFormatDescription)
    }

    private static func fourCC(_ value: FourCharCode) -> String {
        let bytes = [
            UInt8((value >> 24) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8(value & 0xff),
        ]
        let text = String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? "Unknown" : text
    }

    private static func audioFormatID(for track: AVAssetTrack?) -> AudioFormatID? {
        guard
            let track,
            let description = track.formatDescriptions.first
        else {
            return nil
        }
        let format = description as! CMAudioFormatDescription
        return CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mFormatID
    }

    private static func finishInput(_ input: AVAssetWriterInput, group: DispatchGroup, done: CompressionFailure) {
        if done.markFinished() {
            input.markAsFinished()
            group.leave()
        }
    }

    private static func even(_ value: Int) -> Int {
        let clamped = max(value, 2)
        return clamped.isMultiple(of: 2) ? clamped : clamped - 1
    }
}

private final class AssetBox: @unchecked Sendable {
    let asset: AVAsset
    init(_ asset: AVAsset) { self.asset = asset }
}

private final class EditingInputBox: @unchecked Sendable {
    let input: PHContentEditingInput
    init(_ input: PHContentEditingInput) { self.input = input }
}

private final class CompressionFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Error?

    var error: Error? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func store(_ error: Error?) {
        guard let error else { return }
        lock.lock()
        if stored == nil {
            stored = error
        }
        lock.unlock()
    }

    func markFinished() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard stored == nil else { return false }
        stored = VideoCompressionError.cancelled
        return true
    }
}
