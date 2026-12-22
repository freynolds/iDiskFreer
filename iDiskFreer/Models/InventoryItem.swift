import Foundation
import UniformTypeIdentifiers

enum InventorySource: String, CaseIterable, Identifiable, Sendable {
    case photos
    case files

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photos: "Photos"
        case .files: "Files"
        }
    }
}

enum InventoryKind: String, CaseIterable, Identifiable, Sendable {
    case photo
    case video
    case screenshot
    case livePhoto
    case screenRecording
    case panorama
    case imageFile
    case videoFile
    case audio
    case document
    case archive
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photo: "Photos"
        case .video: "Videos"
        case .screenshot: "Screenshots"
        case .livePhoto: "Live Photos"
        case .screenRecording: "Screen recordings"
        case .panorama: "Panoramas"
        case .imageFile: "Image files"
        case .videoFile: "Video files"
        case .audio: "Audio"
        case .document: "Documents"
        case .archive: "Archives"
        case .other: "Other"
        }
    }

    var systemImage: String {
        switch self {
        case .photo, .imageFile: "photo"
        case .video, .videoFile: "video"
        case .screenshot: "camera.viewfinder"
        case .livePhoto: "livephoto"
        case .screenRecording: "record.circle"
        case .panorama: "pano"
        case .audio: "waveform"
        case .document: "doc"
        case .archive: "archivebox"
        case .other: "doc.fill"
        }
    }

    var isPhotoLibraryKind: Bool {
        switch self {
        case .photo, .video, .screenshot, .livePhoto, .screenRecording, .panorama:
            true
        default:
            false
        }
    }
}

enum CloudAvailability: String, Sendable {
    case local
    case cloudOnly
    case unknown

    var title: String {
        switch self {
        case .local: "On this iPhone"
        case .cloudOnly: "In iCloud only"
        case .unknown: "Unknown"
        }
    }
}

struct InventoryItem: Identifiable, Hashable, Sendable {
    let id: String
    let source: InventorySource
    let name: String
    let kind: InventoryKind
    let byteCount: Int64?
    let createdAt: Date?
    let modifiedAt: Date?
    let duration: TimeInterval?
    let pixelWidth: Int?
    let pixelHeight: Int?
    let isFavorite: Bool
    let cloudAvailability: CloudAvailability
    let relativePath: String?
    let photoLocalIdentifier: String?
    let fileURLString: String?
    let recordingDevice: String?

    var sortDate: Date {
        modifiedAt ?? createdAt ?? .distantPast
    }

    var formattedSize: String {
        ByteFormatting.string(for: byteCount)
    }

    var isCompressibleVideo: Bool {
        if kind == .video || kind == .videoFile || kind == .screenRecording {
            return true
        }
        // A folder scan can leave an MKV or similar file as Other when the
        // system type does not say it is a movie. The name still identifies it.
        return source == .files && FileKindClassifier.isVideoFileName(name)
    }

    var dimensionsLabel: String? {
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else {
            return nil
        }
        return "\(pixelWidth) × \(pixelHeight)"
    }

    var recordingDeviceLabel: String {
        let trimmed = recordingDevice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? InventorySummaries.unknownRecordingDevice : trimmed
    }

    func replacing(byteCount: Int64) -> InventoryItem {
        InventoryItem(
            id: id,
            source: source,
            name: name,
            kind: kind,
            byteCount: byteCount,
            createdAt: createdAt,
            modifiedAt: modifiedAt,
            duration: duration,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            isFavorite: isFavorite,
            cloudAvailability: cloudAvailability,
            relativePath: relativePath,
            photoLocalIdentifier: photoLocalIdentifier,
            fileURLString: fileURLString,
            recordingDevice: recordingDevice
        )
    }
}

enum InventoryEdits {
    static func upsertPhoto(in items: [InventoryItem], item: InventoryItem) -> [InventoryItem] {
        guard let identifier = item.photoLocalIdentifier else { return items }
        var updated = items
        if let index = updated.firstIndex(where: { $0.photoLocalIdentifier == identifier }) {
            updated[index] = item
        } else {
            updated.insert(item, at: 0)
        }
        return updated
    }

    static func removePhotos(from items: [InventoryItem], localIdentifiers: [String]) -> [InventoryItem] {
        let removed = Set(localIdentifiers)
        guard !removed.isEmpty else { return items }
        return items.filter { item in
            guard let identifier = item.photoLocalIdentifier else { return true }
            return !removed.contains(identifier)
        }
    }

    static func upsertFile(in items: [InventoryItem], item: InventoryItem) -> [InventoryItem] {
        guard let path = item.relativePath else { return items }
        var updated = items
        if let index = updated.firstIndex(where: { $0.relativePath == path }) {
            updated[index] = item
        } else {
            updated.insert(item, at: 0)
        }
        return updated
    }
}

enum ByteFormatting {
    static func string(for byteCount: Int64?) -> String {
        guard let byteCount else { return "Size unknown" }
        return ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }
}

enum FileKindClassifier {
    /// Extensions whose system type is missing or is a dynamic type that does
    /// not conform to movie. MKV is the common case on this device.
    private static let videoExtensions: Set<String> = [
        "mkv", "vob", "divx", "m1v", "hevc", "h264", "asf",
    ]

    static func isVideoFileName(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        if videoExtensions.contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }

    static func kind(for url: URL, contentType: UTType?) -> InventoryKind {
        if isVideoFileName(url.lastPathComponent) {
            return .videoFile
        }
        let type = contentType ?? UTType(filenameExtension: url.pathExtension)
        guard let type else { return .other }

        if type.conforms(to: .image) { return .imageFile }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .videoFile }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .archive) || type.conforms(to: .zip) { return .archive }
        if type.conforms(to: .pdf)
            || type.conforms(to: .text)
            || type.conforms(to: .spreadsheet)
            || type.conforms(to: .presentation)
            || type.conforms(to: .rtf) {
            return .document
        }
        return .other
    }
}
