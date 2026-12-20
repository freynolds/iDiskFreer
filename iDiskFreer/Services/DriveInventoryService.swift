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

    var errorDescription: String? {
        switch self {
        case .staleBookmark:
            "The saved folder permission expired. Choose the folder again."
        case .accessDenied:
            "iDiskFreer could not keep access to that folder."
        case .notAFolder:
            "Choose a folder, not a single file."
        }
    }
}

enum DriveInventoryService {
    static func makeBookmark(for folderURL: URL) throws -> DriveFolderBookmark {
        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folderURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw DriveInventoryError.notAFolder
        }

        let data = try folderURL.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        return DriveFolderBookmark(displayName: folderURL.lastPathComponent, bookmarkData: data)
    }

    static func resolve(_ bookmark: DriveFolderBookmark) throws -> URL {
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: bookmark.bookmarkData,
            options: [.withoutUI],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        if isStale {
            throw DriveInventoryError.staleBookmark
        }
        return url
    }

    static func scan(
        folderURL: URL,
        progress: @escaping @Sendable (DriveScanProgress) -> Void
    ) async throws -> [InventoryItem] {
        try Task.checkCancellation()

        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }
        guard accessed else {
            throw DriveInventoryError.accessDenied
        }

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
            throw DriveInventoryError.accessDenied
        }

        var items: [InventoryItem] = []
        var completed = 0

        while let fileURL = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            let values = try fileURL.resourceValues(forKeys: Set(keys))
            if values.isDirectory == true {
                continue
            }
            guard values.isRegularFile == true || values.isPackage == true else {
                continue
            }

            let byteCount = byteCount(from: values)
            let relativePath = relativePath(of: fileURL, base: folderURL)
            let item = InventoryItem(
                id: "file:\(fileURL.absoluteString)",
                source: .files,
                name: values.name ?? fileURL.lastPathComponent,
                kind: FileKindClassifier.kind(for: fileURL, contentType: values.contentType),
                byteCount: byteCount,
                createdAt: values.creationDate,
                modifiedAt: values.contentModificationDate,
                duration: nil,
                pixelWidth: nil,
                pixelHeight: nil,
                isFavorite: false,
                cloudAvailability: cloudAvailability(from: values),
                relativePath: relativePath,
                photoLocalIdentifier: nil
            )
            items.append(item)
            completed += 1
            if completed.isMultiple(of: 20) {
                progress(DriveScanProgress(completed: completed, currentName: item.name))
            }
        }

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
