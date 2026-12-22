import Foundation

struct BatchCompressionRequest: Identifiable {
    let id = UUID()
    let items: [InventoryItem]
    let skippedCount: Int
}

enum CompressionBatch {
    static func videos(in items: [InventoryItem], selectedIDs: Set<String>) -> [InventoryItem] {
        items.filter { selectedIDs.contains($0.id) && $0.isCompressibleVideo }
    }

    static func skipped(in items: [InventoryItem], selectedIDs: Set<String>) -> [InventoryItem] {
        items.filter { selectedIDs.contains($0.id) && !$0.isCompressibleVideo }
    }

    static func request(in items: [InventoryItem], selectedIDs: Set<String>) -> BatchCompressionRequest {
        let videos = videos(in: items, selectedIDs: selectedIDs)
        let skipped = skipped(in: items, selectedIDs: selectedIDs)
        return BatchCompressionRequest(items: videos, skippedCount: skipped.count)
    }

    static func nextItem(in items: [InventoryItem], after index: Int) -> InventoryItem? {
        let nextIndex = index + 1
        guard items.indices.contains(nextIndex) else { return nil }
        return items[nextIndex]
    }
}
