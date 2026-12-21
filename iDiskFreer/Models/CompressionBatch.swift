import Foundation

enum CompressionBatch {
    static func videos(in items: [InventoryItem], selectedIDs: Set<String>) -> [InventoryItem] {
        items.filter { selectedIDs.contains($0.id) && $0.isCompressibleVideo }
    }

    static func nextItem(in items: [InventoryItem], after index: Int) -> InventoryItem? {
        let nextIndex = index + 1
        guard items.indices.contains(nextIndex) else { return nil }
        return items[nextIndex]
    }
}
