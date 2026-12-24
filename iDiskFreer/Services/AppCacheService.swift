import Foundation
import UIKit

struct AppCacheSnapshot: Sendable {
    let byteCount: Int64
    let fileCount: Int

    var formattedSize: String {
        ByteFormatting.string(for: byteCount)
    }
}

enum AppCacheService {
    static let folderName = "iDiskFreer"

    static var cacheDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return caches.appendingPathComponent(folderName, isDirectory: true)
    }

    static func prepare() {
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    static func snapshot() -> AppCacheSnapshot {
        prepare()
        var bytes: Int64 = 0
        var files = 0
        for root in measuredRoots() {
            let measured = measure(root)
            bytes += measured.byteCount
            files += measured.fileCount
        }
        return AppCacheSnapshot(byteCount: bytes, fileCount: files)
    }

    static func storePreviewImage(_ image: UIImage, key: String) {
        prepare()
        let safeKey = key
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let url = cacheDirectory
            .appendingPathComponent("previews", isDirectory: true)
            .appendingPathComponent("\(safeKey).jpg")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = image.jpegData(compressionQuality: 0.6) else { return }
        try? data.write(to: url, options: .atomic)
        AppLog.nonisolatedInfo("cache stored preview key=\(safeKey) bytes=\(data.count)")
    }

    static func clear() throws -> AppCacheSnapshot {
        AppLog.nonisolatedInfo("cache clear start")
        URLCache.shared.removeAllCachedResponses()

        let fileManager = FileManager.default
        var blocking: Error?
        for root in measuredRoots() {
            guard fileManager.fileExists(atPath: root.path) else { continue }
            let children: [URL]
            do {
                children = try fileManager.contentsOfDirectory(
                    at: root,
                    includingPropertiesForKeys: nil,
                    options: []
                )
            } catch {
                if isMissingFile(error) { continue }
                AppLog.nonisolatedError(error, context: "cache clear could not list \(root.lastPathComponent)")
                if blocking == nil { blocking = error }
                continue
            }
            for child in children {
                if isSystemCacheDatabase(child) {
                    AppLog.nonisolatedInfo("cache clear left system cache database name=\(child.lastPathComponent)")
                    continue
                }
                do {
                    try removeCacheItem(at: child, fileManager: fileManager)
                } catch {
                    AppLog.nonisolatedError(error, context: "cache clear could not remove \(child.lastPathComponent)")
                    if isOwnCache(child), blocking == nil {
                        blocking = error
                    }
                }
            }
        }
        prepare()
        let cleared = snapshot()
        if let blocking {
            throw blocking
        }
        AppLog.nonisolatedInfo("cache clear finished size=\(cleared.byteCount)")
        return cleared
    }

    static func removeCacheItem(at url: URL, fileManager: FileManager = .default) throws {
        do {
            try fileManager.removeItem(at: url)
        } catch {
            if isMissingFile(error) {
                AppLog.nonisolatedInfo("cache item already gone name=\(url.lastPathComponent)")
                return
            }
            throw error
        }
    }

    static func isMissingFile(_ error: Error) -> Bool {
        isMissingFile(error, depth: 0)
    }

    private static func isMissingFile(_ error: Error, depth: Int) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == NSFileNoSuchFileError || nsError.code == NSFileReadNoSuchFileError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(POSIXError.ENOENT.rawValue) {
            return true
        }
        guard depth < 4, let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error else {
            return false
        }
        return isMissingFile(underlying, depth: depth + 1)
    }

    static func isSystemCacheDatabase(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name == "Cache.db" || name.hasPrefix("Cache.db-")
    }

    static func contains(_ url: URL) -> Bool {
        isOwnCache(url)
    }

    private static func isOwnCache(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(cacheDirectory.standardizedFileURL.path)
    }

    private static func measuredRoots() -> [URL] {
        // Only the app's own folder. The system URL cache database and the
        // process temp directory can be open, and deleting them can close the app.
        [cacheDirectory]
    }

    private static func measure(_ root: URL) -> AppCacheSnapshot {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return AppCacheSnapshot(byteCount: 0, fileCount: 0)
        }

        var bytes: Int64 = 0
        var files = 0
        while let url = enumerator.nextObject() as? URL {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey])
            guard values?.isRegularFile == true else { continue }
            files += 1
            if let size = values?.totalFileAllocatedSize ?? values?.fileSize {
                bytes += Int64(size)
            }
        }
        return AppCacheSnapshot(byteCount: bytes, fileCount: files)
    }
}
