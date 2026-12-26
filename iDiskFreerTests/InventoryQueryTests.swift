import AVFoundation
import CoreLocation
import CoreMedia
import CoreVideo
import Foundation
import Photos
import Testing
@testable import iDiskFreer

struct InventoryQueryTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func largestSortPutsUnknownSizesLast() {
        let items = [
            sample(name: "small", bytes: 10),
            sample(name: "unknown", bytes: nil),
            sample(name: "large", bytes: 90),
        ]
        let sorted = InventoryQuery(sort: .largest).apply(to: items, now: now)
        #expect(sorted.map(\.name) == ["large", "small", "unknown"])
    }

    @Test func minimumSizeHidesUnknownWhenThresholdIsSet() {
        let items = [
            sample(name: "tiny", bytes: 1_000),
            sample(name: "big", bytes: 80_000_000),
            sample(name: "unknown", bytes: nil),
        ]
        var query = InventoryQuery()
        query.minimumSize = .fiftyMB
        let filtered = query.apply(to: items, now: now)
        #expect(filtered.map(\.name) == ["big"])
    }

    @Test func kindAndDateFiltersCombine() {
        let recentVideo = sample(
            name: "clip",
            kind: .video,
            bytes: 20,
            createdAt: now.addingTimeInterval(-3 * 24 * 60 * 60)
        )
        let oldVideo = sample(
            name: "old-clip",
            kind: .video,
            bytes: 40,
            createdAt: now.addingTimeInterval(-400 * 24 * 60 * 60)
        )
        let recentPhoto = sample(
            name: "shot",
            kind: .photo,
            bytes: 5,
            createdAt: now.addingTimeInterval(-2 * 24 * 60 * 60)
        )

        var query = InventoryQuery()
        query.kinds = [.video]
        query.dateWindow = .last30Days
        let filtered = query.apply(to: [recentVideo, oldVideo, recentPhoto], now: now)
        #expect(filtered.map(\.name) == ["clip"])
    }

    @Test func searchMatchesNamePathAndKind() {
        let items = [
            sample(name: "Holiday.mov", kind: .video, bytes: 10, path: "Trips/Holiday.mov"),
            sample(name: "Notes.pdf", kind: .document, bytes: 4, path: "Work/Notes.pdf"),
        ]
        var query = InventoryQuery()
        query.searchText = "trips"
        #expect(query.apply(to: items, now: now).map(\.name) == ["Holiday.mov"])

        query.searchText = "documents"
        #expect(query.apply(to: items, now: now).map(\.name) == ["Notes.pdf"])
    }

    @Test func breakdownOrdersKindsByKnownSize() {
        let items = [
            sample(name: "a", kind: .photo, bytes: 10),
            sample(name: "b", kind: .video, bytes: 50),
            sample(name: "c", kind: .video, bytes: 25),
            sample(name: "d", kind: .screenshot, bytes: nil),
        ]
        let breakdown = InventorySummaries.breakdown(of: items)
        #expect(breakdown.map(\.kind) == [.video, .photo, .screenshot])
        #expect(breakdown[0].knownByteCount == 75)
        #expect(breakdown[2].unknownSizeCount == 1)
    }

    private func sample(
        name: String,
        kind: InventoryKind = .photo,
        bytes: Int64?,
        createdAt: Date? = nil,
        path: String? = nil,
        cloudAvailability: CloudAvailability = .unknown,
        recordingDevice: String? = nil,
        photoLocalIdentifier: String? = nil
    ) -> InventoryItem {
        InventoryItem(
            id: name,
            source: path == nil ? .photos : .files,
            name: name,
            kind: kind,
            byteCount: bytes,
            createdAt: createdAt ?? now,
            modifiedAt: createdAt ?? now,
            duration: nil,
            pixelWidth: nil,
            pixelHeight: nil,
            isFavorite: false,
            cloudAvailability: cloudAvailability,
            relativePath: path,
            photoLocalIdentifier: photoLocalIdentifier,
            fileURLString: nil,
            recordingDevice: recordingDevice
        )
    }

    @Test func rotatedBufferKeepsDisplaySizeAndDoesNotEncodeTheRotatedSize() {
        let portraitBuffer = CGSize(width: 808, height: 1436)
        let rotation = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1436, ty: 0)
        let layout = VideoCompressionService.encodedLayout(
            naturalSize: portraitBuffer,
            preferredTransform: rotation,
            resolution: .original
        )
        #expect(layout.bufferWidth == 808)
        #expect(layout.bufferHeight == 1436)
        #expect(layout.displayWidth == 1436)
        #expect(layout.displayHeight == 808)
        #expect(layout.transform.tx == 1436)
        #expect(layout.transform.ty == 0)

        let upright = VideoCompressionService.encodedLayout(
            naturalSize: CGSize(width: 1436, height: 808),
            preferredTransform: .identity,
            resolution: .original
        )
        #expect(upright.bufferWidth == 1436)
        #expect(upright.bufferHeight == 808)
        #expect(upright.displayWidth == 1436)
        #expect(upright.displayHeight == 808)
    }

    @Test func compressionKeepsSmallerOriginalAndCapsLongSide() {
        let source = CGSize(width: 3840, height: 2160)
        let capped = VideoCompressionService.outputSize(for: source, resolution: .p1080)
        #expect(capped.width == 1920)
        #expect(capped.height == 1080)

        let small = VideoCompressionService.outputSize(for: CGSize(width: 1280, height: 720), resolution: .p1080)
        #expect(small.width == 1280)
        #expect(small.height == 720)
    }

    @Test func automaticAudioKeepsEfficientAACAndCompressesHighBitrate() {
        #expect(
            VideoCompressionService.shouldCompressAudio(formatID: kAudioFormatMPEG4AAC, estimatedBitrate: 128_000) == false
        )
        #expect(
            VideoCompressionService.shouldCompressAudio(formatID: kAudioFormatMPEG4AAC, estimatedBitrate: 256_000) == true
        )
        #expect(
            VideoCompressionService.shouldCompressAudio(formatID: kAudioFormatLinearPCM, estimatedBitrate: 1_411_000) == true
        )
        #expect(
            VideoCompressionService.audioBitrate(for: .automatic, sourceFormat: kAudioFormatMPEG4AAC, sourceBitrate: 128_000) == nil
        )
    }

    @Test func estimatedSavingsUsesBitrateDifferenceAndDuration() {
        let savings = VideoCompressionService.estimatedSavingsBytes(
            originalBitrate: 24_000_000,
            targetBitrate: 8_000_000,
            duration: 60
        )
        #expect(savings == 120_000_000)

        let audio = VideoCompressionService.estimatedSavingsBytes(
            originalBitrate: 256_000,
            targetBitrate: 128_000,
            duration: 60
        )
        #expect(audio == 960_000)

        let none = VideoCompressionService.estimatedSavingsBytes(
            originalBitrate: 128_000,
            targetBitrate: 128_000,
            duration: 60
        )
        #expect(none == 0)
    }

    @Test func estimateUpdatesWithQualityAndUsesDuration() {
        let metadata = CompressionSourceMetadata(
            duration: 60,
            pixelWidth: 3840,
            pixelHeight: 2160,
            frameRate: 30,
            originalByteCount: 1_200_000_000,
            videoCodec: "HEVC",
            videoBitrate: 160_000_000,
            audioCodec: "AAC",
            audioBitrate: 128_000,
            audioFormatID: kAudioFormatMPEG4AAC,
            notes: []
        )
        var settings = CompressionSettings()
        settings.quality = .balanced
        settings.resolution = .p1080
        settings.audio = .automatic
        let balanced = CompressionEstimate.make(metadata: metadata, settings: settings, codec: .hevc)
        settings.quality = .high
        let high = CompressionEstimate.make(metadata: metadata, settings: settings, codec: .hevc)
        settings.quality = .higher
        let higher = CompressionEstimate.make(metadata: metadata, settings: settings, codec: .hevc)

        #expect(balanced.targetVideoBitrate != nil)
        #expect((balanced.targetVideoBitrate ?? 0) < (high.targetVideoBitrate ?? 0))
        #expect((high.targetVideoBitrate ?? 0) < (higher.targetVideoBitrate ?? 0))
        #expect((balanced.estimatedByteCount ?? 0) < (high.estimatedByteCount ?? 0))
        #expect((high.estimatedByteCount ?? 0) < (higher.estimatedByteCount ?? 0))
        #expect((balanced.estimatedSavings ?? 0) > 0)
        #expect(balanced.outputWidth == 1920)
        #expect(balanced.outputHeight == 1080)
    }

    @Test func higherQualityRaisesBitrateAboveHighEvenWhenCapped() {
        let high = VideoCompressionService.videoBitrate(
            width: 3840,
            height: 2160,
            frameRate: 60,
            quality: .high,
            codec: .hevc
        )
        let higher = VideoCompressionService.videoBitrate(
            width: 3840,
            height: 2160,
            frameRate: 60,
            quality: .higher,
            codec: .hevc
        )
        #expect(high == 40_000_000)
        #expect(higher > high)
        #expect(higher == 79_626_240)
    }

    @Test func compressionQualityPersistsAndMapsRemovedSmallToBalanced() {
        let defaults = UserDefaults(suiteName: "iDiskFreerTests.compressionQuality")!
        defaults.removePersistentDomain(forName: "iDiskFreerTests.compressionQuality")
        #expect(CompressionQuality.restored(from: defaults) == .balanced)

        CompressionQuality.higher.persist(to: defaults)
        #expect(CompressionQuality.restored(from: defaults) == .higher)

        defaults.set("small", forKey: CompressionQuality.defaultsKey)
        #expect(CompressionQuality.restored(from: defaults) == .balanced)
        #expect(CompressionQuality.allCases.map(\.title) == ["Higher", "High", "Balanced"])
        defaults.removePersistentDomain(forName: "iDiskFreerTests.compressionQuality")
    }

    @Test func downloadProgressShowsMegabytesAndPercent() {
        let progress = CompressionProgress.transfer(
            phase: .downloading,
            completedBytes: 48_200_000,
            totalBytes: 120_000_000,
            fraction: 0.401666
        )
        #expect(progress.message == "Downloading 48.2 MB of 120.0 MB (40%)")
    }

    @Test func encodingProgressShowsStepAndPercent() {
        let progress = CompressionProgress.encoding(
            step: 3,
            of: 5,
            name: "Encoding video",
            fraction: 0.42
        )
        #expect(progress.message == "Step 3 of 5: Encoding video — 42%")
    }

    @Test func freeSpaceCheckBlocksWhenDownloadAndCopyDoNotFit() {
        let cloud = sample(
            name: "cloud.mov",
            kind: .videoFile,
            bytes: 500_000_000,
            path: "cloud.mov",
            cloudAvailability: .cloudOnly
        )
        let cloudReservation = CompressionSpaceCheck.reservation(for: cloud)
        #expect(cloudReservation.downloadBytes == 500_000_000)
        #expect(cloudReservation.compressedCopyBytes == 250_000_000)
        #expect(cloudReservation.marginBytes == 200_000_000)
        #expect(cloudReservation.fallbackNote?.contains("half the original size") == true)
        let needed = cloudReservation.totalBytes
        #expect(needed == 500_000_000 + 250_000_000 + 200_000_000)
        #expect(CompressionSpaceCheck.blockMessage(for: cloud, availableBytes: 800_000_000) != nil)
        #expect(CompressionSpaceCheck.blockMessage(for: cloud, availableBytes: needed) == nil)
        #expect(CompressionSpaceCheck.blockMessage(for: cloud, availableBytes: 800_000_000)?.contains("half the original size") == true)

        let local = sample(
            name: "local.mov",
            kind: .videoFile,
            bytes: 500_000_000,
            path: "local.mov",
            cloudAvailability: .local
        )
        let localReservation = CompressionSpaceCheck.reservation(for: local)
        #expect(localReservation.downloadBytes == 0)
        #expect(localReservation.compressedCopyBytes == 250_000_000)
        #expect(CompressionSpaceCheck.requiredBytes(for: local) == 250_000_000 + 200_000_000)
        #expect(CompressionSpaceCheck.blockMessage(for: local, availableBytes: 700_000_000) == nil)
        #expect(CompressionSpaceCheck.blockMessage(for: local, availableBytes: 400_000_000) != nil)
    }

    @Test func freeSpaceCheckUsesEstimatedCompressedSize() {
        let item = InventoryItem(
            id: "clip",
            source: .photos,
            name: "clip.mov",
            kind: .video,
            byteCount: 1_000_000_000,
            createdAt: now,
            modifiedAt: now,
            duration: 60,
            pixelWidth: 3840,
            pixelHeight: 2160,
            isFavorite: false,
            cloudAvailability: .cloudOnly,
            relativePath: nil,
            photoLocalIdentifier: "clip",
            fileURLString: nil,
            recordingDevice: nil
        )
        var settings = CompressionSettings()
        settings.quality = .balanced
        settings.resolution = .p1080
        settings.audio = .automatic
        let estimate = CompressionEstimate.make(
            metadata: .fromInventoryItem(item),
            settings: settings,
            codec: VideoCompressionService.preferredCodec()
        )
        let estimated = estimate.estimatedByteCount ?? 0
        #expect(estimated > 0)
        #expect(estimated < 200_000_000)

        let reservation = CompressionSpaceCheck.reservation(for: item, settings: settings)
        #expect(reservation.fallbackNote == nil)
        #expect(reservation.downloadBytes == 1_000_000_000)
        #expect(reservation.compressedCopyBytes == estimated)
        #expect(reservation.marginBytes == 200_000_000)
        #expect(reservation.totalBytes == 1_000_000_000 + estimated + 200_000_000)

        let oldReserve = 1_000_000_000 + 1_000_000_000 + 200_000_000
        let available = reservation.totalBytes
        #expect(available < oldReserve)
        #expect(CompressionSpaceCheck.blockMessage(for: item, availableBytes: available, settings: settings) == nil)
    }

    @Test func finishedBatchDownloadIsDeletedAndTheNextDownloadIsKept() throws {
        AppCacheService.prepare()
        let finished = AppCacheService.cacheDirectory.appendingPathComponent("compress-source-finished.mov")
        let next = AppCacheService.cacheDirectory.appendingPathComponent("compress-source-next.mov")
        let original = FileManager.default.temporaryDirectory.appendingPathComponent("user-original.mov")
        try Data("finished".utf8).write(to: finished)
        try Data("next".utf8).write(to: next)
        try Data("original".utf8).write(to: original)
        defer {
            try? FileManager.default.removeItem(at: finished)
            try? FileManager.default.removeItem(at: next)
            try? FileManager.default.removeItem(at: original)
        }

        #expect(BatchDownloadCleanup.shouldDelete(finishedURL: finished, keeping: [next]))
        #expect(BatchDownloadCleanup.shouldDelete(finishedURL: next, keeping: [next]) == false)
        #expect(BatchDownloadCleanup.shouldDelete(finishedURL: original, keeping: []) == false)
    }

    @Test func folderNamesMissingFromPhotosAreListed() {
        let photos = [
            sample(name: "DJI_0001.MP4", kind: .video, bytes: 10),
            sample(name: "IMG_0002.MOV", kind: .video, bytes: 20),
        ]
        let folder = [
            sample(name: "dji_0001.mp4", kind: .videoFile, bytes: 10, path: "dji_0001.mp4"),
            sample(name: "DJI_0003.MP4", kind: .videoFile, bytes: 30, path: "DJI_0003.MP4"),
            sample(name: "notes.txt", kind: .document, bytes: 4, path: "notes.txt"),
            sample(name: "IMG_0002.MOV", kind: .videoFile, bytes: 20, path: "Clips/IMG_0002.MOV"),
        ]
        let result = PhotoFolderNameCheck.compare(folderItems: folder, photoItems: photos)
        #expect(result.folderFileCount == 3)
        #expect(result.matchCount == 1)
        #expect(result.missing.map(\.name) == ["DJI_0003.MP4", "notes.txt"])
        #expect(PhotoFolderNameCheck.isDirectlyInSelectedFolder(folder[3]) == false)
    }

    @Test func iso6709KeepsLatitudeLongitudeAndAltitude() {
        let location = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: -34.6037, longitude: -58.3816),
            altitude: 25,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            timestamp: now
        )
        #expect(VideoCompressionService.iso6709String(for: location) == "-34.6037-058.3816+025.000/")
    }

    @Test func recordingDeviceFilterKeepsMatchingItems() {
        let items = [
            sample(name: "phone", bytes: 10, recordingDevice: "Apple iPhone 15"),
            sample(name: "camera", bytes: 20, recordingDevice: "Canon EOS R5"),
            sample(name: "unknown", bytes: 5),
        ]
        var query = InventoryQuery()
        query.recordingDevice = "Apple iPhone 15"
        #expect(query.apply(to: items, now: now).map(\.name) == ["phone"])

        query.recordingDevice = InventorySummaries.unknownRecordingDevice
        #expect(query.apply(to: items, now: now).map(\.name) == ["unknown"])
    }

    @Test func topRecordingDevicesRanksByKnownSize() {
        let items = [
            sample(name: "a", bytes: 10, recordingDevice: "Apple iPhone 15"),
            sample(name: "b", bytes: 40, recordingDevice: "Apple iPhone 15"),
            sample(name: "c", bytes: 30, recordingDevice: "Canon EOS R5"),
            sample(name: "d", bytes: 5, recordingDevice: "GoPro HERO12"),
            sample(name: "e", bytes: 4, recordingDevice: "Sony A7 IV"),
            sample(name: "f", bytes: 3, recordingDevice: "Fujifilm X-T5"),
            sample(name: "g", bytes: 2, recordingDevice: "Nikon Z8"),
            sample(name: "h", bytes: 100),
        ]
        let top = InventorySummaries.topRecordingDevices(of: items, limit: 5)
        #expect(top.map(\.name) == [
            "Apple iPhone 15",
            "Canon EOS R5",
            "GoPro HERO12",
            "Sony A7 IV",
            "Fujifilm X-T5",
        ])
        #expect(top[0].knownByteCount == 50)
        #expect(top[0].itemCount == 2)
    }

    @Test func batchKeepsSelectedVideosInListOrder() {
        let items = [
            sample(name: "photo", kind: .photo, bytes: 1),
            sample(name: "second", kind: .video, bytes: 2),
            sample(name: "first", kind: .videoFile, bytes: 3, path: "first.mov"),
            sample(name: "screen", kind: .screenRecording, bytes: 4),
            sample(name: "skipped", kind: .video, bytes: 5),
        ]
        let videos = CompressionBatch.videos(
            in: items,
            selectedIDs: ["photo", "second", "first", "screen"]
        )
        #expect(videos.map(\.name) == ["second", "first", "screen"])
        #expect(CompressionBatch.nextItem(in: videos, after: 0)?.name == "first")
        #expect(CompressionBatch.nextItem(in: videos, after: 1)?.name == "screen")
        #expect(CompressionBatch.nextItem(in: videos, after: 2) == nil)
    }

    @Test func batchRequestKeepsSelectedPhotoVideos() {
        let items = [
            sample(name: "DJI_0383.MP4", kind: .video, bytes: 52_500_000),
            sample(name: "DJI_0347.MP4", kind: .video, bytes: 53_000_000),
            sample(name: "DJI_0013.MP4", kind: .video, bytes: 53_000_000),
            sample(name: "DJI_0272.MP4", kind: .video, bytes: 56_700_000),
            sample(name: "shot", kind: .photo, bytes: 4),
        ]
        let request = CompressionBatch.request(
            in: items,
            selectedIDs: ["DJI_0383.MP4", "DJI_0347.MP4", "DJI_0013.MP4", "DJI_0272.MP4"]
        )
        #expect(request.items.map(\.name) == ["DJI_0383.MP4", "DJI_0347.MP4", "DJI_0013.MP4", "DJI_0272.MP4"])
        #expect(request.skippedCount == 0)
    }

    @Test func photosDeleteCancelIsRecognized() {
        let cancelled = NSError(
            domain: PHPhotosErrorDomain,
            code: PHPhotosError.userCancelled.rawValue
        )
        #expect(PhotosInventoryService.isDeleteCancelled(cancelled))

        let wrapped = NSError(
            domain: NSCocoaErrorDomain,
            code: NSUserCancelledError,
            userInfo: [NSUnderlyingErrorKey: cancelled]
        )
        #expect(PhotosInventoryService.isDeleteCancelled(wrapped))
        #expect(PhotosInventoryService.isDeleteCancelled(NSError(domain: PHPhotosErrorDomain, code: 1)) == false)
    }

    @Test func photoReplaceRemovesOriginalAndKeepsTheSavedCopy() {
        let original = sample(name: "DJI_0001.MP4", kind: .video, bytes: 900, photoLocalIdentifier: "original")
        let kept = sample(name: "IMG_0002.HEIC", bytes: 20, photoLocalIdentifier: "kept")
        let saved = sample(name: "Compressed.mov", kind: .video, bytes: 200, photoLocalIdentifier: "saved")
        let removed = InventoryEdits.removePhotos(
            from: [original, kept],
            localIdentifiers: [original.photoLocalIdentifier ?? ""]
        )
        let after = InventoryEdits.upsertPhoto(in: removed, item: saved)
        #expect(after.map(\.photoLocalIdentifier) == ["saved", "kept"])
        #expect(after.map(\.byteCount) == [200, 20])
    }

    @Test func photoSaveUpdatesOneItemWithoutReplacingTheLibrary() {
        let original = sample(name: "DJI_0001.MP4", kind: .video, bytes: 900, photoLocalIdentifier: "original")
        let kept = sample(name: "IMG_0002.HEIC", bytes: 20, photoLocalIdentifier: "kept")
        let saved = sample(name: "Compressed.mov", kind: .video, bytes: 200, photoLocalIdentifier: "saved")
        let library = [
            original,
            kept,
        ]
        let afterSave = InventoryEdits.upsertPhoto(in: library, item: saved)
        #expect(afterSave.map(\.name) == ["Compressed.mov", "DJI_0001.MP4", "IMG_0002.HEIC"])

        let replaced = original.replacing(byteCount: 200)
        let afterReplace = InventoryEdits.upsertPhoto(in: library, item: replaced)
        #expect(afterReplace.map(\.byteCount) == [200, 20])
        #expect(afterReplace.count == 2)
    }

    @Test func recordingDeviceComesFromDJIFileName() {
        #expect(RecordingDeviceService.fromFileName("DJI_0001.MP4") == "DJI")
        #expect(RecordingDeviceService.fromFileName("DJI_20231221120000_0001_D.MP4") == "DJI")
        #expect(RecordingDeviceService.fromFileName("DJI Mini 4 Pro_0001.MP4") == "DJI Mini 4 Pro")
        #expect(RecordingDeviceService.fromFileName("dji-air-3s_0042.mov") == "DJI air 3s")
        #expect(RecordingDeviceService.fromFileName("IMG_0001.HEIC") == nil)
        #expect(RecordingDeviceService.fromFileName("holiday.mov") == nil)
    }

    @Test func vanishedCacheFileIsNotAClearFailure() throws {
        let underlying = NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXError.ENOENT.rawValue))
        let vanished = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileNoSuchFileError,
            userInfo: [
                NSFilePathErrorKey: "/tmp/tmpsqlitetruncatedbHqxJAD",
                NSUnderlyingErrorKey: underlying,
            ]
        )
        #expect(AppCacheService.isMissingFile(vanished))
        #expect(AppCacheService.isMissingFile(NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXError.EBUSY.rawValue))) == false)
        #expect(AppCacheService.isSystemCacheDatabase(URL(fileURLWithPath: "/tmp/Cache.db")))
        #expect(AppCacheService.isSystemCacheDatabase(URL(fileURLWithPath: "/tmp/Cache.db-wal")))
        #expect(AppCacheService.isSystemCacheDatabase(URL(fileURLWithPath: "/tmp/Cache.db-shm")))
        #expect(AppCacheService.isSystemCacheDatabase(URL(fileURLWithPath: "/tmp/preview.jpg")) == false)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("idiskfreer-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let gone = directory.appendingPathComponent("tmpsqlitetruncatedbHqxJAD")
        try Data("temp".utf8).write(to: gone)
        try FileManager.default.removeItem(at: gone)
        try AppCacheService.removeCacheItem(at: gone)

        let preview = directory.appendingPathComponent("preview.jpg")
        try Data("jpg".utf8).write(to: preview)
        try AppCacheService.removeCacheItem(at: preview)
        #expect(FileManager.default.fileExists(atPath: preview.path) == false)
    }

    @Test func encodingUsesEveryCoreWhenTheVideoIsLongEnough() {
        #expect(VideoCompressionService.encodingWorkerCount(durationSeconds: 2, processorCount: 8) == 1)
        #expect(VideoCompressionService.encodingWorkerCount(durationSeconds: 30, processorCount: 8) == 8)
        #expect(VideoCompressionService.encodingWorkerCount(durationSeconds: 10, processorCount: 8) == 5)
        #expect(VideoCompressionService.encodingWorkerCount(durationSeconds: 30, processorCount: 1) == 1)

        let ranges = VideoCompressionService.segmentRanges(
            duration: CMTime(seconds: 10, preferredTimescale: 600),
            parts: 4
        )
        #expect(ranges.count == 4)
        #expect(ranges.first?.start == .zero)
        #expect(abs((ranges.last?.end.seconds ?? 0) - 10) < 0.001)
        for index in 1..<ranges.count {
            #expect(ranges[index].start == ranges[index - 1].end)
        }
    }

    @Test func parallelCompressionWritesTheFullVideo() async throws {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let expectedWorkers = cores > 1 ? 2 : 1
        #expect(VideoCompressionService.encodingWorkerCount(durationSeconds: 5, processorCount: cores) == expectedWorkers)

        let source = try makeSilentVideo(seconds: 5)
        defer { try? FileManager.default.removeItem(at: source) }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("parallel-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: output) }
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let result = try await VideoCompressionService.compress(
            asset: AVURLAsset(url: source),
            originalByteCount: size,
            settings: CompressionSettings(quality: .balanced, resolution: .original, audio: .automatic),
            outputURL: output,
            cancelFlag: CompressionCancelFlag(),
            progress: { _ in }
        )
        #expect(result.compressedByteCount > 0)
        let compressed = AVURLAsset(url: output)
        let duration = try await compressed.load(.duration)
        #expect(duration.seconds > 4.5)
        #expect(duration.seconds < 5.5)
        let tracks = try await compressed.loadTracks(withMediaType: .video)
        #expect(tracks.count == 1)
        let frameSize = try await tracks[0].load(.naturalSize)
        #expect(Int(frameSize.width) == 320)
        #expect(Int(frameSize.height) == 240)
    }

    @Test func cancelledCompressionIsRecognized() {
        #expect(VideoCompressionError.isCancelled(VideoCompressionError.cancelled))
        #expect(VideoCompressionError.isCancelled(CancellationError()))
        #expect(VideoCompressionError.isCancelled(VideoCompressionError.notAVideo) == false)
        let flag = CompressionCancelFlag()
        #expect(flag.isCancelled == false)
        flag.cancel()
        #expect(flag.isCancelled)
    }

    @Test func mkvFilesAreVideosEvenWhenTheSystemTypeIsUnknown() {
        let folder = URL(fileURLWithPath: "/tmp/Videos", isDirectory: true)
        let mkv = DriveInventoryService.fileURL(
            folderURL: folder,
            relativePath: "Clase 21 \"Compasión\".mkv"
        )
        #expect(FileKindClassifier.kind(for: mkv, contentType: nil) == .videoFile)
        #expect(FileKindClassifier.kind(for: mkv, contentType: .data) == .videoFile)
        #expect(FileKindClassifier.isVideoFileName("Reto de Meditación : 07 de Agosto .mkv"))

        let alreadyScanned = sample(
            name: "Clase 21 \"Compasión\".mkv",
            kind: .other,
            bytes: 10,
            path: "Clase 21 \"Compasión\".mkv"
        )
        #expect(alreadyScanned.isCompressibleVideo)
        #expect(CompressionBatch.videos(in: [alreadyScanned], selectedIDs: [alreadyScanned.id]).map(\.name) == [alreadyScanned.name])

        let photo = sample(name: "shot", kind: .photo, bytes: 4)
        #expect(photo.isCompressibleVideo == false)
    }

    @Test func fileURLPreservesQuotesColonsAccentsAndTrailingSpaces() {
        let folder = URL(fileURLWithPath: "/tmp/Videos mama", isDirectory: true)
        let names = [
            "Clase 21 \"Compasión\".mkv",
            "Reto de Meditación : 07 de Agosto .mkv",
        ]
        for name in names {
            let url = DriveInventoryService.fileURL(folderURL: folder, relativePath: name)
            #expect(url.lastPathComponent == name)
            #expect(DriveInventoryService.relativePath(of: url, base: folder) == name)
        }
    }

    private func makeSilentVideo(seconds: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("source-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: 320,
                AVVideoHeightKey: 240,
            ]
        )
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 320,
                kCVPixelBufferHeightKey as String: 240,
            ]
        )
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? VideoCompressionError.writerFailed("Could not start the test video.")
        }
        writer.startSession(atSourceTime: .zero)
        let frames = seconds * 10
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.002)
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 320, 240, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else {
                throw VideoCompressionError.writerFailed("Could not create a test frame.")
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, Int32(frame % 255), CVPixelBufferGetDataSize(buffer))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let time = CMTime(value: CMTimeValue(frame), timescale: 10)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw writer.error ?? VideoCompressionError.writerFailed("Could not write a test frame.")
            }
        }
        input.markAsFinished()
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()
        guard writer.status == .completed else {
            throw writer.error ?? VideoCompressionError.writerFailed("The test video was not written.")
        }
        return url
    }
}
