import AVFoundation
import Foundation
import Observation
import Photos
import PhotosUI
import UIKit

@MainActor
@Observable
final class InventoryStore {
    var photosAccess: PhotosAccessState = PhotosInventoryService.currentAccess()
    var photoItems: [InventoryItem] = []
    var fileItems: [InventoryItem] = []
    var deviceStorage: DeviceStorageSnapshot? = DeviceStorageService.currentSnapshot()

    var photosQuery = InventoryQuery()
    var filesQuery = InventoryQuery()

    var isScanningPhotos = false
    var photosScanProgress: PhotosScanProgress?
    var photosError: String?
    var lastPhotosScan: Date?

    var isScanningFiles = false
    var filesScanProgress: DriveScanProgress?
    var filesError: String?
    var lastFilesScan: Date?
    var selectedFolderName: String?

    var isDeleting = false
    var deleteError: String?

    var cacheSnapshot = AppCacheService.snapshot()
    var cacheError: String?
    var isClearingCache = false

    var isSavingCompression = false
    var compressionSaveProgress = CompressionSaveProgress.step("Saving…", fraction: 0)
    var compressionError: String?
    var compressionSaveMessage: String?
    var isCompressing = false
    var compressionProgress = CompressionProgress.checkingSpace()
    var compressionItemName = ""
    var compressionQueueCount = 0
    var compressionBackgroundNote: String?
    var stayOnCompressionScreen = false
    var isBatchCompressionPresented = false
    var previewPlaybackStopID = 0
    var nextDownloadItemName: String?
    var nextDownloadProgress: CompressionProgress?
    var nextDownloadNote: String?
    var replaceDeleteCancelled = false
    var isCancellingCompression = false

    let log = AppLog.shared
    private var previewPlayers: [ObjectIdentifier: AVPlayer] = [:]

    private var photosScanTask: Task<Void, Never>?
    private var filesScanTask: Task<Void, Never>?
    private var compressionBusy = false
    private var compressionWaiters: [CheckedContinuation<Bool, Never>] = []
    private var activeCancelFlag: CompressionCancelFlag?
    private var prefetchJob: PrefetchJob?
    private var prefetchedSources: [String: PrefetchedSource] = [:]
    private var consumedPrefetchIDs: Set<String> = []
    private var batchDownloadURLs: [String: URL] = [:]
    private var activeCompressionSettings = CompressionSettings()
    private let bookmarkDefaultsKey = "iDiskFreer.driveFolderBookmark"
    private let folderNameDefaultsKey = "iDiskFreer.driveFolderName"

    var allItems: [InventoryItem] {
        photoItems + fileItems
    }

    var filteredPhotoItems: [InventoryItem] {
        photosQuery.apply(to: photoItems)
    }

    var filteredFileItems: [InventoryItem] {
        filesQuery.apply(to: fileItems)
    }

    init() {
        selectedFolderName = UserDefaults.standard.string(forKey: folderNameDefaultsKey)
        CompressionBackgroundService.shared.registerAtLaunch()
        log.info("InventoryStore started folder=\(selectedFolderName ?? "none")")
        clearCache()
    }

    func registerPreviewPlayer(_ player: AVPlayer) {
        previewPlayers[ObjectIdentifier(player)] = player
    }

    func unregisterPreviewPlayer(_ player: AVPlayer) {
        previewPlayers.removeValue(forKey: ObjectIdentifier(player))
    }

    func stopPreviewPlayback() {
        for player in previewPlayers.values {
            player.pause()
            player.rate = 0
        }
        previewPlaybackStopID += 1
        log.info("stopped preview playback players=\(previewPlayers.count)")
    }

    func refreshAccessAndStorage() {
        photosAccess = PhotosInventoryService.currentAccess()
        deviceStorage = DeviceStorageService.currentSnapshot()
        refreshCacheSize()
    }

    func refreshCacheSize() {
        cacheSnapshot = AppCacheService.snapshot()
        log.info("cache size bytes=\(cacheSnapshot.byteCount) files=\(cacheSnapshot.fileCount)")
    }

