import SwiftUI
import UniformTypeIdentifiers

struct FilesInventoryView: View {
    @Environment(InventoryStore.self) private var store
    @State private var isPickingFolder = false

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
                        isPickingFolder = true
                    }
                    if store.selectedFolderName != nil {
                        Button("Rescan folder") {
                            Task { await store.scanSelectedFolder() }
                        }
                        .disabled(store.isScanningFiles)
                        Button("Forget folder", role: .destructive) {
                            store.clearFolder()
                        }
                    }
                }

                if store.selectedFolderName != nil {
                    Section {
                        InventoryFilterBar(
                            query: $store.filesQuery,
                            availableKinds: fileKinds
                        )
                    }

                    if store.isScanningFiles {
                        Section {
                            ProgressView(progressLabel)
                        }
                    }

                    if let error = store.filesError {
                        Section {
                            Text(error).foregroundStyle(.red)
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
                                NavigationLink(value: item) {
                                    InventoryRow(item: item)
                                }
                            }
                        }
                    }
                } else if let error = store.filesError {
                    Section {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Files")
            .navigationDestination(for: InventoryItem.self) { item in
                ItemDetailView(item: item)
            }
            .searchable(text: $store.filesQuery.searchText, prompt: "Name or path")
            .fileImporter(
                isPresented: $isPickingFolder,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        store.rememberFolder(url)
                    }
                case .failure(let error):
                    store.filesError = error.localizedDescription
                }
            }
            .task {
                if store.selectedFolderName != nil, store.fileItems.isEmpty, !store.isScanningFiles {
                    await store.scanSelectedFolder()
                }
            }
        }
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
