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

    static func clear() throws {
        AppLog.nonisolatedInfo("cache clear start")
        URLCache.shared.removeAllCachedResponses()

        let fileManager = FileManager.default
        for root in measuredRoots() {
            guard fileManager.fileExists(atPath: root.path) else { continue }
            let children = try fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil,
                options: []
            )
            for child in children {
                try fileManager.removeItem(at: child)
            }
        }
        prepare()
        AppLog.nonisolatedInfo("cache clear finished size=\(snapshot().byteCount)")
    }

    private static func measuredRoots() -> [URL] {
        var roots: [URL] = []
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            roots.append(caches)
        } else {
            roots.append(cacheDirectory)
        }
        roots.append(URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true))
        return roots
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
