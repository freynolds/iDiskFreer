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

    private var photosScanTask: Task<Void, Never>?
    private var filesScanTask: Task<Void, Never>?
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
    }

    func refreshAccessAndStorage() {
        photosAccess = PhotosInventoryService.currentAccess()
        deviceStorage = DeviceStorageService.currentSnapshot()
    }

    func requestPhotosAccess() async {
        photosAccess = await PhotosInventoryService.requestAccess()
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

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let items = try await PhotosInventoryService.scan { progress in
                    Task { @MainActor in
                        self.photosScanProgress = progress
                    }
                }
                self.photoItems = items
                self.lastPhotosScan = .now
            } catch is CancellationError {
                // A newer scan replaced this one.
            } catch {
                self.photosError = error.localizedDescription
            }
            self.isScanningPhotos = false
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
        do {
            let bookmark = try DriveInventoryService.makeBookmark(for: url)
            UserDefaults.standard.set(bookmark.bookmarkData, forKey: bookmarkDefaultsKey)
            UserDefaults.standard.set(bookmark.displayName, forKey: folderNameDefaultsKey)
            selectedFolderName = bookmark.displayName
            filesError = nil
            Task { await scanSelectedFolder() }
        } catch {
            filesError = error.localizedDescription
        }
    }

    func scanSelectedFolder() async {
        guard let data = UserDefaults.standard.data(forKey: bookmarkDefaultsKey) else {
            filesError = "Choose a folder first."
            return
        }

        filesScanTask?.cancel()
        isScanningFiles = true
        filesError = nil
        filesScanProgress = DriveScanProgress(completed: 0, currentName: selectedFolderName ?? "Folder")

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
            } catch is CancellationError {
                // A newer scan replaced this one.
            } catch {
                self.filesError = error.localizedDescription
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
    }
}
