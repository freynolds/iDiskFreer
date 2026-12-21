import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import iDiskFreer

struct InventoryQueryTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func largestSortPutsUnknownSizesLast() {
        let items = [
            sample(name: "small", bytes: 10),
            sample(name: "unknown", bytes: nil),
            sample(name: "large", bytes: 90),
        ]
        let sorted = InventoryQuery(sort: .largest).apply(to: items, now: now)
        #expect(sorted.map(\.name) == ["large", "small", "unknown"])
    }

    @Test func minimumSizeHidesUnknownWhenThresholdIsSet() {
        let items = [
            sample(name: "tiny", bytes: 1_000),
            sample(name: "big", bytes: 80_000_000),
            sample(name: "unknown", bytes: nil),
        ]
        var query = InventoryQuery()
        query.minimumSize = .fiftyMB
        let filtered = query.apply(to: items, now: now)
        #expect(filtered.map(\.name) == ["big"])
    }

    @Test func kindAndDateFiltersCombine() {
        let recentVideo = sample(
            name: "clip",
            kind: .video,
            bytes: 20,
            createdAt: now.addingTimeInterval(-3 * 24 * 60 * 60)
        )
        let oldVideo = sample(
            name: "old-clip",
            kind: .video,
            bytes: 40,
            createdAt: now.addingTimeInterval(-400 * 24 * 60 * 60)
        )
        let recentPhoto = sample(
            name: "shot",
            kind: .photo,
            bytes: 5,
            createdAt: now.addingTimeInterval(-2 * 24 * 60 * 60)
        )

        var query = InventoryQuery()
        query.kinds = [.video]
        query.dateWindow = .last30Days
        let filtered = query.apply(to: [recentVideo, oldVideo, recentPhoto], now: now)
        #expect(filtered.map(\.name) == ["clip"])
    }

    @Test func searchMatchesNamePathAndKind() {
        let items = [
            sample(name: "Holiday.mov", kind: .video, bytes: 10, path: "Trips/Holiday.mov"),
            sample(name: "Notes.pdf", kind: .document, bytes: 4, path: "Work/Notes.pdf"),
        ]
        var query = InventoryQuery()
        query.searchText = "trips"
        #expect(query.apply(to: items, now: now).map(\.name) == ["Holiday.mov"])

        query.searchText = "documents"
        #expect(query.apply(to: items, now: now).map(\.name) == ["Notes.pdf"])
    }

    @Test func breakdownOrdersKindsByKnownSize() {
        let items = [
            sample(name: "a", kind: .photo, bytes: 10),
            sample(name: "b", kind: .video, bytes: 50),
            sample(name: "c", kind: .video, bytes: 25),
            sample(name: "d", kind: .screenshot, bytes: nil),
        ]
        let breakdown = InventorySummaries.breakdown(of: items)
        #expect(breakdown.map(\.kind) == [.video, .photo, .screenshot])
        #expect(breakdown[0].knownByteCount == 75)
        #expect(breakdown[2].unknownSizeCount == 1)
    }

    private func sample(
        name: String,
        kind: InventoryKind = .photo,
        bytes: Int64?,
        createdAt: Date? = nil,
        path: String? = nil
    ) -> InventoryItem {
        InventoryItem(
            id: name,
            source: path == nil ? .photos : .files,
            name: name,
            kind: kind,
            byteCount: bytes,
            createdAt: createdAt ?? now,
            modifiedAt: createdAt ?? now,
            duration: nil,
            pixelWidth: nil,
            pixelHeight: nil,
            isFavorite: false,
            cloudAvailability: .unknown,
            relativePath: path,
            photoLocalIdentifier: nil,
            fileURLString: nil
        )
    }

    @Test func compressionKeepsSmallerOriginalAndCapsLongSide() {
        let source = CGSize(width: 3840, height: 2160)
        let capped = VideoCompressionService.outputSize(for: source, resolution: .p1080)
        #expect(capped.width == 1920)
        #expect(capped.height == 1080)

        let small = VideoCompressionService.outputSize(for: CGSize(width: 1280, height: 720), resolution: .p1080)
        #expect(small.width == 1280)
        #expect(small.height == 720)
    }

    @Test func automaticAudioKeepsEfficientAACAndCompressesHighBitrate() {
        #expect(
            VideoCompressionService.shouldCompressAudio(formatID: kAudioFormatMPEG4AAC, estimatedBitrate: 128_000) == false
        )
        #expect(
            VideoCompressionService.shouldCompressAudio(formatID: kAudioFormatMPEG4AAC, estimatedBitrate: 256_000) == true
        )
        #expect(
            VideoCompressionService.shouldCompressAudio(formatID: kAudioFormatLinearPCM, estimatedBitrate: 1_411_000) == true
        )
        #expect(
            VideoCompressionService.audioBitrate(for: .automatic, sourceFormat: kAudioFormatMPEG4AAC, sourceBitrate: 128_000) == nil
        )
    }

    @Test func estimatedSavingsUsesBitrateDifferenceAndDuration() {
        let savings = VideoCompressionService.estimatedSavingsBytes(
            originalBitrate: 24_000_000,
            targetBitrate: 8_000_000,
            duration: 60
        )
        #expect(savings == 120_000_000)

        let audio = VideoCompressionService.estimatedSavingsBytes(
            originalBitrate: 256_000,
            targetBitrate: 128_000,
            duration: 60
        )
        #expect(audio == 960_000)

        let none = VideoCompressionService.estimatedSavingsBytes(
            originalBitrate: 128_000,
            targetBitrate: 128_000,
            duration: 60
        )
        #expect(none == 0)
    }

    @Test func fileURLPreservesQuotesColonsAccentsAndTrailingSpaces() {
        let folder = URL(fileURLWithPath: "/tmp/Videos mama", isDirectory: true)
        let names = [
            "Clase 21 \"Compasión\".mkv",
            "Reto de Meditación : 07 de Agosto .mkv",
        ]
        for name in names {
            let url = DriveInventoryService.fileURL(folderURL: folder, relativePath: name)
            #expect(url.lastPathComponent == name)
            #expect(DriveInventoryService.relativePath(of: url, base: folder) == name)
        }
    }
}
