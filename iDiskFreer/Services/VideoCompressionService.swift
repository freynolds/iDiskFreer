import AVFoundation
import CoreLocation
import CoreMedia
import Foundation
import Photos
import VideoToolbox

enum CompressionQuality: String, CaseIterable, Identifiable, Sendable {
    case higher
    case high
    case balanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .higher: "Higher"
        case .high: "High"
        case .balanced: "Balanced"
        }
    }

    var hevcBitsPerPixel: Double {
        switch self {
        case .higher: 0.16
        case .high: 0.10
        case .balanced: 0.06
        }
    }

    var maxVideoBitrate: Int {
        switch self {
        case .higher: 80_000_000
        case .high: 40_000_000
        case .balanced: 40_000_000
        }
    }

    static let defaultsKey = "iDiskFreer.compressionQuality"

    static func restored(from defaults: UserDefaults = .standard) -> CompressionQuality {
        guard let raw = defaults.string(forKey: defaultsKey) else { return .balanced }
        if raw == "small" { return .balanced }
        return CompressionQuality(rawValue: raw) ?? .balanced
    }

    func persist(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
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
    let originalURL: URL?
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

    static func isCancelled(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let compression = error as? VideoCompressionError, case .cancelled = compression {
            return true
        }
        return false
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

    struct EncodedVideoLayout: Equatable {
        var bufferWidth: Int
        var bufferHeight: Int
        var displayWidth: Int
        var displayHeight: Int
        var transform: CGAffineTransform
    }

    /// Pixel buffers stay in the track’s encoded orientation. The preferred
    /// transform is what turns that buffer into the landscape or portrait image
    /// the user sees. The writer dimensions have to match the buffers; copying
    /// the transform on top of the already-rotated display size turns the
    /// picture sideways.
    static func encodedLayout(
        naturalSize: CGSize,
        preferredTransform: CGAffineTransform,
        resolution: CompressionResolution
    ) -> EncodedVideoLayout {
        let buffer = CGSize(width: abs(naturalSize.width), height: abs(naturalSize.height))
        let scaled = outputSize(for: buffer, resolution: resolution)
        let scaleX = buffer.width > 0 ? scaled.width / buffer.width : 1
        let scaleY = buffer.height > 0 ? scaled.height / buffer.height : 1
        var transform = preferredTransform
        transform.tx *= scaleX
        transform.ty *= scaleY
        let display = orientedDisplaySize(buffer: scaled, transform: transform)
        return EncodedVideoLayout(
            bufferWidth: Int(scaled.width),
            bufferHeight: Int(scaled.height),
            displayWidth: Int(display.width),
            displayHeight: Int(display.height),
            transform: transform
        )
    }

    static func orientedDisplaySize(buffer: CGSize, transform: CGAffineTransform) -> CGSize {
        let rect = CGRect(origin: .zero, size: buffer).applying(transform).standardized
        let width = abs(rect.width)
        let height = abs(rect.height)
        guard width >= 2, height >= 2 else { return buffer }
        return CGSize(
            width: CGFloat(even(Int(width.rounded()))),
            height: CGFloat(even(Int(height.rounded())))
        )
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
        return min(max(bitrate, 400_000), quality.maxVideoBitrate)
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
        photoLocalIdentifier: String? = nil,
        originalURL: URL? = nil,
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
                photoLocalIdentifier: photoLocalIdentifier,
                originalURL: originalURL ?? (box.asset as? AVURLAsset)?.url,
                progress: progress
            )
        }.value
    }

    static func loadSourceMetadata(for item: InventoryItem) async -> CompressionSourceMetadata {
        var metadata = CompressionSourceMetadata.fromInventoryItem(item)
        if let identifier = item.photoLocalIdentifier {
            if let local = await loadLocalPhotoMetadata(localIdentifier: identifier) {
                return local
            }
            return metadata
        }
        if item.cloudAvailability == .local, let path = item.fileURLString, let url = URL(string: path) {
            if let local = await loadFileMetadata(url: url, originalByteCount: item.byteCount) {
                return local
            }
        }
        return metadata
    }

    static func loadPhotoAsset(
        localIdentifier: String,
        expectedBytes: Int64?,
        cancelFlag: CompressionCancelFlag,
        progress: @escaping @Sendable (CompressionProgress) -> Void
    ) async throws -> (asset: AVAsset, sourceURL: URL?) {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = fetch.firstObject else {
            throw VideoCompressionError.sourceUnavailable
        }
        let resources = PHAssetResource.assetResources(for: asset)
        let resource = resources.first { $0.type == .fullSizeVideo }
            ?? resources.first { $0.type == .video }
        let totalBytes = expectedBytes ?? PhotosInventoryService.resourceByteCount(of: resource)
        progress(.transfer(phase: .downloading, completedBytes: 0, totalBytes: totalBytes, fraction: 0))

        if let resource {
            do {
                let fileURL = try await downloadPhotoResource(
                    resource,
                    totalBytes: totalBytes,
                    cancelFlag: cancelFlag,
                    progress: progress
                )
                progress(.transfer(phase: .downloading, completedBytes: totalBytes, totalBytes: totalBytes, fraction: 1))
                return (AVURLAsset(url: fileURL), fileURL)
            } catch {
                if VideoCompressionError.isCancelled(error) || cancelFlag.isCancelled {
                    throw VideoCompressionError.cancelled
                }
                AppLog.nonisolatedInfo("photo resource download fell back to AVAsset request \(error.localizedDescription)")
            }
        }

        let avAsset = try await requestPhotoAVAsset(
            asset,
            totalBytes: totalBytes,
            cancelFlag: cancelFlag,
            progress: progress
        )
        return (avAsset, (avAsset as? AVURLAsset)?.url)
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
        } else if values?.isUbiquitousItem == true,
                  values?.ubiquitousItemDownloadingStatus != .current,
                  values?.ubiquitousItemDownloadingStatus != .downloaded {
            AppLog.nonisolatedInfo("compress waiting for iCloud file \(relativePath)")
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

    struct PhotoLibraryUpdate: Sendable {
        var addedLocalIdentifier: String?
        var removedLocalIdentifiers: [String] = []
        var updatedLocalIdentifier: String?
        var deleteCancelled = false
        var deleteFailedMessage: String?
    }

    static func savePhotoCopy(
        from url: URL,
        photoLocalIdentifier: String? = nil,
        progress: (@Sendable (CompressionSaveProgress) -> Void)? = nil
    ) async throws -> String? {
        progress?(.step("Saving the compressed copy to Photos…", fraction: 0.15))
        let capture = photoLocalIdentifier.flatMap(photoCaptureMetadata(for:))
        var placeholder: PHObjectPlaceholder?
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .video, fileURL: url, options: nil)
            request.creationDate = capture?.creationDate
            request.location = capture?.location
            placeholder = request.placeholderForCreatedAsset
        }
        progress?(.step("Keeping the original date and location…", fraction: 0.75))
        let identifier = placeholder?.localIdentifier
        if let identifier {
            try await applyPhotoCaptureMetadata(localIdentifier: identifier, capture: capture)
        }
        progress?(.step("Saved the compressed copy.", fraction: 1))
        return identifier
    }

    static func replacePhoto(
        localIdentifier: String,
        compressedURL: URL,
        progress: (@Sendable (CompressionSaveProgress) -> Void)? = nil
    ) async throws -> PhotoLibraryUpdate {
        let added = try await savePhotoCopy(
            from: compressedURL,
            photoLocalIdentifier: localIdentifier,
            progress: progress
        )
        progress?(.step("Confirm the delete in Photos. The compressed copy is already saved.", fraction: 0.9))
        do {
            try await PhotosInventoryService.deleteAssets(localIdentifiers: [localIdentifier])
        } catch {
            if PhotosInventoryService.isDeleteCancelled(error) {
                progress?(.step("Saved the compressed copy. The original was kept.", fraction: 1))
                return PhotoLibraryUpdate(addedLocalIdentifier: added, deleteCancelled: true)
            }
            let message = ErrorText.detailed(
                error,
                context: "The compressed copy was saved, but Photos did not delete the original"
            )
            return PhotoLibraryUpdate(addedLocalIdentifier: added, deleteFailedMessage: message)
        }
        progress?(.step("Moved the original to Recently Deleted.", fraction: 1))
        return PhotoLibraryUpdate(
            addedLocalIdentifier: added,
            removedLocalIdentifiers: [localIdentifier]
        )
    }

    static func saveFileCopy(
        folderURL: URL,
        relativePath: String,
        compressedURL: URL,
        progress: (@Sendable (CompressionSaveProgress) -> Void)? = nil
    ) throws -> String {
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
        let originalDates = fileDates(at: original)
        progress?(.step("Saving the compressed copy…", fraction: 0.05))
        try coordinatedWrite(to: destination) { url in
            try copyFileSynchronously(from: compressedURL, to: url) { copied, total in
                let fraction = total > 0 ? Double(copied) / Double(total) : 0
                progress?(.bytes("Saving the compressed copy", copied: copied, total: total, fraction: fraction))
            }
            applyFileDates(originalDates, to: url)
        }
        progress?(.step("Saved the compressed copy.", fraction: 1))
        let parent = (relativePath as NSString).deletingLastPathComponent
        return parent.isEmpty ? candidate : "\(parent)/\(candidate)"
    }

    static func replaceFile(
        folderURL: URL,
        relativePath: String,
        compressedURL: URL,
        progress: (@Sendable (CompressionSaveProgress) -> Void)? = nil
    ) throws {
        let destination = DriveInventoryService.fileURL(folderURL: folderURL, relativePath: relativePath)
        let originalDates = fileDates(at: destination)
        progress?(.step("Replacing the original file…", fraction: 0.05))
        try coordinatedWrite(to: destination) { url in
            let temporary = url.deletingLastPathComponent()
                .appendingPathComponent(".\(url.lastPathComponent).idiskfreer-replace")
            if FileManager.default.fileExists(atPath: temporary.path) {
                try FileManager.default.removeItem(at: temporary)
            }
            try copyFileSynchronously(from: compressedURL, to: temporary) { copied, total in
                let fraction = total > 0 ? Double(copied) / Double(total) * 0.9 : 0
                progress?(.bytes("Replacing the original file", copied: copied, total: total, fraction: fraction))
            }
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: url)
            }
            applyFileDates(originalDates, to: url)
        }
        progress?(.step("Replaced the original.", fraction: 1))
    }

    static func copyFile(
        from source: URL,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            try copyFileSynchronously(from: source, to: destination, progress: progress)
        }.value
    }

    static func copyFileSynchronously(
        from source: URL,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) throws {
        let total = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let reader = try FileHandle(forReadingFrom: source)
        let writer = try FileHandle(forWritingTo: destination)
        defer {
            try? reader.close()
            try? writer.close()
        }
        var copied: Int64 = 0
        progress(0, total)
        while true {
            let chunk = try reader.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            try writer.write(contentsOf: chunk)
            copied += Int64(chunk.count)
            progress(copied, max(total, copied))
        }
        try writer.synchronize()
        progress(max(copied, total), max(total, copied))
    }

    private static func compressSynchronously(
        asset: AVAsset,
        originalByteCount: Int64,
        settings: CompressionSettings,
        outputURL: URL,
        cancelFlag: CompressionCancelFlag,
        photoLocalIdentifier: String?,
        originalURL: URL?,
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

        var metadataTracks: [AVAssetTrack] = []
        let metadataSemaphore = DispatchSemaphore(value: 0)
        asset.loadTracks(withMediaType: .metadata) { tracks, _ in
            metadataTracks = tracks ?? []
            metadataSemaphore.signal()
        }
        metadataSemaphore.wait()
        try cancelFlag.throwIfCancelled()
        progress(.encoding(step: 2, of: stepCount, name: "Preparing the encoder", fraction: 0))

        let layout = encodedLayout(
            naturalSize: videoTrack.naturalSize,
            preferredTransform: videoTrack.preferredTransform,
            resolution: settings.resolution
        )
        let codec = preferredCodec()
        let frameRate = videoTrack.nominalFrameRate
        let bitrate = videoBitrate(
            width: layout.bufferWidth,
            height: layout.bufferHeight,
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

        let workers = encodingWorkerCount(durationSeconds: durationSeconds)
        AppLog.nonisolatedInfo(
            "compress start codec=\(codec.name) buffer=\(layout.bufferWidth)x\(layout.bufferHeight) display=\(layout.displayWidth)x\(layout.displayHeight) bitrate=\(bitrate) audio=\(audioSummary) workers=\(workers)"
        )

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }

        var encodedInParallel = false
        if workers > 1 {
            do {
                try encodeInParallel(
                    asset: asset,
                    videoTrack: videoTrack,
                    audioTrack: audioTrack,
                    metadataTracks: metadataTracks,
                    layout: layout,
                    codec: codec,
                    bitrate: bitrate,
                    frameRate: frameRate,
                    targetAudioBitrate: targetAudioBitrate,
                    workers: workers,
                    outputURL: outputURL,
                    cancelFlag: cancelFlag,
                    photoLocalIdentifier: photoLocalIdentifier,
                    originalURL: originalURL,
                    progress: progress
                )
                encodedInParallel = true
            } catch {
                if cancelFlag.isCancelled || VideoCompressionError.isCancelled(error) {
                    throw VideoCompressionError.cancelled
                }
                AppLog.nonisolatedError(
                    "parallel encode failed, using one encoder: \(error.localizedDescription)"
                )
                try? FileManager.default.removeItem(at: outputURL)
            }
        }
        if !encodedInParallel {
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        writer.metadata = preservedMetadata(from: asset, photoLocalIdentifier: photoLocalIdentifier)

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
                AVVideoWidthKey: layout.bufferWidth,
                AVVideoHeightKey: layout.bufferHeight,
                AVVideoCompressionPropertiesKey: compressionProperties(bitrate: bitrate, frameRate: frameRate),
            ]
        )
        writerVideo.expectsMediaDataInRealTime = false
        writerVideo.transform = layout.transform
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

        var metadataPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        for track in metadataTracks {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let hint = track.formatDescriptions.first.map { $0 as! CMFormatDescription }
            let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: hint)
            if reader.canAdd(output), writer.canAdd(input) {
                reader.add(output)
                writer.add(input)
                metadataPairs.append((output, input))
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
        let metadataQueue = DispatchQueue(label: "com.freynolds.iDiskFreer.compress.metadata")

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

        for (readerMetadata, writerMetadata) in metadataPairs {
            let metadataDone = CompressionFailure()
            group.enter()
            writerMetadata.requestMediaDataWhenReady(on: metadataQueue) {
                while writerMetadata.isReadyForMoreMediaData {
                    if cancelFlag.isCancelled {
                        failure.store(VideoCompressionError.cancelled)
                        finishInput(writerMetadata, group: group, done: metadataDone)
                        return
                    }
                    guard let sample = readerMetadata.copyNextSampleBuffer() else {
                        finishInput(writerMetadata, group: group, done: metadataDone)
                        return
                    }
                    if !writerMetadata.append(sample) {
                        failure.store(writer.error)
                        finishInput(writerMetadata, group: group, done: metadataDone)
                        return
                    }
                }
            }
        }

        group.wait()
        if cancelFlag.isCancelled {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            throw VideoCompressionError.cancelled
        }
        progress(.encoding(step: 5, of: stepCount, name: "Finishing the compressed file", fraction: 0.99))

        let finish = DispatchSemaphore(value: 0)
        writer.finishWriting {
            finish.signal()
        }
        finish.wait()

        if cancelFlag.isCancelled {
            try? FileManager.default.removeItem(at: outputURL)
            throw VideoCompressionError.cancelled
        }
        if let error = failure.error ?? writer.error ?? reader.error {
            throw error
        }
        guard writer.status == .completed else {
            throw VideoCompressionError.writerFailed("The compressed video was not written.")
        }
        }

        if let urlAsset = asset as? AVURLAsset {
            applyFileDates(fileDates(at: urlAsset.url), to: outputURL)
        }

        let compressedSize = (try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        progress(.encoding(step: 5, of: stepCount, name: "Finishing the compressed file", fraction: 1))
        AppLog.nonisolatedInfo(
            "compress finished original=\(originalByteCount) compressed=\(compressedSize) codec=\(codec.name)"
        )
        return CompressionResult(
            outputURL: outputURL,
            originalURL: originalURL ?? (asset as? AVURLAsset)?.url,
            originalByteCount: originalByteCount,
            compressedByteCount: compressedSize,
            codecName: codec.name,
            audioSummary: audioSummary,
            outputWidth: layout.displayWidth,
            outputHeight: layout.displayHeight,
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

    struct PhotoCaptureMetadata: Sendable {
        let creationDate: Date?
        let location: CLLocation?
    }

    struct FileDates: Sendable {
        let creationDate: Date?
        let modificationDate: Date?
    }

    static func iso6709String(for location: CLLocation) -> String {
        let latitude = location.coordinate.latitude
        let longitude = location.coordinate.longitude
        if location.verticalAccuracy >= 0 {
            return String(format: "%+08.4f%+09.4f%+08.3f/", latitude, longitude, location.altitude)
        }
        return String(format: "%+08.4f%+09.4f/", latitude, longitude)
    }

    static func photoCaptureMetadata(for localIdentifier: String) -> PhotoCaptureMetadata? {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = fetch.firstObject else { return nil }
        return PhotoCaptureMetadata(creationDate: asset.creationDate, location: asset.location)
    }

    private static func preservedMetadata(from asset: AVAsset, photoLocalIdentifier: String?) -> [AVMetadataItem] {
        var items = loadedMetadata(from: asset)
        let capture = photoLocalIdentifier.flatMap(photoCaptureMetadata(for:))
        if let location = capture?.location, !containsLocation(items) {
            items.append(locationMetadataItem(location))
            items.append(commonLocationMetadataItem(location))
        }
        if let creationDate = capture?.creationDate, !containsCreationDate(items) {
            items.append(creationDateMetadataItem(creationDate))
        }
        AppLog.nonisolatedInfo("compress metadata items=\(items.count) location=\(containsLocation(items)) date=\(containsCreationDate(items))")
        return items
    }

    private static func loadedMetadata(from asset: AVAsset) -> [AVMetadataItem] {
        let box = MetadataLoadBox()
        let semaphore = DispatchSemaphore(value: 0)
        let assetBox = AssetBox(asset)
        Task {
            let loadedAsset = assetBox.asset
            var collected = (try? await loadedAsset.load(.metadata)) ?? []
            let formats = (try? await loadedAsset.load(.availableMetadataFormats)) ?? []
            for format in formats {
                let items = (try? await loadedAsset.loadMetadata(for: format)) ?? []
                collected.append(contentsOf: items)
            }
            box.items = collected
            semaphore.signal()
        }
        semaphore.wait()
        return uniquedMetadata(box.items.filter(isWritableMetadata))
    }

    private static func isWritableMetadata(_ item: AVMetadataItem) -> Bool {
        guard item.value != nil else { return false }
        if let identifier = item.identifier?.rawValue {
            return identifier.contains("location")
                || identifier.contains("creation")
                || identifier.contains("make")
                || identifier.contains("model")
                || identifier.contains("software")
                || identifier.contains("camera")
                || identifier.hasPrefix("mdta/")
                || identifier.hasPrefix("uiso/")
                || identifier.hasPrefix("itsk/")
                || identifier.hasPrefix("itlk/")
                || identifier.hasPrefix("comn/")
        }
        return item.keySpace == .quickTimeMetadata
            || item.keySpace == .quickTimeUserData
            || item.keySpace == .common
            || item.keySpace == .isoUserData
            || item.keySpace == .iTunes
    }

    private static func uniquedMetadata(_ items: [AVMetadataItem]) -> [AVMetadataItem] {
        var seen: Set<String> = []
        var unique: [AVMetadataItem] = []
        for item in items {
            let key = [
                item.identifier?.rawValue ?? "",
                item.keySpace?.rawValue ?? "",
                String(describing: item.key),
                String(describing: item.value),
            ].joined(separator: "|")
            if seen.insert(key).inserted {
                unique.append(item)
            }
        }
        return unique
    }

    private static func containsLocation(_ items: [AVMetadataItem]) -> Bool {
        items.contains { item in
            if item.identifier == .quickTimeMetadataLocationISO6709 || item.identifier == .commonIdentifierLocation {
                return true
            }
            let identifier = item.identifier?.rawValue.lowercased() ?? ""
            return identifier.contains("location")
        }
    }

    private static func containsCreationDate(_ items: [AVMetadataItem]) -> Bool {
        items.contains { item in
            if item.identifier == .commonIdentifierCreationDate || item.identifier == .quickTimeMetadataCreationDate {
                return true
            }
            let identifier = item.identifier?.rawValue.lowercased() ?? ""
            return identifier.contains("creationdate") || identifier.contains("creation_date")
        }
    }

    private static func locationMetadataItem(_ location: CLLocation) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataLocationISO6709
        item.value = iso6709String(for: location) as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    private static func commonLocationMetadataItem(_ location: CLLocation) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = .commonIdentifierLocation
        item.value = iso6709String(for: location) as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    private static func creationDateMetadataItem(_ date: Date) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = .commonIdentifierCreationDate
        item.value = ISO8601DateFormatter().string(from: date) as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    private static func applyPhotoCaptureMetadata(localIdentifier: String, capture: PhotoCaptureMetadata?) async throws {
        guard let capture, capture.creationDate != nil || capture.location != nil else { return }
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = fetch.firstObject else { return }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetChangeRequest(for: asset)
            if let creationDate = capture.creationDate {
                request.creationDate = creationDate
            }
            if let location = capture.location {
                request.location = location
            }
        }
    }

    private static func fileDates(at url: URL) -> FileDates {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return FileDates(creationDate: values?.creationDate, modificationDate: values?.contentModificationDate)
    }

    private static func applyFileDates(_ dates: FileDates, to url: URL) {
        var attributes: [FileAttributeKey: Any] = [:]
        if let creationDate = dates.creationDate {
            attributes[.creationDate] = creationDate
        }
        if let modificationDate = dates.modificationDate {
            attributes[.modificationDate] = modificationDate
        }
        guard !attributes.isEmpty else { return }
        try? FileManager.default.setAttributes(attributes, ofItemAtPath: url.path)
    }

    private static func loadLocalPhotoMetadata(localIdentifier: String) async -> CompressionSourceMetadata? {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = fetch.firstObject else { return nil }
        let avAsset: AVAsset? = await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = false
            options.deliveryMode = .highQualityFormat
            options.version = .original
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                if let avAsset {
                    continuation.resume(returning: AssetBox(avAsset).asset)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
        guard let avAsset else { return nil }
        let resources = PHAssetResource.assetResources(for: asset)
        let bytes = PhotosInventoryService.resourceByteCount(of: resources)
        return await metadata(from: avAsset, originalByteCount: bytes, fallbackDuration: asset.duration, width: asset.pixelWidth, height: asset.pixelHeight)
    }

    private static func loadFileMetadata(url: URL, originalByteCount: Int64?) async -> CompressionSourceMetadata? {
        let asset = AVURLAsset(url: url)
        return await metadata(from: asset, originalByteCount: originalByteCount, fallbackDuration: nil, width: nil, height: nil)
    }

    private static func metadata(
        from asset: AVAsset,
        originalByteCount: Int64?,
        fallbackDuration: TimeInterval?,
        width: Int?,
        height: Int?
    ) async -> CompressionSourceMetadata? {
        let box = AssetBox(asset)
        return await Task.detached {
            let asset = box.asset
            let duration = CMTimeGetSeconds(asset.duration)
            let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            guard let videoTrack = videoTracks.first else { return nil }
            let naturalSize = (try? await videoTrack.load(.naturalSize)) ?? videoTrack.naturalSize
            let transform = (try? await videoTrack.load(.preferredTransform)) ?? videoTrack.preferredTransform
            let layout = encodedLayout(
                naturalSize: naturalSize,
                preferredTransform: transform,
                resolution: .original
            )
            let frameRate = (try? await videoTrack.load(.nominalFrameRate)) ?? videoTrack.nominalFrameRate
            let videoBitrate = Double((try? await videoTrack.load(.estimatedDataRate)) ?? videoTrack.estimatedDataRate)
            let audioTrack = audioTracks.first
            let audioBitrate = audioTrack.map { Double($0.estimatedDataRate) }
            var notes: [String] = []
            if frameRate <= 0 {
                notes.append("Frames per second unknown until the file is local; estimate assumes 30 fps.")
            }
            return CompressionSourceMetadata(
                duration: duration > 0 ? duration : fallbackDuration,
                pixelWidth: layout.displayWidth > 0 ? layout.displayWidth : width,
                pixelHeight: layout.displayHeight > 0 ? layout.displayHeight : height,
                frameRate: frameRate > 0 ? frameRate : nil,
                originalByteCount: originalByteCount,
                videoCodec: videoCodecName(for: videoSubtype(for: videoTrack)),
                videoBitrate: videoBitrate > 0 ? videoBitrate : nil,
                audioCodec: audioTrack == nil ? nil : audioCodecName(for: audioFormatID(for: audioTrack)),
                audioBitrate: audioBitrate.flatMap { $0 > 0 ? $0 : nil },
                audioFormatID: audioFormatID(for: audioTrack),
                notes: notes
            )
        }.value
    }

    private static func downloadPhotoResource(
        _ resource: PHAssetResource,
        totalBytes: Int64?,
        cancelFlag: CompressionCancelFlag,
        progress: @escaping @Sendable (CompressionProgress) -> Void
    ) async throws -> URL {
        AppCacheService.prepare()
        let fileURL = AppCacheService.cacheDirectory
            .appendingPathComponent("compress-source-\(UUID().uuidString).\(resource.originalFilename.split(separator: ".").last ?? "mov")")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        try cancelFlag.throwIfCancelled()
        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        let writer = try PhotoDownloadWriter(url: fileURL)

        let requestBox = PhotoDataRequestBox()
        let poll = Task {
            while !Task.isCancelled {
                if cancelFlag.isCancelled {
                    if let requestID = requestBox.id {
                        PHAssetResourceManager.default().cancelDataRequest(requestID)
                    }
                } else {
                    let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                    if size > 0 {
                        let fraction = totalBytes.flatMap { total -> Double? in
                            guard total > 0 else { return nil }
                            return min(max(Double(size) / Double(total), 0), 0.99)
                        } ?? 0
                        progress(.transfer(phase: .downloading, completedBytes: size, totalBytes: totalBytes, fraction: fraction))
                    }
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { poll.cancel() }

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let resumeOnce = ResumeOnce()
                let options = PHAssetResourceRequestOptions()
                options.isNetworkAccessAllowed = true
                options.progressHandler = { value in
                    if cancelFlag.isCancelled { return }
                    let completed = totalBytes.map { Int64((Double($0) * value).rounded()) }
                    progress(.transfer(phase: .downloading, completedBytes: completed, totalBytes: totalBytes, fraction: value))
                }
                let requestID = PHAssetResourceManager.default().requestData(for: resource, options: options, dataReceivedHandler: { data in
                    if cancelFlag.isCancelled { return }
                    writer.append(data)
                }, completionHandler: { error in
                    if cancelFlag.isCancelled {
                        resumeOnce.run { continuation.resume(throwing: VideoCompressionError.cancelled) }
                        return
                    }
                    if let writeError = writer.error {
                        resumeOnce.run { continuation.resume(throwing: writeError) }
                        return
                    }
                    if let error {
                        resumeOnce.run { continuation.resume(throwing: error) }
                        return
                    }
                    resumeOnce.run { continuation.resume() }
                })
                requestBox.id = requestID
                if cancelFlag.isCancelled {
                    PHAssetResourceManager.default().cancelDataRequest(requestID)
                }
            }
            try writer.finish()
            try cancelFlag.throwIfCancelled()
            return fileURL
        } catch {
            writer.close()
            try? FileManager.default.removeItem(at: fileURL)
            throw error
        }
    }

    private static func requestPhotoAVAsset(
        _ asset: PHAsset,
        totalBytes: Int64?,
        cancelFlag: CompressionCancelFlag,
        progress: @escaping @Sendable (CompressionProgress) -> Void
    ) async throws -> AVAsset {
        try cancelFlag.throwIfCancelled()
        let requestBox = PhotoImageRequestBox()
        let cancelPoll = Task {
            while !Task.isCancelled {
                if cancelFlag.isCancelled, let requestID = requestBox.id {
                    PHImageManager.default().cancelImageRequest(requestID)
                    break
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { cancelPoll.cancel() }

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
                let completed = totalBytes.map { Int64((Double($0) * value).rounded()) }
                progress(.transfer(phase: .downloading, completedBytes: completed, totalBytes: totalBytes, fraction: value))
            }
            let requestID = PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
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
                progress(.transfer(phase: .downloading, completedBytes: totalBytes, totalBytes: totalBytes, fraction: 1))
                resumeOnce.run { continuation.resume(returning: AssetBox(avAsset).asset) }
            }
            requestBox.id = requestID
            if cancelFlag.isCancelled {
                PHImageManager.default().cancelImageRequest(requestID)
            }
        }
    }

    private static func waitForDownload(
        _ fileURL: URL,
        totalBytes: Int64?,
        cancelFlag: CompressionCancelFlag,
        progress: @escaping @Sendable (CompressionProgress) -> Void
    ) async throws {
        let monitor = await MainActor.run { ICloudDownloadMonitor(fileURL: fileURL) }
        await monitor.start()
        defer {
            Task { @MainActor in
                monitor.stop()
            }
        }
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
            let allocated = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
            let logicalSize = values.fileSize.map(Int64.init)
            let total = totalBytes ?? logicalSize
            let metadataPercent = await monitor.percentDownloaded()
            let downloaded: Int64
            let fraction: Double
            if let metadataPercent {
                fraction = min(max(metadataPercent / 100, 0), 0.99)
                downloaded = total.map { Int64((Double($0) * fraction).rounded()) } ?? allocated
            } else if allocated > 0, let total, total > 0, allocated < total {
                downloaded = allocated
                fraction = min(max(Double(allocated) / Double(total), 0), 0.99)
            } else if allocated > 0 {
                downloaded = allocated
                fraction = total.map { min(max(Double(allocated) / Double($0), 0), 0.99) } ?? 0.5
            } else {
                downloaded = 0
                fraction = 0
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

    static func encodingWorkerCount(
        durationSeconds: Double,
        processorCount: Int = ProcessInfo.processInfo.activeProcessorCount
    ) -> Int {
        let cores = max(processorCount, 1)
        guard cores > 1, durationSeconds >= 4 else { return 1 }
        let segmentsThatStayLongEnough = max(Int(durationSeconds / 2), 1)
        return min(cores, segmentsThatStayLongEnough)
    }

    static func segmentRanges(duration: CMTime, parts: Int) -> [CMTimeRange] {
        guard parts > 1, duration.isNumeric, duration.seconds > 0 else {
            return [CMTimeRange(start: .zero, duration: duration)]
        }
        let timescale = duration.timescale == 0 ? 600 : duration.timescale
        let total = duration.seconds
        return (0..<parts).map { index in
            let startSeconds = total * Double(index) / Double(parts)
            let endSeconds = index == parts - 1 ? total : total * Double(index + 1) / Double(parts)
            let start = CMTime(seconds: startSeconds, preferredTimescale: timescale)
            let end = CMTime(seconds: endSeconds, preferredTimescale: timescale)
            return CMTimeRange(start: start, end: end)
        }
    }

    private static func compressionProperties(bitrate: Int, frameRate: Float) -> [String: Any] {
        [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: frameRate > 0 ? frameRate : 30,
        ]
    }

    private static func encodeInParallel(
        asset: AVAsset,
        videoTrack: AVAssetTrack,
        audioTrack: AVAssetTrack?,
        metadataTracks: [AVAssetTrack],
        layout: EncodedVideoLayout,
        codec: VideoCodecChoice,
        bitrate: Int,
        frameRate: Float,
        targetAudioBitrate: Int?,
        workers: Int,
        outputURL: URL,
        cancelFlag: CompressionCancelFlag,
        photoLocalIdentifier: String?,
        originalURL: URL?,
        progress: @escaping @Sendable (CompressionProgress) -> Void
    ) throws {
        let ranges = segmentRanges(duration: asset.duration, parts: workers)
        let directory = outputURL.deletingLastPathComponent()
        let segmentURLs = ranges.indices.map { index in
            directory.appendingPathComponent("compress-part-\(UUID().uuidString)-\(index).mov")
        }
        let audioURL = directory.appendingPathComponent("compress-audio-\(UUID().uuidString).mov")
        defer {
            for url in segmentURLs + [audioURL] {
                try? FileManager.default.removeItem(at: url)
            }
        }

        let stopFlag = CompressionCancelFlag()
        let failure = CompressionFailure()
        let group = DispatchGroup()
        let progressLock = NSLock()
        var finishedSegments = 0
        let queue = DispatchQueue(label: "com.freynolds.iDiskFreer.compress.parallel", attributes: .concurrent)

        for (index, range) in ranges.enumerated() {
            group.enter()
            queue.async {
                defer { group.leave() }
                do {
                    let segmentAsset: AVAsset
                    let segmentTrack: AVAssetTrack
                    if let originalURL {
                        let fresh = AVURLAsset(url: originalURL)
                        guard let track = loadTrack(fresh, mediaType: .video) else {
                            throw VideoCompressionError.noVideoTrack
                        }
                        segmentAsset = fresh
                        segmentTrack = track
                    } else {
                        segmentAsset = asset
                        segmentTrack = videoTrack
                    }
                    try encodeVideoSegment(
                        asset: segmentAsset,
                        videoTrack: segmentTrack,
                        range: range,
                        outputURL: segmentURLs[index],
                        layout: layout,
                        codec: codec,
                        bitrate: bitrate,
                        frameRate: frameRate,
                        cancelFlag: cancelFlag,
                        stopFlag: stopFlag
                    )
                    progressLock.lock()
                    finishedSegments += 1
                    let fraction = min(Double(finishedSegments) / Double(ranges.count), 0.99)
                    progressLock.unlock()
                    progress(.encoding(step: 3, of: 5, name: "Encoding video on \(workers) cores", fraction: fraction))
                } catch {
                    failure.store(error)
                    stopFlag.cancel()
                }
            }
        }

        if let audioTrack, let targetAudioBitrate {
            group.enter()
            queue.async {
                defer { group.leave() }
                do {
                    let audioAsset: AVAsset
                    let freshAudioTrack: AVAssetTrack
                    if let originalURL {
                        let fresh = AVURLAsset(url: originalURL)
                        guard let track = loadTrack(fresh, mediaType: .audio) else {
                            throw VideoCompressionError.writerFailed("Could not read the audio track.")
                        }
                        audioAsset = fresh
                        freshAudioTrack = track
                    } else {
                        audioAsset = asset
                        freshAudioTrack = audioTrack
                    }
                    try encodeAudio(
                        asset: audioAsset,
                        audioTrack: freshAudioTrack,
                        bitrate: targetAudioBitrate,
                        outputURL: audioURL,
                        cancelFlag: cancelFlag,
                        stopFlag: stopFlag
                    )
                } catch {
                    failure.store(error)
                    stopFlag.cancel()
                }
            }
        }

        group.wait()
        if cancelFlag.isCancelled {
            throw VideoCompressionError.cancelled
        }
        if let error = failure.error {
            throw error
        }
        let encodedAudioURL = targetAudioBitrate != nil && FileManager.default.fileExists(atPath: audioURL.path) ? audioURL : nil

        progress(.encoding(step: 5, of: 5, name: "Joining the encoded pieces", fraction: 0.99))
        try muxEncodedSegments(
            segmentURLs: segmentURLs,
            sourceAsset: asset,
            audioTrack: targetAudioBitrate == nil ? audioTrack : nil,
            encodedAudioURL: encodedAudioURL,
            metadataTracks: metadataTracks,
            transform: layout.transform,
            outputURL: outputURL,
            metadata: preservedMetadata(from: asset, photoLocalIdentifier: photoLocalIdentifier),
            cancelFlag: cancelFlag
        )
        AppLog.nonisolatedInfo("parallel encode joined segments=\(segmentURLs.count) workers=\(workers)")
    }

    private static func encodeVideoSegment(
        asset: AVAsset,
        videoTrack: AVAssetTrack,
        range: CMTimeRange,
        outputURL: URL,
        layout: EncodedVideoLayout,
        codec: VideoCodecChoice,
        bitrate: Int,
        frameRate: Float,
        cancelFlag: CompressionCancelFlag,
        stopFlag: CompressionCancelFlag
    ) throws {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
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

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        let writerVideo = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: codec.codec,
                AVVideoWidthKey: layout.bufferWidth,
                AVVideoHeightKey: layout.bufferHeight,
                AVVideoCompressionPropertiesKey: compressionProperties(bitrate: bitrate, frameRate: frameRate),
            ]
        )
        writerVideo.expectsMediaDataInRealTime = false
        writerVideo.transform = layout.transform
        guard writer.canAdd(writerVideo) else {
            throw VideoCompressionError.writerFailed("This device cannot write \(codec.name) video.")
        }
        writer.add(writerVideo)

        guard reader.startReading() else {
            throw reader.error ?? VideoCompressionError.writerFailed("Could not start reading the video.")
        }
        guard writer.startWriting() else {
            throw writer.error ?? VideoCompressionError.writerFailed("Could not start writing the compressed video.")
        }
        writer.startSession(atSourceTime: range.start)

        var wroteSample = false
        while true {
            if cancelFlag.isCancelled || stopFlag.isCancelled {
                reader.cancelReading()
                writer.cancelWriting()
                throw cancelFlag.isCancelled ? VideoCompressionError.cancelled : (writer.error ?? VideoCompressionError.writerFailed("A video piece stopped before it finished."))
            }
            guard let sample = readerVideo.copyNextSampleBuffer() else { break }
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            if CMTimeCompare(time, range.start) < 0 { continue }
            if CMTimeCompare(time, range.end) >= 0 { break }
            while !writerVideo.isReadyForMoreMediaData {
                if cancelFlag.isCancelled || stopFlag.isCancelled { break }
                Thread.sleep(forTimeInterval: 0.002)
            }
            if !writerVideo.append(sample) {
                throw writer.error ?? VideoCompressionError.writerFailed("Could not write a compressed frame.")
            }
            wroteSample = true
        }

        writerVideo.markAsFinished()
        let finish = DispatchSemaphore(value: 0)
        writer.finishWriting { finish.signal() }
        finish.wait()

        if cancelFlag.isCancelled {
            throw VideoCompressionError.cancelled
        }
        if let error = writer.error ?? reader.error {
            throw error
        }
        guard wroteSample, writer.status == .completed else {
            throw VideoCompressionError.writerFailed("A compressed video piece was not written.")
        }
    }

    private static func encodeAudio(
        asset: AVAsset,
        audioTrack: AVAssetTrack,
        bitrate: Int,
        outputURL: URL,
        cancelFlag: CompressionCancelFlag,
        stopFlag: CompressionCancelFlag
    ) throws {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: audioTrack,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsNonInterleaved: false,
            ]
        )
        guard reader.canAdd(output) else {
            throw VideoCompressionError.writerFailed("Could not read the audio track.")
        }
        reader.add(output)

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: bitrate,
            ]
        )
        guard writer.canAdd(input) else {
            throw VideoCompressionError.writerFailed("Could not write the compressed audio.")
        }
        writer.add(input)
        guard reader.startReading(), writer.startWriting() else {
            throw writer.error ?? reader.error ?? VideoCompressionError.writerFailed("Could not start audio compression.")
        }
        writer.startSession(atSourceTime: .zero)

        while let sample = output.copyNextSampleBuffer() {
            if cancelFlag.isCancelled || stopFlag.isCancelled {
                reader.cancelReading()
                writer.cancelWriting()
                throw VideoCompressionError.cancelled
            }
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.002)
            }
            if !input.append(sample) {
                throw writer.error ?? VideoCompressionError.writerFailed("Could not write compressed audio.")
            }
        }
        input.markAsFinished()
        let finish = DispatchSemaphore(value: 0)
        writer.finishWriting { finish.signal() }
        finish.wait()
        guard writer.status == .completed else {
            throw writer.error ?? VideoCompressionError.writerFailed("The compressed audio was not written.")
        }
    }

    private static func muxEncodedSegments(
        segmentURLs: [URL],
        sourceAsset: AVAsset,
        audioTrack: AVAssetTrack?,
        encodedAudioURL: URL?,
        metadataTracks: [AVAssetTrack],
        transform: CGAffineTransform,
        outputURL: URL,
        metadata: [AVMetadataItem],
        cancelFlag: CompressionCancelFlag
    ) throws {
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw VideoCompressionError.writerFailed("Could not join the compressed video pieces.")
        }
        var cursor = CMTime.zero
        for url in segmentURLs {
            try cancelFlag.throwIfCancelled()
            let segment = AVURLAsset(url: url)
            guard let segmentTrack = loadTrack(segment, mediaType: .video) else {
                throw VideoCompressionError.writerFailed("A compressed video piece has no video track.")
            }
            let range = segmentTrack.timeRange
            try videoTrack.insertTimeRange(range, of: segmentTrack, at: cursor)
            cursor = CMTimeAdd(cursor, range.duration)
        }
        videoTrack.preferredTransform = transform

        if let encodedAudioURL {
            let audioAsset = AVURLAsset(url: encodedAudioURL)
            if let sourceAudio = loadTrack(audioAsset, mediaType: .audio),
               let compositionAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                try compositionAudio.insertTimeRange(sourceAudio.timeRange, of: sourceAudio, at: .zero)
            }
        } else if let audioTrack,
                  let compositionAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try compositionAudio.insertTimeRange(audioTrack.timeRange, of: audioTrack, at: .zero)
        }

        for track in metadataTracks {
            guard let compositionMetadata = composition.addMutableTrack(withMediaType: .metadata, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                continue
            }
            try? compositionMetadata.insertTimeRange(track.timeRange, of: track, at: .zero)
        }

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw VideoCompressionError.writerFailed("Could not join the compressed video pieces.")
        }
        export.outputURL = outputURL
        export.outputFileType = .mov
        export.metadata = metadata
        let finished = DispatchSemaphore(value: 0)
        export.exportAsynchronously { finished.signal() }
        while finished.wait(timeout: .now() + 0.2) == .timedOut {
            if cancelFlag.isCancelled {
                export.cancelExport()
            }
        }
        try cancelFlag.throwIfCancelled()
        guard export.status == .completed else {
            throw export.error ?? VideoCompressionError.writerFailed("The compressed video pieces were not joined.")
        }
    }

    private static func loadTrack(_ asset: AVAsset, mediaType: AVMediaType) -> AVAssetTrack? {
        let semaphore = DispatchSemaphore(value: 0)
        var loaded: AVAssetTrack?
        asset.loadTracks(withMediaType: mediaType) { tracks, _ in
            loaded = tracks?.first
            semaphore.signal()
        }
        semaphore.wait()
        return loaded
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

@MainActor
private final class ICloudDownloadMonitor {
    private let fileURL: URL
    private let query = NSMetadataQuery()

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func start() {
        query.searchScopes = [
            NSMetadataQueryAccessibleUbiquitousExternalDocumentsScope,
            fileURL.deletingLastPathComponent(),
        ]
        query.predicate = NSPredicate(format: "%K == %@", NSMetadataItemFSNameKey, fileURL.lastPathComponent)
        query.start()
    }

    func percentDownloaded() -> Double? {
        query.disableUpdates()
        defer { query.enableUpdates() }
        for index in 0..<query.resultCount {
            guard let item = query.result(at: index) as? NSMetadataItem else { continue }
            if let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
               url.lastPathComponent != fileURL.lastPathComponent {
                continue
            }
            if let percent = item.value(forAttribute: NSMetadataUbiquitousItemPercentDownloadedKey) as? Double {
                return percent
            }
            if let percent = item.value(forAttribute: NSMetadataUbiquitousItemPercentDownloadedKey) as? NSNumber {
                return percent.doubleValue
            }
        }
        if let values = try? fileURL.resourceValues(forKeys: [URLResourceKey(rawValue: "NSURLUbiquitousItemPercentDownloadedKey")]),
           let number = values.allValues[URLResourceKey(rawValue: "NSURLUbiquitousItemPercentDownloadedKey")] as? NSNumber {
            return number.doubleValue
        }
        return nil
    }

    func stop() {
        query.stop()
    }
}

private final class AssetBox: @unchecked Sendable {
    let asset: AVAsset
    init(_ asset: AVAsset) { self.asset = asset }
}

private final class PhotoDownloadWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private var storedError: Error?

    init(url: URL) throws {
        handle = try FileHandle(forWritingTo: url)
    }

    var error: Error? {
        lock.lock()
        defer { lock.unlock() }
        return storedError
    }

    func append(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard storedError == nil else { return }
        do {
            try handle.write(contentsOf: data)
        } catch {
            storedError = error
        }
    }

    func finish() throws {
        lock.lock()
        defer { lock.unlock() }
        try handle.close()
        if let storedError {
            throw storedError
        }
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        try? handle.close()
    }
}

private final class PhotoDataRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: PHAssetResourceDataRequestID?

    var id: PHAssetResourceDataRequestID? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}

private final class PhotoImageRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: PHImageRequestID?

    var id: PHImageRequestID? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}

private final class MetadataLoadBox: @unchecked Sendable {
    var items: [AVMetadataItem] = []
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