    func clearCache() {
        guard !isClearingCache else { return }
        isClearingCache = true
        cacheError = nil
        Task { @MainActor in
            do {
                let snapshot = try await Task.detached(priority: .utility) {
                    try AppCacheService.clear()
                }.value
                cacheSnapshot = snapshot
                deviceStorage = DeviceStorageService.currentSnapshot()
                log.info("cache cleared bytes=\(snapshot.byteCount) files=\(snapshot.fileCount)")
            } catch {
                cacheError = ErrorText.detailed(error, context: "Could not clear the app cache")
                log.error(error, context: "clearCache failed")
                refreshCacheSize()
            }
            isClearingCache = false
        }
    }

    func requestPhotosAccess() async {
        photosAccess = await PhotosInventoryService.requestAccess()
        log.info("Photos access result=\(photosAccess.rawValue)")
        if photosAccess.canReadLibrary {
            await scanPhotos()
        }
    }

    func scanPhotos() async {
        guard photosAccess.canReadLibrary else { return }
        photosScanTask?.cancel()
        isScanningPhotos = true
        photosError = nil
        photosScanProgress = PhotosScanProgress(completed: 0, total: 0)

        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let items = try await PhotosInventoryService.scan { progress in
                    Task { @MainActor in
                        self.photosScanProgress = progress
                    }
                }
                await MainActor.run {
                    self.photoItems = items
                    self.lastPhotosScan = .now
                    self.isScanningPhotos = false
                    self.log.info("Photos scan finished count=\(items.count)")
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.isScanningPhotos = false
                    self.log.info("Photos scan cancelled")
                }
            } catch {
                await MainActor.run {
                    self.photosError = ErrorText.detailed(error, context: "Photos scan failed")
                    self.isScanningPhotos = false
                    self.log.error(error, context: "Photos scan failed")
                }
            }
        }
        photosScanTask = task
        await task.value
    }

    func presentLimitedLibraryPicker() {
        guard let controller = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .rootViewController
        else {
            return
        }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: controller) { [weak self] _ in
            Task { @MainActor in
                await self?.scanPhotos()
            }
        }
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    func rememberFolder(_ url: URL) {
        log.info("rememberFolder url=\(url.absoluteString)")
        do {
            let bookmark = try DriveInventoryService.makeBookmark(for: url)
            UserDefaults.standard.set(bookmark.bookmarkData, forKey: bookmarkDefaultsKey)
            UserDefaults.standard.set(bookmark.displayName, forKey: folderNameDefaultsKey)
            selectedFolderName = bookmark.displayName
            filesError = nil
            Task { await scanSelectedFolder() }
        } catch {
            filesError = ErrorText.detailed(error, context: "Could not keep access to the chosen folder")
            log.error(error, context: "rememberFolder failed")
        }
    }

    func scanSelectedFolder() async {
        guard let data = UserDefaults.standard.data(forKey: bookmarkDefaultsKey) else {
            filesError = "Choose a folder first."
            log.error("scanSelectedFolder missing bookmark")
            return
        }

        filesScanTask?.cancel()
        isScanningFiles = true
        filesError = nil
        filesScanProgress = DriveScanProgress(completed: 0, currentName: selectedFolderName ?? "Folder")
        log.info("scanSelectedFolder start name=\(selectedFolderName ?? "Folder") bookmarkBytes=\(data.count)")

        let bookmark = DriveFolderBookmark(
            displayName: selectedFolderName ?? "Folder",
            bookmarkData: data
        )

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let folderURL = try DriveInventoryService.resolve(bookmark)
                let items = try await DriveInventoryService.scan(folderURL: folderURL) { progress in
                    Task { @MainActor in
                        self.filesScanProgress = progress
                    }
                }
                self.fileItems = items
                self.lastFilesScan = .now
                self.log.info("scanSelectedFolder finished count=\(items.count)")
            } catch is CancellationError {
                self.log.info("scanSelectedFolder cancelled")
            } catch {
                self.filesError = ErrorText.detailed(error, context: "Folder scan failed")
                self.log.error(error, context: "scanSelectedFolder failed")
            }
            self.isScanningFiles = false
        }
        filesScanTask = task
        await task.value
    }

    func clearFolder() {
        filesScanTask?.cancel()
        UserDefaults.standard.removeObject(forKey: bookmarkDefaultsKey)
        UserDefaults.standard.removeObject(forKey: folderNameDefaultsKey)
        selectedFolderName = nil
        fileItems = []
        lastFilesScan = nil
        filesError = nil
        filesScanProgress = nil
        isScanningFiles = false
        log.info("Forgot chosen folder")
    }

    func resolvedFolderURL() throws -> URL {
        guard let data = UserDefaults.standard.data(forKey: bookmarkDefaultsKey) else {
            throw DriveInventoryError.accessDenied
        }
        return try DriveInventoryService.resolve(
            DriveFolderBookmark(displayName: selectedFolderName ?? "Folder", bookmarkData: data)
        )
    }

    func deleteItems(_ items: [InventoryItem]) async {
        guard !items.isEmpty else { return }
        isDeleting = true
        deleteError = nil
        log.info("deleteItems count=\(items.count)")

        let photoIDs = items.compactMap(\.photoLocalIdentifier)
        let filePaths = items.compactMap { item -> String? in
            item.source == .files ? item.relativePath : nil
        }

        do {
            if !photoIDs.isEmpty {
                try await PhotosInventoryService.deleteAssets(localIdentifiers: photoIDs)
                let removed = Set(photoIDs)
                photoItems.removeAll { item in
                    guard let identifier = item.photoLocalIdentifier else { return false }
                    return removed.contains(identifier)
                }
                log.info("Deleted Photos assets count=\(photoIDs.count)")
            }

            if !filePaths.isEmpty {
                let folderURL = try resolvedFolderURL()
                try DriveInventoryService.deleteFiles(folderURL: folderURL, relativePaths: filePaths)
                let removed = Set(filePaths)
                fileItems.removeAll { item in
                    guard let path = item.relativePath else { return false }
                    return removed.contains(path)
                }
                log.info("Deleted files count=\(filePaths.count)")
            }
            deviceStorage = DeviceStorageService.currentSnapshot()
        } catch {
            deleteError = ErrorText.detailed(error, context: "Delete failed")
            log.error(error, context: "deleteItems failed")
        }

        isDeleting = false
    }

    func compress(
        item: InventoryItem,
        settings: CompressionSettings,
        presentsStayScreen: Bool = true,
        progress: @escaping @Sendable (CompressionProgress) -> Void
    ) async throws -> CompressionResult {
        guard item.isCompressibleVideo else {
            throw VideoCompressionError.notAVideo
        }
        stopPreviewPlayback()
        compressionError = nil
        activeCompressionSettings = settings
        log.info("compress requested name=\(item.name) quality=\(settings.quality.rawValue) size=\(settings.resolution.rawValue) audio=\(settings.audio.rawValue)")

        if compressionBusy {
            compressionQueueCount += 1
            let queued = CompressionProgress.queued("Waiting in the compression queue (\(compressionQueueCount) ahead)…")
            publish(queued, progress: progress)
            let shouldContinue = await withCheckedContinuation { continuation in
                compressionWaiters.append(continuation)
            }
            compressionQueueCount = max(compressionQueueCount - 1, 0)
            if !shouldContinue {
                throw VideoCompressionError.cancelled
            }
        }

        compressionBusy = true
        isCancellingCompression = false
        isCompressing = true
        compressionItemName = item.name
        let cancelFlag = CompressionCancelFlag()
        activeCancelFlag = cancelFlag
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            stayOnCompressionScreen = false
            isCompressing = false
            isCancellingCompression = false
            activeCancelFlag = nil
            compressionBusy = false
            if !compressionWaiters.isEmpty {
                compressionWaiters.removeFirst().resume(returning: true)
            }
        }

        let report: @Sendable (CompressionProgress) -> Void = { [weak self] value in
            progress(value)
            Task { @MainActor in
                self?.publish(value, progress: { _ in })
            }
        }

        publish(.checkingSpace(), progress: progress)
        try cancelFlag.throwIfCancelled()
        deviceStorage = DeviceStorageService.currentSnapshot()
        let reservation = CompressionSpaceCheck.reservation(for: item, settings: settings)
        log.info("compress space name=\(item.name) download=\(reservation.downloadBytes) compressed=\(reservation.compressedCopyBytes) margin=\(reservation.marginBytes) needed=\(reservation.totalBytes) fallback=\(reservation.fallbackNote ?? "none")")
        if let message = CompressionSpaceCheck.blockMessage(for: item, availableBytes: deviceStorage?.availableBytes, settings: settings) {
            log.info("compress blocked for free space name=\(item.name) available=\(deviceStorage?.availableBytes ?? -1) needed=\(reservation.totalBytes)")
            throw VideoCompressionError.insufficientSpace(message)
        }
        try cancelFlag.throwIfCancelled()

        stayOnCompressionScreen = presentsStayScreen
        UIApplication.shared.isIdleTimerDisabled = true

        _ = CompressionBackgroundService.shared.beginJob(title: item.name, cancelFlag: cancelFlag)
        let background = await CompressionBackgroundService.shared.submitContinuedProcessing(
            title: item.name,
            subtitle: "Starting…"
        )
        switch background {
        case .continuedProcessing:
            await CompressionLiveActivityService.endExisting()
            compressionBackgroundNote = "If you leave the app, iOS may keep this compression running and show progress on the system compression card. The system can still stop it."
        case .foregroundOnly(let message):
            CompressionLiveActivityService.start(videoName: item.name, progress: compressionProgress)
            compressionBackgroundNote = message
        }
        try cancelFlag.throwIfCancelled()

        do {
            let result = try await performCompression(
                item: item,
                settings: settings,
                cancelFlag: cancelFlag,
                progress: report
            )
            CompressionBackgroundService.shared.finish(success: true)
            CompressionLiveActivityService.end(detail: "Compression finished")
            return result
        } catch {
            CompressionBackgroundService.shared.finish(success: false)
            CompressionLiveActivityService.end(detail: error.localizedDescription)
            throw error
        }
    }

    private func performCompression(
        item: InventoryItem,
        settings: CompressionSettings,
        cancelFlag: CompressionCancelFlag,
        progress: @escaping @Sendable (CompressionProgress) -> Void
    ) async throws -> CompressionResult {
        try cancelFlag.throwIfCancelled()
        let asset: AVAsset
        var accessedFolder: URL?
        var photoIdentifier: String?
        var originalURL: URL?
        if prefetchJob?.itemID == item.id, let nextDownloadProgress {
            progress(nextDownloadProgress)
        }
        if let prepared = await takePreparedSource(for: item) {
            if item.photoLocalIdentifier != nil {
                asset = AVURLAsset(url: prepared)
                originalURL = prepared
                photoIdentifier = item.photoLocalIdentifier
            } else if item.relativePath != nil {
                let folderURL = try resolvedFolderURL()
                if folderURL.startAccessingSecurityScopedResource() {
                    accessedFolder = folderURL
                }
                asset = AVURLAsset(url: prepared)
                originalURL = prepared
            } else {
                throw VideoCompressionError.sourceUnavailable
            }
            progress(.transfer(
                phase: .opening,
                completedBytes: item.byteCount,
                totalBytes: item.byteCount,
                fraction: 1
            ))
        } else if let identifier = item.photoLocalIdentifier {
            let loaded = try await VideoCompressionService.loadPhotoAsset(
                localIdentifier: identifier,
                expectedBytes: item.byteCount,
                cancelFlag: cancelFlag,
                progress: progress
            )
            asset = loaded.asset
            originalURL = loaded.sourceURL
            photoIdentifier = identifier
        } else if let relativePath = item.relativePath {
            let folderURL = try resolvedFolderURL()
            if folderURL.startAccessingSecurityScopedResource() {
                accessedFolder = folderURL
            }
            let fileURL = try await VideoCompressionService.prepareFileForCompression(
                folderURL: folderURL,
                relativePath: relativePath,
                expectedBytes: item.byteCount,
                cancelFlag: cancelFlag,
                progress: progress
            )
            asset = AVURLAsset(url: fileURL)
            originalURL = fileURL
        } else {
            throw VideoCompressionError.sourceUnavailable
        }
        rememberBatchDownload(originalURL, itemID: item.id)
        defer {
            accessedFolder?.stopAccessingSecurityScopedResource()
        }

        AppCacheService.prepare()
        let outputURL = AppCacheService.cacheDirectory
            .appendingPathComponent("compress-\(UUID().uuidString).mov")
        let originalSize = item.byteCount ?? 0
        do {
            return try await VideoCompressionService.compress(
                asset: asset,
                originalByteCount: originalSize,
                settings: settings,
                outputURL: outputURL,
                cancelFlag: cancelFlag,
                photoLocalIdentifier: photoIdentifier,
                originalURL: originalURL,
                progress: progress
            )
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
    }

    func cancelCompression(waitingInQueue: Bool) {
        if waitingInQueue {
            log.info("queued compression cancel requested")
            let waiters = compressionWaiters
            compressionWaiters.removeAll()
            compressionQueueCount = 0
            for waiter in waiters {
                waiter.resume(returning: false)
            }
            return
        }
        log.info("compression cancel requested")
        isCancellingCompression = true
        activeCancelFlag?.cancel()
        cancelPrefetch()
    }

    private func publish(_ progress: CompressionProgress, progress callback: @escaping @Sendable (CompressionProgress) -> Void) {
        compressionProgress = progress
        CompressionBackgroundService.shared.report(progress)
        CompressionLiveActivityService.update(progress)
        callback(progress)
    }

    func saveCompressedCopy(of item: InventoryItem, result: CompressionResult) async -> Bool {
        isSavingCompression = true
        compressionError = nil
        compressionSaveMessage = nil
        replaceDeleteCancelled = false
        compressionSaveProgress = .step("Saving a smaller copy…", fraction: 0.02)
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            isSavingCompression = false
        }
        do {
            if item.source == .photos {
                let added = try await VideoCompressionService.savePhotoCopy(
                    from: result.outputURL,
                    photoLocalIdentifier: item.photoLocalIdentifier
                ) { [weak self] progress in
                    Task { @MainActor in
                        self?.compressionSaveProgress = progress
                    }
                }
                if let added {
                    let saved = PhotosInventoryService.item(
                        localIdentifier: added,
                        byteCount: result.compressedByteCount
                    )
                    photoItems = InventoryEdits.upsertPhoto(in: photoItems, item: saved)
                }
            } else if item.relativePath != nil {
                let folderURL = try resolvedFolderURL()
                let accessed = folderURL.startAccessingSecurityScopedResource()
                defer {
                    if accessed { folderURL.stopAccessingSecurityScopedResource() }
                }
                let relativePath = item.relativePath ?? ""
                let outputURL = result.outputURL
                let savedPath = try await Task.detached(priority: .userInitiated) { [weak self] in
                    try VideoCompressionService.saveFileCopy(
                        folderURL: folderURL,
                        relativePath: relativePath,
                        compressedURL: outputURL
                    ) { progress in
                        Task { @MainActor in
                            self?.compressionSaveProgress = progress
                        }
                    }
                }.value
                let saved = fileInventoryItem(
                    relativePath: savedPath,
                    byteCount: result.compressedByteCount,
                    basedOn: item
                )
                fileItems = InventoryEdits.upsertFile(in: fileItems, item: saved)
            }
            log.info("saved compressed copy original=\(result.originalByteCount) compressed=\(result.compressedByteCount)")
            refreshCacheSize()
            compressionSaveProgress = .step("Saved a smaller copy. The original was kept.", fraction: 1)
            compressionSaveMessage = "Saved a smaller copy. The original was kept."
            return true
        } catch {
            compressionError = ErrorText.detailed(error, context: "Could not save the compressed copy")
            log.error(error, context: "saveCompressedCopy failed")
            return false
        }
    }

    func prepareCompressionReview() {
        replaceDeleteCancelled = false
        compressionError = nil
        compressionSaveMessage = nil
    }

    func replaceOriginal(
        _ item: InventoryItem,
        with result: CompressionResult,
        prefetching next: InventoryItem? = nil
    ) async -> Bool {
        if let next {
            prefetchDownload(of: next)
        }
        isSavingCompression = true
        compressionError = nil
        compressionSaveMessage = nil
        replaceDeleteCancelled = false
        compressionSaveProgress = .step("Saving the compressed video…", fraction: 0.02)
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            isSavingCompression = false
        }
        do {
            if item.photoLocalIdentifier != nil {
                let update = try await VideoCompressionService.replacePhoto(
                    localIdentifier: item.photoLocalIdentifier ?? "",
                    compressedURL: result.outputURL
                ) { [weak self] progress in
                    Task { @MainActor in
                        self?.compressionSaveProgress = progress
                    }
                }
                applyPhotoLibraryUpdate(update, compressedByteCount: result.compressedByteCount)
                if update.deleteCancelled {
                    compressionSaveMessage = "Saved the compressed copy. Photos delete was cancelled, so the original is still there."
                    replaceDeleteCancelled = true
                    refreshCacheSize()
                    return false
                }
                if let message = update.deleteFailedMessage {
                    compressionError = message
                    replaceDeleteCancelled = true
                    refreshCacheSize()
                    return false
                }
            } else if let relativePath = item.relativePath {
                let folderURL = try resolvedFolderURL()
                let accessed = folderURL.startAccessingSecurityScopedResource()
                defer {
                    if accessed { folderURL.stopAccessingSecurityScopedResource() }
                }
                let outputURL = result.outputURL
                try await Task.detached(priority: .userInitiated) { [weak self] in
                    try VideoCompressionService.replaceFile(
                        folderURL: folderURL,
                        relativePath: relativePath,
                        compressedURL: outputURL
                    ) { progress in
                        Task { @MainActor in
                            self?.compressionSaveProgress = progress
                        }
                    }
                }.value
                fileItems = InventoryEdits.upsertFile(
                    in: fileItems,
                    item: item.replacing(byteCount: result.compressedByteCount)
                )
            }
            log.info("replaced original with compressed video compressed=\(result.compressedByteCount)")
            deviceStorage = DeviceStorageService.currentSnapshot()
            refreshCacheSize()
            if item.photoLocalIdentifier != nil {
                compressionSaveProgress = .step("Moved the original to Recently Deleted.", fraction: 1)
                compressionSaveMessage = "Saved the compressed video and moved the original to Recently Deleted. Empty Recently Deleted in Photos to free the space."
            } else {
                compressionSaveProgress = .step("Replaced the original.", fraction: 1)
                compressionSaveMessage = "Replaced the original."
            }
            return true
        } catch {
            compressionError = ErrorText.detailed(error, context: "Could not replace the original")
            log.error(error, context: "replaceOriginal failed")
            return false
        }
    }

    private func fileInventoryItem(
        relativePath: String,
        byteCount: Int64,
        basedOn original: InventoryItem
    ) -> InventoryItem {
        let name = (relativePath as NSString).lastPathComponent
        return InventoryItem(
            id: "file:\(relativePath)",
            source: .files,
            name: name,
            kind: .videoFile,
            byteCount: byteCount,
            createdAt: original.createdAt,
            modifiedAt: original.modifiedAt,
            duration: original.duration,
            pixelWidth: original.pixelWidth,
            pixelHeight: original.pixelHeight,
            isFavorite: false,
            cloudAvailability: .local,
            relativePath: relativePath,
            photoLocalIdentifier: nil,
            fileURLString: original.fileURLString,
            recordingDevice: RecordingDeviceService.fromFileName(name)
        )
    }

    func prefetchDownload(of item: InventoryItem) {
        guard item.isCompressibleVideo else { return }
        if prefetchedSources[item.id] != nil { return }
        if prefetchJob?.itemID == item.id { return }
        cancelInFlightPrefetch()
        deviceStorage = DeviceStorageService.currentSnapshot()
        let reservation = CompressionSpaceCheck.reservation(for: item, settings: activeCompressionSettings)
        if let message = CompressionSpaceCheck.blockMessage(
            for: item,
            availableBytes: deviceStorage?.availableBytes,
            settings: activeCompressionSettings
        ) {
            nextDownloadItemName = item.name
            nextDownloadProgress = nil
            nextDownloadNote = message
            log.info("prefetch skipped for free space name=\(item.name) needed=\(reservation.totalBytes) fallback=\(reservation.fallbackNote ?? "none")")
            return
        }

        nextDownloadNote = nil
        nextDownloadItemName = item.name
        nextDownloadProgress = .transfer(
            phase: .downloading,
            completedBytes: 0,
            totalBytes: item.byteCount,
            fraction: 0
        )
        let flag = CompressionCancelFlag()
        let itemID = item.id
        let itemName = item.name
        let task = Task { @MainActor [weak self] () -> PrefetchedSource in
            guard let self else { throw VideoCompressionError.cancelled }
            return try await self.downloadPrefetchSource(item, cancelFlag: flag)
        }
        prefetchJob = PrefetchJob(itemID: itemID, task: task, cancelFlag: flag)
        Task { @MainActor [weak self] in
            do {
                let source = try await task.value
                self?.storePrefetchResult(source, itemID: itemID, name: itemName)
            } catch {
                self?.storePrefetchFailure(itemID: itemID, name: itemName, error: error)
            }
        }
    }

    func cancelPrefetch() {
        cancelInFlightPrefetch()
        for source in prefetchedSources.values where source.removeWhenCancelled {
            try? FileManager.default.removeItem(at: source.url)
        }
        prefetchedSources.removeAll()
        consumedPrefetchIDs.removeAll()
        clearNextDownloadDisplay()
    }

    func releaseFinishedBatchDownload(for item: InventoryItem, keeping next: InventoryItem?) {
        guard let url = batchDownloadURLs.removeValue(forKey: item.id) else { return }
        var kept: [URL] = []
        if let next {
            if let nextURL = batchDownloadURLs[next.id] {
                kept.append(nextURL)
            }
            if let ready = prefetchedSources[next.id] {
                kept.append(ready.url)
            }
        }
        guard BatchDownloadCleanup.shouldDelete(finishedURL: url, keeping: kept) else {
            log.info("kept downloaded cache file name=\(item.name) path=\(url.lastPathComponent)")
            return
        }
        try? FileManager.default.removeItem(at: url)
        refreshCacheSize()
        log.info("deleted finished batch download name=\(item.name) path=\(url.lastPathComponent) keptNext=\(next?.name ?? "none")")
    }

    func releaseBatchDownloads() {
        let kept = Set(prefetchedSources.values.map(\.url.standardizedFileURL.path))
        for (itemID, url) in batchDownloadURLs {
            if kept.contains(url.standardizedFileURL.path) { continue }
            if BatchDownloadCleanup.shouldDelete(finishedURL: url, keeping: []) {
                try? FileManager.default.removeItem(at: url)
                log.info("deleted batch download on close id=\(itemID) path=\(url.lastPathComponent)")
            }
        }
        batchDownloadURLs.removeAll()
        refreshCacheSize()
    }

    func deleteOriginalPhoto(_ item: InventoryItem, prefetching next: InventoryItem? = nil) async -> Bool {
        guard let identifier = item.photoLocalIdentifier else { return false }
        if let next {
            prefetchDownload(of: next)
        }
        isSavingCompression = true
        compressionError = nil
        compressionSaveMessage = nil
        replaceDeleteCancelled = false
        compressionSaveProgress = .step("Confirm the delete in Photos. The compressed copy is already saved.", fraction: 0.7)
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            isSavingCompression = false
        }
        do {
            try await PhotosInventoryService.deleteAssets(localIdentifiers: [identifier])
            photoItems = InventoryEdits.removePhotos(from: photoItems, localIdentifiers: [identifier])
            deviceStorage = DeviceStorageService.currentSnapshot()
            compressionSaveProgress = .step("Moved the original to Recently Deleted.", fraction: 1)
            compressionSaveMessage = "Moved the original to Recently Deleted. Empty Recently Deleted in Photos to free the space."
            log.info("deleted original photo after saved copy id=\(identifier)")
            return true
        } catch {
            if PhotosInventoryService.isDeleteCancelled(error) {
                compressionSaveMessage = "Photos delete was cancelled, so the original is still there."
                replaceDeleteCancelled = true
                return false
            }
            compressionError = ErrorText.detailed(error, context: "Could not delete the original")
            log.error(error, context: "deleteOriginalPhoto failed")
            replaceDeleteCancelled = true
            return false
        }
    }

    func discardCompressedResult(_ result: CompressionResult) {
        stopPreviewPlayback()
        try? FileManager.default.removeItem(at: result.outputURL)
        refreshCacheSize()
        log.info("discarded compressed result path=\(result.outputURL.lastPathComponent)")
    }

    private func applyPhotoLibraryUpdate(
        _ update: VideoCompressionService.PhotoLibraryUpdate,
        compressedByteCount: Int64
    ) {
        if let added = update.addedLocalIdentifier {
            photoItems = InventoryEdits.upsertPhoto(
                in: photoItems,
                item: PhotosInventoryService.item(
                    localIdentifier: added,
                    byteCount: compressedByteCount
                )
            )
        }
        photoItems = InventoryEdits.removePhotos(
            from: photoItems,
            localIdentifiers: update.removedLocalIdentifiers
        )
        if let updated = update.updatedLocalIdentifier {
            photoItems = InventoryEdits.upsertPhoto(
                in: photoItems,
                item: PhotosInventoryService.item(
                    localIdentifier: updated,
                    byteCount: compressedByteCount
                )
            )
        }
    }

    private func downloadPrefetchSource(
        _ item: InventoryItem,
        cancelFlag: CompressionCancelFlag
    ) async throws -> PrefetchedSource {
        let progress: @Sendable (CompressionProgress) -> Void = { [weak self] value in
            Task { @MainActor in
                self?.notePrefetchProgress(value, itemID: item.id, itemName: item.name)
            }
        }
        if let identifier = item.photoLocalIdentifier {
            let loaded = try await VideoCompressionService.loadPhotoAsset(
                localIdentifier: identifier,
                expectedBytes: item.byteCount,
                cancelFlag: cancelFlag,
                progress: progress
            )
            guard let url = loaded.sourceURL else {
                throw VideoCompressionError.sourceUnavailable
            }
            return PrefetchedSource(url: url, removeWhenCancelled: true)
        }
        if let relativePath = item.relativePath {
            let folderURL = try resolvedFolderURL()
            let accessed = folderURL.startAccessingSecurityScopedResource()
            defer {
                if accessed { folderURL.stopAccessingSecurityScopedResource() }
            }
            let fileURL = try await VideoCompressionService.prepareFileForCompression(
                folderURL: folderURL,
                relativePath: relativePath,
                expectedBytes: item.byteCount,
                cancelFlag: cancelFlag,
                progress: progress
            )
            return PrefetchedSource(url: fileURL, removeWhenCancelled: false)
        }
        throw VideoCompressionError.sourceUnavailable
    }

    private func notePrefetchProgress(_ value: CompressionProgress, itemID: String, itemName: String) {
        guard prefetchJob?.itemID == itemID else { return }
        nextDownloadItemName = itemName
        nextDownloadProgress = value
        if isCompressing, compressionItemName == itemName {
            publish(value, progress: { _ in })
        }
    }

    private func storePrefetchResult(_ source: PrefetchedSource, itemID: String, name: String) {
        if consumedPrefetchIDs.contains(itemID) { return }
        guard prefetchJob?.itemID == itemID else {
            if source.removeWhenCancelled {
                try? FileManager.default.removeItem(at: source.url)
            }
            return
        }
        prefetchJob = nil
        prefetchedSources[itemID] = source
        rememberBatchDownload(source.url, itemID: itemID)
        nextDownloadItemName = name
        nextDownloadNote = "\(name) is downloaded and waiting to compress."
    }

    private func rememberBatchDownload(_ url: URL?, itemID: String) {
        guard isBatchCompressionPresented, let url, AppCacheService.contains(url) else { return }
        batchDownloadURLs[itemID] = url
    }

    private func storePrefetchFailure(itemID: String, name: String, error: Error) {
        if consumedPrefetchIDs.contains(itemID) { return }
        guard prefetchJob?.itemID == itemID else { return }
        prefetchJob = nil
        if isPrefetchCancellation(error) {
            if nextDownloadItemName == name {
                clearNextDownloadDisplay()
            }
            return
        }
        nextDownloadItemName = name
        nextDownloadProgress = nil
        nextDownloadNote = "The next video will download when its turn starts."
        log.info("prefetch failed name=\(name) error=\(error.localizedDescription)")
    }

    private func takePreparedSource(for item: InventoryItem) async -> URL? {
        if let ready = prefetchedSources.removeValue(forKey: item.id) {
            clearNextDownloadDisplay()
            return ready.url
        }
        guard let job = prefetchJob, job.itemID == item.id else { return nil }
        consumedPrefetchIDs.insert(item.id)
        do {
            let source = try await job.task.value
            if prefetchJob?.itemID == item.id {
                prefetchJob = nil
            }
            prefetchedSources.removeValue(forKey: item.id)
            clearNextDownloadDisplay()
            return source.url
        } catch {
            if prefetchJob?.itemID == item.id {
                prefetchJob = nil
            }
            clearNextDownloadDisplay()
            log.info("prefetch was not ready name=\(item.name) error=\(error.localizedDescription)")
            return nil
        }
    }

    private func cancelInFlightPrefetch() {
        prefetchJob?.cancelFlag.cancel()
        prefetchJob?.task.cancel()
        prefetchJob = nil
    }

    private func clearNextDownloadDisplay() {
        nextDownloadItemName = nil
        nextDownloadProgress = nil
        nextDownloadNote = nil
    }

    private func isPrefetchCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let compression = error as? VideoCompressionError, case .cancelled = compression {
            return true
        }
        return false
    }
}

private struct PrefetchedSource: Sendable {
    var url: URL
    var removeWhenCancelled: Bool
}

private struct PrefetchJob {
    var itemID: String
    var task: Task<PrefetchedSource, Error>
    var cancelFlag: CompressionCancelFlag
}
