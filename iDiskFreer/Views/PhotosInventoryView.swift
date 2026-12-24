import SwiftUI

struct PhotosInventoryView: View {
    @Environment(InventoryStore.self) private var store
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var confirmDelete = false
    @State private var batchRequest: BatchCompressionRequest?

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
                    ToolbarItem(placement: .topBarLeading) {
                        Button(isSelecting ? "Cancel" : "Select") {
                            isSelecting.toggle()
                            if !isSelecting {
                                selectedIDs.removeAll()
                            }
                        }
                    }
                    if isSelecting {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            Button("Compress") {
                                openBatch()
                            }
                            .disabled(selectedVideos.isEmpty || store.isCompressing)
                            Button("Delete", role: .destructive) {
                                confirmDelete = true
                            }
                            .disabled(selectedIDs.isEmpty || store.isDeleting)
                        }
                    } else {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Rescan") {
                                Task { await store.scanPhotos() }
                            }
                            .disabled(store.isScanningPhotos)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if isSelecting {
                    Text("\(selectedIDs.count) selected")
                        .font(.footnote)
                        .frame(maxWidth: .infinity)
                        .padding(8)
                        .background(.bar)
                }
            }
            .confirmationDialog(
                "Delete \(selectedIDs.count) Photos items?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    Task { await deleteSelected() }
                }
            } message: {
                Text("Photos moves deleted items to Recently Deleted. Space is fully freed after Recently Deleted is emptied.")
            }
            .fullScreenCover(item: $batchRequest, onDismiss: {
                store.log.info("batch compression closed")
                store.isBatchCompressionPresented = false
                store.releaseBatchDownloads()
                store.cancelPrefetch()
            }) { request in
                BatchCompressionView(
                    items: request.items,
                    skippedCount: request.skippedCount
                )
                .environment(store)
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
                    availableKinds: photoKinds,
                    availableDevices: InventorySummaries.recordingDevices(of: store.photoItems)
                )
            }

            if store.isScanningPhotos {
                Section {
                    ProgressView(progressLabel)
                }
            }

            if let error = store.photosError {
                Section {
                    CopyableErrorView(title: "Photos error", message: error)
                }
            }

            if let error = store.deleteError {
                Section {
                    CopyableErrorView(title: "Delete failed", message: error)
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
                        photoRow(item)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func photoRow(_ item: InventoryItem) -> some View {
        if isSelecting {
            Button {
                toggle(item.id)
            } label: {
                InventoryRow(item: item, isSelecting: true, isSelected: selectedIDs.contains(item.id))
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: item) {
                InventoryRow(item: item)
            }
        }
    }

    private func toggle(_ id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func deleteSelected() async {
        let items = store.photoItems.filter { selectedIDs.contains($0.id) }
        await store.deleteItems(items)
        if store.deleteError == nil {
            selectedIDs.removeAll()
            isSelecting = false
        }
    }

    private var selectedVideos: [InventoryItem] {
        CompressionBatch.videos(in: store.filteredPhotoItems, selectedIDs: selectedIDs)
    }

    private func openBatch() {
        let request = CompressionBatch.request(in: store.filteredPhotoItems, selectedIDs: selectedIDs)
        let skipped = CompressionBatch.skipped(in: store.filteredPhotoItems, selectedIDs: selectedIDs)
        store.log.info("batch compress tapped source=photos selected=\(selectedIDs.count) videos=\(request.items.count) names=\(request.items.map(\.name).joined(separator: ","))")
        for item in skipped {
            store.log.info("batch compress skipped name=\(item.name) kind=\(item.kind.rawValue) source=\(item.source.rawValue)")
        }
        store.isBatchCompressionPresented = true
        batchRequest = request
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
            "iDiskFreer needs Photos access to list items by size, type, and date, show a preview, and delete items you confirm."
        case .denied:
            "Photos access is off. Turn it on in Settings to inventory the library."
        case .restricted:
            "Photos access is restricted on this iPhone."
        case .limited, .authorized:
            ""
        }
    }
}
