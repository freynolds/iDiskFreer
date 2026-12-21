import AVFoundation
import Foundation
import ImageIO
import Photos

enum RecordingDeviceService {
    static func label(make: String?, model: String?) -> String? {
        let make = cleaned(make)
        let model = cleaned(model)
        switch (make, model) {
        case let (make?, model?):
            if model.localizedCaseInsensitiveContains(make) {
                return model
            }
            return "\(make) \(model)"
        case let (nil, model?):
            return model
        case let (make?, nil):
            return make
        case (nil, nil):
            return nil
        }
    }

    static func fromFile(url: URL, kind: InventoryKind) -> String? {
        switch kind {
        case .imageFile, .photo, .screenshot, .livePhoto, .panorama:
            return fromImageFile(url) ?? fromVideoFile(url)
        case .videoFile, .video, .screenRecording:
            return fromVideoFile(url) ?? fromImageFile(url)
        default:
            return fromImageFile(url) ?? fromVideoFile(url)
        }
    }

    static func fromPhotoAsset(localIdentifier: String) async -> String? {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = fetch.firstObject else { return nil }
        if asset.mediaType == .video {
            return await fromLocalPhotoVideo(asset)
        }
        return await fromLocalPhotoImage(asset)
    }

    private static func fromImageFile(_ url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return nil
        }
        return label(fromImageProperties: properties)
    }

    private static func fromLocalPhotoImage(_ asset: PHAsset) async -> String? {
        await withCheckedContinuation { continuation in
            let resumeOnce = ResumeOnce()
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = false
            options.deliveryMode = .fastFormat
            options.resizeMode = .fast
            options.isSynchronous = false
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
                if (info?[PHImageCancelledKey] as? Bool) == true {
                    resumeOnce.run { continuation.resume(returning: nil) }
                    return
                }
                if info?[PHImageErrorKey] != nil {
                    resumeOnce.run { continuation.resume(returning: nil) }
                    return
                }
                guard let data else {
                    resumeOnce.run { continuation.resume(returning: nil) }
                    return
                }
                resumeOnce.run { continuation.resume(returning: label(fromImageData: data)) }
            }
        }
    }

    private static func fromLocalPhotoVideo(_ asset: PHAsset) async -> String? {
        let avAsset: AVAsset? = await withCheckedContinuation { continuation in
            let resumeOnce = ResumeOnce()
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = false
            options.deliveryMode = .fastFormat
            options.version = .current
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                if (info?[PHImageCancelledKey] as? Bool) == true {
                    resumeOnce.run { continuation.resume(returning: nil) }
                    return
                }
                if let avAsset {
                    resumeOnce.run { continuation.resume(returning: AssetBox(avAsset).asset) }
                } else {
                    resumeOnce.run { continuation.resume(returning: nil) }
                }
            }
        }
        guard let avAsset else { return nil }
        return await fromAVAsset(avAsset)
    }

    private static func fromVideoFile(_ url: URL) -> String? {
        let asset = AVURLAsset(url: url)
        let semaphore = DispatchSemaphore(value: 0)
        let box = DeviceLabelBox()
        Task {
            box.label = await fromAVAsset(asset)
            semaphore.signal()
        }
        semaphore.wait()
        return box.label
    }

    private static func fromAVAsset(_ asset: AVAsset) async -> String? {
        let common = (try? await asset.load(.commonMetadata)) ?? []
        let formats = (try? await asset.load(.availableMetadataFormats)) ?? []
        var items = common
        for format in formats {
            let loaded = (try? await asset.loadMetadata(for: format)) ?? []
            items.append(contentsOf: loaded)
        }
        let make = await stringValue(in: items, matching: ["make", "manufacturer"])
        let model = await stringValue(in: items, matching: ["model"])
        return label(make: make, model: model)
    }

    private static func label(fromImageData data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return nil
        }
        return label(fromImageProperties: properties)
    }

    private static func label(fromImageProperties properties: [String: Any]) -> String? {
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        let make = tiff?[kCGImagePropertyTIFFMake as String] as? String
        let model = tiff?[kCGImagePropertyTIFFModel as String] as? String
        return label(make: make, model: model)
    }

    private static func stringValue(in items: [AVMetadataItem], matching needles: [String]) async -> String? {
        for item in items {
            let identifier = item.identifier?.rawValue.lowercased() ?? ""
            let key = String(describing: item.key).lowercased()
            let haystack = identifier + " " + key
            guard needles.contains(where: { haystack.contains($0) }) else { continue }
            if let value = (try? await item.load(.stringValue))?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private static func cleaned(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

private final class AssetBox: @unchecked Sendable {
    let asset: AVAsset
    init(_ asset: AVAsset) { self.asset = asset }
}

private final class DeviceLabelBox: @unchecked Sendable {
    var label: String?
}
