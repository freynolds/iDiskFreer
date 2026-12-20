import SwiftUI

struct OverviewView: View {
    @Environment(InventoryStore.self) private var store

    var body: some View {
        NavigationStack {
            List {
                Section("This iPhone") {
                    if let storage = store.deviceStorage {
                        LabeledContent("Capacity", value: ByteFormatting.string(for: storage.totalBytes))
                        LabeledContent("Available", value: ByteFormatting.string(for: storage.availableBytes))
                        LabeledContent("Used", value: ByteFormatting.string(for: storage.usedBytes))
                    } else {
                        Text("Device storage totals are unavailable.")
                            .foregroundStyle(.secondary)
                    }
                    Text("These numbers are the whole device. iDiskFreer cannot read the iCloud storage quota.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Photos") {
                    LabeledContent("Access", value: store.photosAccess.title)
                    LabeledContent("Items", value: "\(store.photoItems.count)")
                    LabeledContent("Known size", value: ByteFormatting.string(for: InventorySummaries.knownByteCount(of: store.photoItems)))
                    if InventorySummaries.unknownSizeCount(of: store.photoItems) > 0 {
                        LabeledContent(
                            "Unknown size",
                            value: "\(InventorySummaries.unknownSizeCount(of: store.photoItems))"
                        )
                    }
                }

                Section("Chosen files") {
                    LabeledContent("Folder", value: store.selectedFolderName ?? "None chosen")
                    LabeledContent("Items", value: "\(store.fileItems.count)")
                    LabeledContent("Known size", value: ByteFormatting.string(for: InventorySummaries.knownByteCount(of: store.fileItems)))
                    Text("iCloud Drive is limited to folders you pick. The app cannot list the whole Drive.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Where the most space is") {
                    let breakdown = InventorySummaries.breakdown(of: store.allItems)
                    if breakdown.isEmpty {
                        Text("Scan Photos or choose a folder to see size by type.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(breakdown) { row in
                            HStack {
                                Label(row.kind.title, systemImage: row.kind.systemImage)
                                Spacer()
                                VStack(alignment: .trailing) {
                                    Text(ByteFormatting.string(for: row.knownByteCount))
                                    Text("\(row.itemCount) items")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                Section("Largest items") {
                    let largest = InventoryQuery(sort: .largest).apply(to: store.allItems).prefix(12)
                    if largest.isEmpty {
                        Text("No inventory yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(largest)) { item in
                            NavigationLink(value: item) {
                                InventoryRow(item: item)
                            }
                        }
                    }
                }

                if let error = store.filesError {
                    Section {
                        CopyableErrorView(title: "Files error", message: error)
                    }
                }

                Section("This version") {
                    Text("You can preview items and delete the ones you select. Recompressing a large video and replacing the original is a later feature.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("iDiskFreer")
            .navigationDestination(for: InventoryItem.self) { item in
                ItemDetailView(item: item)
            }
            .refreshable {
                store.refreshAccessAndStorage()
            }
            .onAppear {
                store.refreshAccessAndStorage()
            }
            .task {
                store.refreshAccessAndStorage()
                if store.photosAccess.canReadLibrary, store.photoItems.isEmpty, !store.isScanningPhotos {
                    await store.scanPhotos()
                }
            }
        }
    }
}
