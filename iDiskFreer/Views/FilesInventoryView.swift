import SwiftUI
import UniformTypeIdentifiers

struct FilesInventoryView: View {
    @Environment(InventoryStore.self) private var store
    @State private var isPickingFolder = false
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var confirmDelete = false
    @State private var batchRequest: BatchCompressionRequest?

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            List {
                Section("iCloud Drive access") {
                    Text("iOS does not let a third-party app browse all of iCloud Drive. Choose a folder in Files, including an iCloud Drive folder, and iDiskFreer inventories that folder and its subfolders.")
                    Text("The app cannot see the iCloud storage quota, other apps’ private containers, or files you have not granted.")
                        .foregroundStyle(.secondary)
                    if let name = store.selectedFolderName {
                        LabeledContent("Chosen folder", value: name)
                    }
                    Button(store.selectedFolderName == nil ? "Choose folder" : "Choose a different folder") {
                        store.log.info("Choose folder tapped")
                        isPickingFolder = true
                    }
                    if store.selectedFolderName != nil {
                        NavigationLink("Check names against Photos") {
                            PhotoFolderNameCheckView()
                        }
                        Button("Rescan folder") {
                            Task { await store.scanSelectedFolder() }
                        }
                        .disabled(store.isScanningFiles)
                        Button("Forget folder", role: .destructive) {
                            store.clearFolder()
                            selectedIDs.removeAll()
                            isSelecting = false
                        }
                    }
                }

                if store.selectedFolderName != nil {
                    Section {
                        InventoryFilterBar(
                            query: $store.filesQuery,
                            availableKinds: fileKinds,
                            availableDevices: InventorySummaries.recordingDevices(of: store.fileItems)
                        )
                    }

                    if store.isScanningFiles {
                        Section {
                            ProgressView(progressLabel)
                        }
                    }

                    if let error = store.filesError {
                        Section {
                            CopyableErrorView(title: "Files error", message: error)
                        }
                    }

                    if let error = store.deleteError {
                        Section {
                            CopyableErrorView(title: "Delete failed", message: error)
                        }
                    }

                    Section {
                        LabeledContent("Showing", value: "\(store.filteredFileItems.count) of \(store.fileItems.count)")
                        LabeledContent(
                            "Known size",
                            value: ByteFormatting.string(for: InventorySummaries.knownByteCount(of: store.filteredFileItems))
                        )
                    }

                    Section("Files") {
                        if store.filteredFileItems.isEmpty, !store.isScanningFiles {
                            Text("No files match these filters.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(store.filteredFileItems) { item in
                                fileRow(item)
                            }
                        }
                    }
                } else if let error = store.filesError {
                    Section {
                        CopyableErrorView(title: "Files error", message: error)
                    }
                }

                DebugLogSection(log: store.log)
            }
            .navigationTitle("Files")
            .navigationDestination(for: InventoryItem.self) { item in
                ItemDetailView(item: item)
            }
            .searchable(text: $store.filesQuery.searchText, prompt: "Name or path")
            .toolbar {
                if store.selectedFolderName != nil {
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
                "Delete \(selectedIDs.count) files?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    Task { await deleteSelected() }
                }
            }
            .fileImporter(
                isPresented: $isPickingFolder,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    store.log.info("fileImporter success count=\(urls.count) urls=\(urls.map(\.absoluteString).joined(separator: ", "))")
                    if let url = urls.first {
                        store.rememberFolder(url)
                    } else {
                        store.filesError = "The folder picker returned no folder."
                        store.log.error("fileImporter returned an empty URL list")
                    }
                case .failure(let error):
                    store.filesError = ErrorText.detailed(error, context: "Folder picker failed")
                    store.log.error(error, context: "fileImporter failed")
                }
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
                if store.selectedFolderName != nil, store.fileItems.isEmpty, !store.isScanningFiles {
                    await store.scanSelectedFolder()
                }
            }
        }
    }

    @ViewBuilder
    private func fileRow(_ item: InventoryItem) -> some View {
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
        let items = store.fileItems.filter { selectedIDs.contains($0.id) }
        await store.deleteItems(items)
        if store.deleteError == nil {
            selectedIDs.removeAll()
            isSelecting = false
        }
    }

    private var selectedVideos: [InventoryItem] {
        CompressionBatch.videos(in: store.filteredFileItems, selectedIDs: selectedIDs)
    }

    private func openBatch() {
        let request = CompressionBatch.request(in: store.filteredFileItems, selectedIDs: selectedIDs)
        let skipped = CompressionBatch.skipped(in: store.filteredFileItems, selectedIDs: selectedIDs)
        store.log.info("batch compress tapped source=files selected=\(selectedIDs.count) videos=\(request.items.count) names=\(request.items.map(\.name).joined(separator: ","))")
        for item in skipped {
            store.log.info("batch compress skipped name=\(item.name) kind=\(item.kind.rawValue) source=\(item.source.rawValue)")
        }
        store.isBatchCompressionPresented = true
        batchRequest = request
    }

    private var fileKinds: [InventoryKind] {
        [.videoFile, .imageFile, .document, .archive, .audio, .other]
    }

    private var progressLabel: String {
        guard let progress = store.filesScanProgress else {
            return "Scanning folder…"
        }
        if progress.completed == 0 {
            return "Scanning folder…"
        }
        return "Scanning folder… \(progress.completed) files"
    }
}
