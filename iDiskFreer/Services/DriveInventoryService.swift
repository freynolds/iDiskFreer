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
    private static let resourceKeys: [URLResourceKey] = [
        .isRegularFileKey,
        .isDirectoryKey,
        .isPackageKey,
        .fileSizeKey,
        .totalFileSizeKey,
        .totalFileAllocatedSizeKey,
        .creationDateKey,
        .contentModificationDateKey,
        .contentTypeKey,
        .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey,
        .nameKey,
    ]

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
        try await Task.detached(priority: .userInitiated) {
            try scanSynchronously(folderURL: folderURL, progress: progress)
        }.value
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
            let fileURL = previewURL(folderURL: folderURL, relativePath: relativePath)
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
        fileURL(folderURL: folderURL, relativePath: relativePath)
    }

    static func fileURL(folderURL: URL, relativePath: String) -> URL {
        relativePath.split(separator: "/", omittingEmptySubsequences: false).reduce(folderURL) { partial, component in
            partial.appendingPathComponent(String(component))
        }
    }

    static func relativePath(of fileURL: URL, base: URL) -> String {
        let baseParts = base.standardizedFileURL.pathComponents
        let fileParts = fileURL.standardizedFileURL.pathComponents
        if fileParts.count >= baseParts.count, Array(fileParts.prefix(baseParts.count)) == baseParts {
            return fileParts.dropFirst(baseParts.count).joined(separator: "/")
        }
        return fileURL.lastPathComponent
    }

    private static func scanSynchronously(
        folderURL: URL,
        progress: @escaping @Sendable (DriveScanProgress) -> Void
    ) throws -> [InventoryItem] {
        try Task.checkCancellation()
        AppLog.nonisolatedInfo("scan start url=\(folderURL.absoluteString)")

        let accessed = folderURL.startAccessingSecurityScopedResource()
        AppLog.nonisolatedInfo("scan startAccessing=\(accessed)")
        defer {
            if accessed {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }

        let listed = try listItemURLs(folderURL: folderURL)
        AppLog.nonisolatedInfo("scan listed urls=\(listed.count) folder=\(folderURL.lastPathComponent)")

        var items: [InventoryItem] = []
        var metadataFailures = 0

        for (index, listedURL) in listed.enumerated() {
            try Task.checkCancellation()
            let relativePath = relativePath(of: listedURL, base: folderURL)
            let scopedURL = fileURL(folderURL: folderURL, relativePath: relativePath)
            let childAccessed = scopedURL.startAccessingSecurityScopedResource()
            defer {
                if childAccessed {
                    scopedURL.stopAccessingSecurityScopedResource()
                }
            }

            if index < 3 {
                AppLog.nonisolatedInfo(
                    "scan item[\(index)] name=\(scopedURL.lastPathComponent) childAccess=\(childAccessed) url=\(scopedURL.absoluteString)"
                )
            }

            let metadata = readMetadata(for: scopedURL, fallback: listedURL)
            if metadata.values == nil {
                metadataFailures += 1
            }

            if metadata.values?.isDirectory == true || isDirectoryFallback(scopedURL, listedURL: listedURL, values: metadata.values) {
                continue
            }

            let item = makeItem(
                fileURL: scopedURL,
                relativePath: relativePath,
                values: metadata.values
            )
            items.append(item)
            if items.count.isMultiple(of: 20) {
                progress(DriveScanProgress(completed: items.count, currentName: item.name))
            }

            if metadata.values == nil {
                AppLog.nonisolatedInfo(
                    "scan listed without metadata name=\(item.name) source=\(metadata.source)"
                )
            } else if index < 3 {
                AppLog.nonisolatedInfo(
                    "scan metadata name=\(item.name) source=\(metadata.source) size=\(item.byteCount.map(String.init) ?? "unknown") cloud=\(item.cloudAvailability.rawValue)"
                )
            }
        }

        AppLog.nonisolatedInfo(
            "scan finished files=\(items.count) metadataFailures=\(metadataFailures) folder=\(folderURL.lastPathComponent)"
        )
        progress(DriveScanProgress(completed: items.count, currentName: folderURL.lastPathComponent))
        return items
    }

    private static func listItemURLs(folderURL: URL) throws -> [URL] {
        var urls: [URL] = []
        var coordinatorError: NSError?
        var thrown: Error?
        var coordinated = false

        NSFileCoordinator().coordinate(readingItemAt: folderURL, options: [], error: &coordinatorError) { readableURL in
            coordinated = true
            do {
                urls = try enumerateURLs(at: readableURL, logicalBase: folderURL)
            } catch {
                thrown = error
            }
        }

        if let thrown {
            throw thrown
        }
        if coordinated, coordinatorError == nil {
            return urls
        }

        if let coordinatorError {
            AppLog.nonisolatedError(coordinatorError, context: "scan folder coordinator failed, listing without coordinator")
        }
        return try enumerateURLs(at: folderURL, logicalBase: folderURL)
    }

    private static func enumerateURLs(at folderURL: URL, logicalBase: URL) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: resourceKeys,
            options: [.skipsHiddenFiles]
        ) else {
            AppLog.nonisolatedError("enumerator returned nil for \(folderURL.absoluteString)")
            throw DriveInventoryError.accessDenied
        }

        var urls: [URL] = []
        while let enumeratedURL = enumerator.nextObject() as? URL {
            let relative = relativePath(of: enumeratedURL, base: folderURL)
            urls.append(fileURL(folderURL: logicalBase, relativePath: relative))
        }
        return urls
    }

    private static func readMetadata(for scopedURL: URL, fallback listedURL: URL) -> (values: URLResourceValues?, source: String) {
        if let values = coordinatedPromisedValues(for: scopedURL) {
            return (values, "coordinated-promised")
        }
        if scopedURL != listedURL, let values = coordinatedPromisedValues(for: listedURL) {
            return (values, "coordinated-promised-listed")
        }
        if let values = try? scopedURL.promisedItemResourceValues(forKeys: Set(resourceKeys)) {
            return (values, "promised")
        }
        do {
            let values = try scopedURL.resourceValues(forKeys: Set(resourceKeys))
            return (values, "resourceValues")
        } catch {
            AppLog.nonisolatedError(error, context: "scan resourceValues failed for \(scopedURL.lastPathComponent)")
        }
        if listedURL != scopedURL {
            do {
                let values = try listedURL.resourceValues(forKeys: Set(resourceKeys))
                return (values, "resourceValues-listed")
            } catch {
                AppLog.nonisolatedError(error, context: "scan listed resourceValues failed for \(listedURL.lastPathComponent)")
            }
        }
        return (nil, "none")
    }

    private static func coordinatedPromisedValues(for url: URL) -> URLResourceValues? {
        var values: URLResourceValues?
        var coordinatorError: NSError?
        NSFileCoordinator().coordinate(
            readingItemAt: url,
            options: .immediatelyAvailableMetadataOnly,
            error: &coordinatorError
        ) { readableURL in
            values = try? readableURL.promisedItemResourceValues(forKeys: Set(resourceKeys))
            if values?.fileSize == nil && values?.totalFileSize == nil {
                values = (try? readableURL.resourceValues(forKeys: Set(resourceKeys))) ?? values
            }
        }
        if let coordinatorError {
            AppLog.nonisolatedError(
                coordinatorError,
                context: "scan metadata coordinator failed for \(url.lastPathComponent)"
            )
        }
        return values
    }

    private static func isDirectoryFallback(_ scopedURL: URL, listedURL: URL, values: URLResourceValues?) -> Bool {
        if values?.isDirectory == true { return true }
        if values?.isRegularFile == true || values?.isPackage == true { return false }

        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: scopedURL.path, isDirectory: &isDirectory) {
            return isDirectory.boolValue
        }
        if FileManager.default.fileExists(atPath: listedURL.path, isDirectory: &isDirectory) {
            return isDirectory.boolValue
        }
        return scopedURL.hasDirectoryPath
    }

    private static func makeItem(
        fileURL: URL,
        relativePath: String,
        values: URLResourceValues?
    ) -> InventoryItem {
        let displayName = values?.name ?? fileURL.lastPathComponent
        let kind = FileKindClassifier.kind(for: fileURL, contentType: values?.contentType)
        let availability = cloudAvailability(from: values, fileURL: fileURL)
        return InventoryItem(
            id: "file:\(relativePath)",
            source: .files,
            name: displayName,
            kind: kind,
            byteCount: byteCount(from: values),
            createdAt: values?.creationDate,
            modifiedAt: values?.contentModificationDate,
            duration: nil,
            pixelWidth: nil,
            pixelHeight: nil,
            isFavorite: false,
            cloudAvailability: availability,
            relativePath: relativePath,
            photoLocalIdentifier: nil,
            fileURLString: fileURL.absoluteString,
            recordingDevice: recordingDevice(fileURL: fileURL, kind: kind, cloudAvailability: availability)
        )
    }

    private static func recordingDevice(
        fileURL: URL,
        kind: InventoryKind,
        cloudAvailability: CloudAvailability
    ) -> String? {
        guard cloudAvailability == .local else { return nil }
        guard kind == .imageFile || kind == .videoFile else { return nil }
        return RecordingDeviceService.fromFile(url: fileURL, kind: kind)
    }

    private static func byteCount(from values: URLResourceValues?) -> Int64? {
        guard let values else { return nil }
        if let size = values.fileSize {
            return Int64(size)
        }
        if let size = values.totalFileSize {
            return Int64(size)
        }
        if let allocated = values.totalFileAllocatedSize {
            return Int64(allocated)
        }
        return nil
    }

    private static func cloudAvailability(from values: URLResourceValues?, fileURL: URL) -> CloudAvailability {
        guard let values else {
            return fileURL.path.contains("/Mobile Documents/") ? .unknown : .local
        }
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
