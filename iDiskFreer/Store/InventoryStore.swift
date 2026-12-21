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
    var previewPlaybackStopID = 0

    let log = AppLog.shared
    private var previewPlayers: [ObjectIdentifier: AVPlayer] = [:]

    private var photosScanTask: Task<Void, Never>?
    private var filesScanTask: Task<Void, Never>?
    private var compressionBusy = false
    private var compressionWaiters: [CheckedContinuation<Void, Never>] = []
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
        AppCacheService.prepare()
        cacheSnapshot = AppCacheService.snapshot()
        CompressionBackgroundService.shared.registerAtLaunch()
        log.info("InventoryStore started folder=\(selectedFolderName ?? "none") cache=\(cacheSnapshot.byteCount)")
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
        isClearingCache = true
        cacheError = nil
        do {
            try AppCacheService.clear()
            refreshCacheSize()
            deviceStorage = DeviceStorageService.currentSnapshot()
            log.info("cache cleared")
        } catch {
            cacheError = ErrorText.detailed(error, context: "Could not clear the app cache")
            log.error(error, context: "clearCache failed")
        }
        isClearingCache = false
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
        progress: @escaping @Sendable (CompressionProgress) -> Void
    ) async throws -> CompressionResult {
        guard item.isCompressibleVideo else {
            throw VideoCompressionError.notAVideo
        }
        stopPreviewPlayback()
        compressionError = nil
        log.info("compress requested name=\(item.name) quality=\(settings.quality.rawValue) size=\(settings.resolution.rawValue) audio=\(settings.audio.rawValue)")

        if compressionBusy {
            compressionQueueCount += 1
            let queued = CompressionProgress.queued("Waiting in the compression queue (\(compressionQueueCount) ahead)…")
            publish(queued, progress: progress)
            await withCheckedContinuation { continuation in
                compressionWaiters.append(continuation)
            }
            compressionQueueCount = max(compressionQueueCount - 1, 0)
        }

        compressionBusy = true
        isCompressing = true
        compressionItemName = item.name
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            stayOnCompressionScreen = false
            isCompressing = false
            compressionBusy = false
            if !compressionWaiters.isEmpty {
                compressionWaiters.removeFirst().resume()
            }
        }

        let report: @Sendable (CompressionProgress) -> Void = { [weak self] value in
            progress(value)
            Task { @MainActor in
                self?.publish(value, progress: { _ in })
            }
        }

        publish(.checkingSpace(), progress: progress)
        deviceStorage = DeviceStorageService.currentSnapshot()
        if let message = CompressionSpaceCheck.blockMessage(for: item, availableBytes: deviceStorage?.availableBytes) {
            log.info("compress blocked for free space name=\(item.name) available=\(deviceStorage?.availableBytes ?? -1) needed=\(CompressionSpaceCheck.requiredBytes(for: item))")
            throw VideoCompressionError.insufficientSpace(message)
        }

        stayOnCompressionScreen = true
        UIApplication.shared.isIdleTimerDisabled = true

        let cancelFlag = CompressionBackgroundService.shared.beginJob(title: item.name)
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
        let asset: AVAsset
        var accessedFolder: URL?
        var photoIdentifier: String?
        var originalURL: URL?
        if let identifier = item.photoLocalIdentifier {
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
        defer {
            accessedFolder?.stopAccessingSecurityScopedResource()
        }

        AppCacheService.prepare()
        let outputURL = AppCacheService.cacheDirectory
            .appendingPathComponent("compress-\(UUID().uuidString).mov")
        let originalSize = item.byteCount ?? 0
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

    func replaceOriginal(_ item: InventoryItem, with result: CompressionResult) async -> Bool {
        isSavingCompression = true
        compressionError = nil
        compressionSaveMessage = nil
        compressionSaveProgress = .step("Replacing the original…", fraction: 0.02)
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
                photoItems = InventoryEdits.removePhotos(
                    from: photoItems,
                    localIdentifiers: update.removedLocalIdentifiers
                )
                if let added = update.addedLocalIdentifier {
                    photoItems = InventoryEdits.upsertPhoto(
                        in: photoItems,
                        item: PhotosInventoryService.item(
                            localIdentifier: added,
                            byteCount: result.compressedByteCount
                        )
                    )
                }
                if let updated = update.updatedLocalIdentifier {
                    photoItems = InventoryEdits.upsertPhoto(
                        in: photoItems,
                        item: PhotosInventoryService.item(
                            localIdentifier: updated,
                            byteCount: result.compressedByteCount
                        )
                    )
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
            compressionSaveProgress = .step("Replaced the original.", fraction: 1)
            compressionSaveMessage = "Replaced the original."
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

    func discardCompressedResult(_ result: CompressionResult) {
        stopPreviewPlayback()
        try? FileManager.default.removeItem(at: result.outputURL)
        refreshCacheSize()
        log.info("discarded compressed result path=\(result.outputURL.lastPathComponent)")
    }
}
