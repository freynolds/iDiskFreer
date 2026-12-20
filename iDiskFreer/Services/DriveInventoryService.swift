import Foundation
import UniformTypeIdentifiers

struct DriveFolderBookmark: Sendable {
    let displayName: String
    let bookmarkData: Data
}

struct DriveScanProgress: Sendable {
    let completed: Int
    let currentName: String
}

enum DriveInventoryError: LocalizedError {
    case staleBookmark
    case accessDenied
    case notAFolder
    case missingFile

    var errorDescription: String? {
        switch self {
        case .staleBookmark:
            "The saved folder permission expired. Choose the folder again."
        case .accessDenied:
            "iDiskFreer could not keep access to that folder."
        case .notAFolder:
            "Choose a folder, not a single file."
        case .missingFile:
            "That file is no longer in the chosen folder."
        }
    }
}

enum DriveInventoryService {
    static func makeBookmark(for folderURL: URL) throws -> DriveFolderBookmark {
        AppLog.nonisolatedInfo("makeBookmark start url=\(folderURL.absoluteString) path=\(folderURL.path)")
        let accessed = folderURL.startAccessingSecurityScopedResource()
        AppLog.nonisolatedInfo("makeBookmark startAccessing=\(accessed)")
        defer {
            if accessed {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }

        let values = try? folderURL.resourceValues(forKeys: [.isDirectoryKey, .isUbiquitousItemKey, .nameKey])
        AppLog.nonisolatedInfo(
            "makeBookmark values name=\(values?.name ?? "nil") isDirectory=\(String(describing: values?.isDirectory)) ubiquitous=\(String(describing: values?.isUbiquitousItem))"
        )

        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: folderURL.path, isDirectory: &isDirectory)
        AppLog.nonisolatedInfo("makeBookmark fileExists=\(exists) isDirectory=\(isDirectory.boolValue)")

        let directory = values?.isDirectory == true || isDirectory.boolValue || folderURL.hasDirectoryPath
        guard directory else {
            throw DriveInventoryError.notAFolder
        }

        do {
            let data = try folderURL.bookmarkData(
                options: [],
                includingResourceValuesForKeys: [.isDirectoryKey, .nameKey],
                relativeTo: nil
            )
            AppLog.nonisolatedInfo("makeBookmark created bookmark bytes=\(data.count)")
            return DriveFolderBookmark(
                displayName: values?.name ?? folderURL.lastPathComponent,
                bookmarkData: data
            )
        } catch {
            AppLog.nonisolatedError(error, context: "makeBookmark bookmarkData failed")
            throw error
        }
    }

    static func resolve(_ bookmark: DriveFolderBookmark) throws -> URL {
        var isStale = false
        do {
            let url = try URL(
                resolvingBookmarkData: bookmark.bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            AppLog.nonisolatedInfo(
                "resolve bookmark name=\(bookmark.displayName) stale=\(isStale) url=\(url.absoluteString)"
            )
            if isStale {
                throw DriveInventoryError.staleBookmark
            }
            return url
        } catch {
            AppLog.nonisolatedError(error, context: "resolve bookmark failed")
            throw error
        }
    }

    static func scan(
        folderURL: URL,
        progress: @escaping @Sendable (DriveScanProgress) -> Void
    ) async throws -> [InventoryItem] {
        try Task.checkCancellation()
        AppLog.nonisolatedInfo("scan start url=\(folderURL.absoluteString)")

        let accessed = folderURL.startAccessingSecurityScopedResource()
        AppLog.nonisolatedInfo("scan startAccessing=\(accessed)")
        defer {
            if accessed {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }

        do {
            return try enumerate(folderURL: folderURL, progress: progress)
        } catch {
            AppLog.nonisolatedError(error, context: "scan enumerate failed, retrying with NSFileCoordinator")
        }

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[InventoryItem], Error>) in
            var coordinatorError: NSError?
            var resumed = false
            NSFileCoordinator().coordinate(readingItemAt: folderURL, options: [], error: &coordinatorError) { readableURL in
                do {
                    let items = try enumerate(folderURL: readableURL, progress: progress)
                    resumed = true
                    continuation.resume(returning: items)
                } catch {
                    resumed = true
                    continuation.resume(throwing: error)
                }
            }
            if !resumed {
                let error: Error = coordinatorError ?? DriveInventoryError.accessDenied
                AppLog.nonisolatedError(error, context: "scan NSFileCoordinator failed")
                continuation.resume(throwing: error)
            }
        }
    }

