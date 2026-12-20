import Foundation

struct DeviceStorageSnapshot: Sendable {
    let totalBytes: Int64
    let availableBytes: Int64

    var usedBytes: Int64 {
        max(totalBytes - availableBytes, 0)
    }
}

enum DeviceStorageService {
    static func currentSnapshot() -> DeviceStorageSnapshot? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        guard
            let values = try? home.resourceValues(forKeys: [
                .volumeTotalCapacityKey,
                .volumeAvailableCapacityForImportantUsageKey,
            ]),
            let total = values.volumeTotalCapacity
        else {
            return nil
        }

        let available = values.volumeAvailableCapacityForImportantUsage ?? 0
        return DeviceStorageSnapshot(
            totalBytes: Int64(total),
            availableBytes: available
        )
    }
}
