import SwiftUI

struct PhotosInventoryView: View {
    @Environment(InventoryStore.self) private var store

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Group {
                if store.photosAccess.canReadLibrary {
                    inventoryList
                } else {
                    PhotosAccessView()
                }
            }
            .navigationTitle("Photos")
            .navigationDestination(for: InventoryItem.self) { item in
                ItemDetailView(item: item)
            }
            .searchable(text: $store.photosQuery.searchText, prompt: "Name or type")
            .toolbar {
                if store.photosAccess.canReadLibrary {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Rescan") {
                            Task { await store.scanPhotos() }
                        }
                        .disabled(store.isScanningPhotos)
                    }
                }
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
    private var inventoryList: some View {
        @Bindable var store = store
        List {
            if store.photosAccess == .limited {
                Section {
                    Text("Limited access is on. Only the photos you selected are listed.")
                    Button("Choose more photos") {
                        store.presentLimitedLibraryPicker()
                    }
                }
            }

            Section {
                InventoryFilterBar(
                    query: $store.photosQuery,
                    availableKinds: photoKinds
                )
            }

            if store.isScanningPhotos {
                Section {
                    ProgressView(progressLabel)
                }
            }

            if let error = store.photosError {
                Section {
                    Text(error).foregroundStyle(.red)
                }
            }

            Section {
                LabeledContent("Showing", value: "\(store.filteredPhotoItems.count) of \(store.photoItems.count)")
                LabeledContent(
                    "Known size",
                    value: ByteFormatting.string(for: InventorySummaries.knownByteCount(of: store.filteredPhotoItems))
                )
            }

            Section("Library") {
                if store.filteredPhotoItems.isEmpty, !store.isScanningPhotos {
                    Text("No photos match these filters.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.filteredPhotoItems) { item in
                        NavigationLink(value: item) {
                            InventoryRow(item: item)
                        }
                    }
                }
            }
        }
    }

    private var photoKinds: [InventoryKind] {
        [.video, .screenRecording, .livePhoto, .photo, .screenshot, .panorama]
    }

    private var progressLabel: String {
        guard let progress = store.photosScanProgress, progress.total > 0 else {
            return "Scanning Photos…"
        }
        return "Scanning Photos… \(progress.completed) of \(progress.total)"
    }
}

struct PhotosAccessView: View {
    @Environment(InventoryStore.self) private var store

    var body: some View {
        ContentUnavailableView {
            Label("Photos access", systemImage: "photo.on.rectangle.angled")
        } description: {
            Text(accessMessage)
        } actions: {
            switch store.photosAccess {
            case .notDetermined:
                Button("Allow Photos access") {
                    Task { await store.requestPhotosAccess() }
                }
                .buttonStyle(.borderedProminent)
            case .denied, .restricted:
                Button("Open Settings") {
                    store.openSystemSettings()
                }
                .buttonStyle(.borderedProminent)
            case .limited, .authorized:
                EmptyView()
            }
        }
    }

    private var accessMessage: String {
        switch store.photosAccess {
        case .notDetermined:
            "iDiskFreer needs Photos access to list items by size, type, and date. This version only reads the library."
        case .denied:
            "Photos access is off. Turn it on in Settings to inventory the library."
        case .restricted:
            "Photos access is restricted on this iPhone."
        case .limited, .authorized:
            ""
        }
    }
}
