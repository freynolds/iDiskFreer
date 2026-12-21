import SwiftUI

struct OverviewView: View {
    @Environment(InventoryStore.self) private var store
    @Binding var selectedTab: AppTab
    @State private var confirmClearCache = false

    var body: some View {
        NavigationStack {
            List {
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
                    photosAnalysisProgress
                    if let error = store.photosError {
                        CopyableErrorView(title: "Photos error", message: error)
                    }
                    Button("Open Photos") {
                        selectedTab = .photos
                    }
                }

                Section("Files") {
                    LabeledContent("Folder", value: store.selectedFolderName ?? "None chosen")
                    LabeledContent("Items", value: "\(store.fileItems.count)")
                    LabeledContent("Known size", value: ByteFormatting.string(for: InventorySummaries.knownByteCount(of: store.fileItems)))
                    Text("iCloud Drive is limited to folders you pick. The app cannot list the whole Drive.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    filesAnalysisProgress
                    if let error = store.filesError {
                        CopyableErrorView(title: "Files error", message: error)
                    }
                    Button("Open Files") {
                        selectedTab = .files
                    }
                }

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

                Section("Top recording devices") {
                    let topDevices = InventorySummaries.topRecordingDevices(of: store.allItems)
                    if store.isReadingPhotoDevices {
                        Text("Reading Photos recording devices… \(store.photoDeviceProgressCompleted) of \(store.photoDeviceProgressTotal).")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if topDevices.isEmpty {
                        Text("Recording devices appear after Photos or Files items include camera make and model. iCloud-only items stay unknown until they are on this iPhone.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(topDevices) { row in
                            HStack {
                                Text(row.name)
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

                Section("This version") {
                    Text("You can preview items, compress videos, and delete the ones you select. Replacing an original with a compressed copy is how that space is freed.")
                        .foregroundStyle(.secondary)
                }

                Section("App cache") {
                    LabeledContent("Size", value: store.cacheSnapshot.formattedSize)
                    LabeledContent("Cached files", value: "\(store.cacheSnapshot.fileCount)")
                    Text("Previewing photos and videos can download data into this cache. Clearing it removes those temporary files. Photos and iCloud Drive originals stay where they are.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Clear cache", role: .destructive) {
                        confirmClearCache = true
                    }
                    .disabled(store.isClearingCache)
                    if let error = store.cacheError {
                        CopyableErrorView(title: "Cache error", message: error)
                    }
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
            .confirmationDialog(
                "Clear the app cache?",
                isPresented: $confirmClearCache,
                titleVisibility: .visible
            ) {
                Button("Clear cache", role: .destructive) {
                    store.clearCache()
                }
            } message: {
                Text("This removes temporary preview files. It does not delete Photos or Files items.")
            }
            .task {
                store.refreshAccessAndStorage()
                if store.photosAccess.canReadLibrary, store.photoItems.isEmpty, !store.isScanningPhotos {
                    await store.scanPhotos()
                }
            }
        }
    }

    @ViewBuilder
    private var photosAnalysisProgress: some View {
        if store.isScanningPhotos {
            if let progress = store.photosScanProgress, progress.total > 0 {
                ProgressView(value: Double(progress.completed), total: Double(progress.total))
                Text("Analyzing Photos… \(progress.completed) of \(progress.total)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView("Analyzing Photos…")
            }
        } else if store.lastPhotosScan != nil {
            Text("Photos analysis finished. \(store.photoItems.count) items.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if store.photosAccess.canReadLibrary {
            Text("Photos analysis has not started.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            Text("Photos analysis needs library access first.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var filesAnalysisProgress: some View {
        if store.isScanningFiles {
            ProgressView()
            if let progress = store.filesScanProgress, progress.completed > 0 {
                Text("Analyzing Files… \(progress.completed) files. Now reading \(progress.currentName).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Text("Analyzing Files…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else if store.selectedFolderName == nil {
            Text("Files analysis has not started. Choose a folder on the Files tab.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if store.lastFilesScan != nil {
            Text("Files analysis finished. \(store.fileItems.count) items.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            Text("Files analysis has not started.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