    static func deleteFiles(folderURL: URL, relativePaths: [String]) throws {
        let accessed = folderURL.startAccessingSecurityScopedResource()
        AppLog.nonisolatedInfo("delete startAccessing=\(accessed) count=\(relativePaths.count)")
        defer {
            if accessed {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }

        for relativePath in relativePaths {
            let fileURL = folderURL.appending(path: relativePath)
            AppLog.nonisolatedInfo("delete file path=\(fileURL.path)")
            var coordinatorError: NSError?
            var deleteError: Error?
            NSFileCoordinator().coordinate(writingItemAt: fileURL, options: .forDeleting, error: &coordinatorError) { writableURL in
                do {
                    try FileManager.default.removeItem(at: writableURL)
                } catch {
                    deleteError = error
                }
            }
            if let coordinatorError {
                AppLog.nonisolatedError(coordinatorError, context: "delete coordinator failed for \(relativePath)")
                throw coordinatorError
            }
            if let deleteError {
                AppLog.nonisolatedError(deleteError, context: "delete removeItem failed for \(relativePath)")
                throw deleteError
            }
        }
    }

    static func previewURL(folderURL: URL, relativePath: String) -> URL {
        folderURL.appending(path: relativePath)
    }

    private static func enumerate(
        folderURL: URL,
        progress: @escaping @Sendable (DriveScanProgress) -> Void
    ) throws -> [InventoryItem] {
        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isPackageKey,
            .fileSizeKey,
            .totalFileAllocatedSizeKey,
            .creationDateKey,
            .contentModificationDateKey,
            .contentTypeKey,
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
            .nameKey,
        ]

        guard let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            AppLog.nonisolatedError("enumerator returned nil for \(folderURL.absoluteString)")
            throw DriveInventoryError.accessDenied
        }

        var items: [InventoryItem] = []
        var completed = 0
        var skipped = 0

        while let fileURL = enumerator.nextObject() as? URL {
            do {
                let values = try fileURL.resourceValues(forKeys: Set(keys))
                if values.isDirectory == true {
                    continue
                }
                guard values.isRegularFile == true || values.isPackage == true else {
                    skipped += 1
                    AppLog.nonisolatedInfo("scan skip non-file \(fileURL.lastPathComponent)")
                    continue
                }

                let relativePath = relativePath(of: fileURL, base: folderURL)
                let item = InventoryItem(
                    id: "file:\(relativePath)",
                    source: .files,
                    name: values.name ?? fileURL.lastPathComponent,
                    kind: FileKindClassifier.kind(for: fileURL, contentType: values.contentType),
                    byteCount: byteCount(from: values),
                    createdAt: values.creationDate,
                    modifiedAt: values.contentModificationDate,
                    duration: nil,
                    pixelWidth: nil,
                    pixelHeight: nil,
                    isFavorite: false,
                    cloudAvailability: cloudAvailability(from: values),
                    relativePath: relativePath,
                    photoLocalIdentifier: nil,
                    fileURLString: fileURL.absoluteString
                )
                items.append(item)
                completed += 1
                if completed.isMultiple(of: 20) {
                    progress(DriveScanProgress(completed: completed, currentName: item.name))
                }
            } catch {
                skipped += 1
                AppLog.nonisolatedError(error, context: "scan resourceValues failed for \(fileURL.lastPathComponent)")
            }
        }

        AppLog.nonisolatedInfo("scan finished files=\(completed) skipped=\(skipped) folder=\(folderURL.lastPathComponent)")
        progress(DriveScanProgress(completed: completed, currentName: folderURL.lastPathComponent))
        return items
    }

    private static func byteCount(from values: URLResourceValues) -> Int64? {
        if let size = values.fileSize {
            return Int64(size)
        }
        if let allocated = values.totalFileAllocatedSize {
            return Int64(allocated)
        }
        return nil
    }

    private static func cloudAvailability(from values: URLResourceValues) -> CloudAvailability {
        guard values.isUbiquitousItem == true else {
            return .local
        }
        switch values.ubiquitousItemDownloadingStatus {
        case .current, .downloaded:
            return .local
        case .notDownloaded:
            return .cloudOnly
        default:
            return .unknown
        }
    }

    private static func relativePath(of fileURL: URL, base: URL) -> String {
        let basePath = base.standardizedFileURL.path
        let filePath = fileURL.standardizedFileURL.path
        if filePath.hasPrefix(basePath) {
            let trimmed = String(filePath.dropFirst(basePath.count))
            return trimmed.hasPrefix("/") ? String(trimmed.dropFirst()) : trimmed
        }
        return fileURL.lastPathComponent
    }
}

extension AppLog {
    nonisolated static func nonisolatedInfo(_ message: String) {
        Task { @MainActor in
            shared.info(message)
        }
    }

    nonisolated static func nonisolatedError(_ message: String) {
        Task { @MainActor in
            shared.error(message)
        }
    }

    nonisolated static func nonisolatedError(_ error: Error, context: String) {
        Task { @MainActor in
            shared.error(error, context: context)
        }
    }
}
