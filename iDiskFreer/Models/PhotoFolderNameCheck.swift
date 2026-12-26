import Foundation

struct PhotoFolderNameCheck: Equatable, Sendable {
    var folderFileCount: Int
    var matchCount: Int
    var missing: [InventoryItem]

    var missingCount: Int { missing.count }

    static func compare(folderItems: [InventoryItem], photoItems: [InventoryItem]) -> PhotoFolderNameCheck {
        var photoNames = Set<String>()
        photoNames.reserveCapacity(photoItems.count)
        for item in photoItems {
            let key = normalizedName(item.name)
            if !key.isEmpty {
                photoNames.insert(key)
            }
        }

        var missing: [InventoryItem] = []
        var matchCount = 0
        for item in folderItems {
            let key = normalizedName(item.name)
            if !key.isEmpty, photoNames.contains(key) {
                matchCount += 1
            } else {
                missing.append(item)
            }
        }
        missing.sort {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return PhotoFolderNameCheck(
            folderFileCount: folderItems.count,
            matchCount: matchCount,
            missing: missing
        )
    }

    static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
