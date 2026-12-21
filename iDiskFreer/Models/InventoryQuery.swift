import Foundation

enum InventorySort: String, CaseIterable, Identifiable, Sendable {
    case largest
    case smallest
    case newest
    case oldest
    case name

    var id: String { rawValue }

    var title: String {
        switch self {
        case .largest: "Largest first"
        case .smallest: "Smallest first"
        case .newest: "Newest first"
        case .oldest: "Oldest first"
        case .name: "Name"
        }
    }
}

enum SizeThreshold: Int64, CaseIterable, Identifiable, Sendable {
    case any = 0
    case tenMB = 10_000_000
    case fiftyMB = 50_000_000
    case hundredMB = 100_000_000
    case fiveHundredMB = 500_000_000
    case oneGB = 1_000_000_000

    var id: Int64 { rawValue }

    var title: String {
        switch self {
        case .any: "Any size"
        case .tenMB: "10 MB+"
        case .fiftyMB: "50 MB+"
        case .hundredMB: "100 MB+"
        case .fiveHundredMB: "500 MB+"
        case .oneGB: "1 GB+"
        }
    }
}

enum DateWindow: String, CaseIterable, Identifiable, Sendable {
    case any
    case last30Days
    case lastYear
    case olderThanYear

    var id: String { rawValue }

    var title: String {
        switch self {
        case .any: "Any date"
        case .last30Days: "Last 30 days"
        case .lastYear: "Last year"
        case .olderThanYear: "Older than a year"
        }
    }
}

struct InventoryQuery: Equatable, Sendable {
    var searchText: String = ""
    var kinds: Set<InventoryKind> = []
    var minimumSize: SizeThreshold = .any
    var dateWindow: DateWindow = .any
    var sort: InventorySort = .largest
    var includeUnknownSize: Bool = true
    var recordingDevice: String?

    func apply(to items: [InventoryItem], now: Date = .now) -> [InventoryItem] {
        let filtered = items.filter { item in
            matchesSearch(item)
                && matchesKind(item)
                && matchesSize(item)
                && matchesDate(item, now: now)
                && matchesRecordingDevice(item)
        }
        return sortItems(filtered)
    }

    private func matchesSearch(_ item: InventoryItem) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        if item.name.localizedCaseInsensitiveContains(query) { return true }
        if let path = item.relativePath, path.localizedCaseInsensitiveContains(query) { return true }
        if item.recordingDeviceLabel.localizedCaseInsensitiveContains(query) { return true }
        return item.kind.title.localizedCaseInsensitiveContains(query)
    }

    private func matchesKind(_ item: InventoryItem) -> Bool {
        kinds.isEmpty || kinds.contains(item.kind)
    }

    private func matchesSize(_ item: InventoryItem) -> Bool {
        guard let byteCount = item.byteCount else {
            return includeUnknownSize && minimumSize == .any
        }
        return byteCount >= minimumSize.rawValue
    }

    private func matchesRecordingDevice(_ item: InventoryItem) -> Bool {
        guard let recordingDevice else { return true }
        return item.recordingDeviceLabel == recordingDevice
    }

    private func matchesDate(_ item: InventoryItem, now: Date) -> Bool {
        guard dateWindow != .any else { return true }
        let date = item.sortDate
        let calendar = Calendar.current
        switch dateWindow {
        case .any:
            return true
        case .last30Days:
            guard let start = calendar.date(byAdding: .day, value: -30, to: now) else { return true }
            return date >= start
        case .lastYear:
            guard let start = calendar.date(byAdding: .year, value: -1, to: now) else { return true }
            return date >= start
        case .olderThanYear:
            guard let start = calendar.date(byAdding: .year, value: -1, to: now) else { return true }
            return date < start
        }
    }

    private func sortItems(_ items: [InventoryItem]) -> [InventoryItem] {
        items.sorted { lhs, rhs in
            switch sort {
            case .largest:
                return compareSize(lhs, rhs, largestFirst: true)
            case .smallest:
                return compareSize(lhs, rhs, largestFirst: false)
            case .newest:
                if lhs.sortDate != rhs.sortDate { return lhs.sortDate > rhs.sortDate }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .oldest:
                if lhs.sortDate != rhs.sortDate { return lhs.sortDate < rhs.sortDate }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .name:
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }

    private func compareSize(_ lhs: InventoryItem, _ rhs: InventoryItem, largestFirst: Bool) -> Bool {
        switch (lhs.byteCount, rhs.byteCount) {
        case let (left?, right?):
            if left != right { return largestFirst ? left > right : left < right }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}

struct KindBreakdown: Identifiable, Sendable {
    var id: String { kind.rawValue }
    let kind: InventoryKind
    let itemCount: Int
    let knownByteCount: Int64
    let unknownSizeCount: Int
}

struct RecordingDeviceBreakdown: Identifiable, Sendable {
    var id: String { name }
    let name: String
    let itemCount: Int
    let knownByteCount: Int64
}

enum InventorySummaries {
    static let unknownRecordingDevice = "Unknown device"

    static func recordingDeviceLabel(for item: InventoryItem) -> String {
        item.recordingDeviceLabel
    }

    static func recordingDevices(of items: [InventoryItem]) -> [String] {
        let names = Set(items.map(\.recordingDeviceLabel))
        return names.sorted { lhs, rhs in
            if lhs == unknownRecordingDevice { return false }
            if rhs == unknownRecordingDevice { return true }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
    }

    static func topRecordingDevices(of items: [InventoryItem], limit: Int = 5) -> [RecordingDeviceBreakdown] {
        let known = items.filter { $0.recordingDeviceLabel != unknownRecordingDevice }
        let grouped = Dictionary(grouping: known, by: \.recordingDeviceLabel)
        return grouped.map { name, groupedItems in
            RecordingDeviceBreakdown(
                name: name,
                itemCount: groupedItems.count,
                knownByteCount: knownByteCount(of: groupedItems)
            )
        }
        .sorted { lhs, rhs in
            if lhs.knownByteCount != rhs.knownByteCount {
                return lhs.knownByteCount > rhs.knownByteCount
            }
            if lhs.itemCount != rhs.itemCount {
                return lhs.itemCount > rhs.itemCount
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        .prefix(limit)
        .map { $0 }
    }
    static func knownByteCount(of items: [InventoryItem]) -> Int64 {
        items.reduce(into: Int64(0)) { total, item in
            total += item.byteCount ?? 0
        }
    }

    static func unknownSizeCount(of items: [InventoryItem]) -> Int {
        items.filter { $0.byteCount == nil }.count
    }

    static func breakdown(of items: [InventoryItem]) -> [KindBreakdown] {
        let grouped = Dictionary(grouping: items, by: \.kind)
        return grouped.map { kind, groupedItems in
            KindBreakdown(
                kind: kind,
                itemCount: groupedItems.count,
                knownByteCount: knownByteCount(of: groupedItems),
                unknownSizeCount: unknownSizeCount(of: groupedItems)
            )
        }
        .sorted { lhs, rhs in
            if lhs.knownByteCount != rhs.knownByteCount {
                return lhs.knownByteCount > rhs.knownByteCount
            }
            return lhs.itemCount > rhs.itemCount
        }
    }
}
