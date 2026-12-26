import SwiftUI

struct PhotoFolderNameCheckView: View {
    @Environment(InventoryStore.self) private var store

    private var result: PhotoFolderNameCheck {
        PhotoFolderNameCheck.compare(folderItems: store.fileItems, photoItems: store.photoItems)
    }

    var body: some View {
        List {
            Section {
                Text("This compares files that sit directly in the selected folder with the names already in the Photos inventory. Files in subfolders are left out. It uses the names already in the inventories and does not download iCloud originals or scan nested folders again. Letter case is ignored.")
                    .foregroundStyle(.secondary)
                if store.photosAccess == .limited {
                    Text("Limited Photos access only includes the items you selected, so a folder file can look missing when it is in Photos but outside that selection.")
                        .foregroundStyle(.secondary)
                }
            }

            if !store.photosAccess.canReadLibrary {
                Section {
                    CopyableErrorView(
                        title: "Photos names unavailable",
                        message: "Photos access is \(store.photosAccess.title). Allow Photos access, then scan the library before comparing names."
                    )
                }
            } else if store.photoItems.isEmpty, !store.isScanningPhotos {
                Section {
                    CopyableErrorView(
                        title: "Photos inventory is empty",
                        message: "Scan Photos first so the check can use the names already in the library inventory."
                    )
                    Button("Scan Photos") {
                        Task { await store.scanPhotos() }
                    }
                }
            }

            if store.selectedFolderName == nil {
                Section {
                    CopyableErrorView(
                        title: "No folder chosen",
                        message: "Choose a folder in the Files tab before comparing its file names with Photos."
                    )
                }
            } else if store.fileItems.isEmpty, !store.isScanningFiles {
                Section {
                    CopyableErrorView(
                        title: "Folder inventory is empty",
                        message: "Scan the chosen folder first so the check can use the file names already in that inventory. The check then uses only files directly in the selected folder."
                    )
                    Button("Scan folder") {
                        Task { await store.scanSelectedFolder() }
                    }
                    .disabled(store.isScanningFiles)
                }
            }

            if let error = store.photosError {
                Section {
                    CopyableErrorView(title: "Photos error", message: error)
                }
            }
            if let error = store.filesError {
                Section {
                    CopyableErrorView(title: "Files error", message: error)
                }
            }

            if store.isScanningPhotos || store.isScanningFiles {
                Section {
                    ProgressView(scanLabel)
                }
            }

            if canShowResult {
                Section("Result") {
                    LabeledContent("Files in the selected folder", value: "\(result.folderFileCount)")
                    LabeledContent("Matches in Photos", value: "\(result.matchCount)")
                    LabeledContent("Missing from Photos", value: "\(result.missingCount)")
                    if result.missingCount == 0 {
                        Text("Every file directly in the selected folder has a name that is in Photos.")
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Missing from Photos") {
                    if result.missing.isEmpty {
                        Text("No folder file names are missing from Photos.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(result.missing) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                if let path = item.relativePath, path != item.name {
                                    Text(path)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Names in Photos")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var canShowResult: Bool {
        store.photosAccess.canReadLibrary
            && store.selectedFolderName != nil
            && !store.photoItems.isEmpty
            && !store.fileItems.isEmpty
            && !store.isScanningPhotos
            && !store.isScanningFiles
    }

    private var scanLabel: String {
        if store.isScanningPhotos, store.isScanningFiles {
            return "Scanning Photos and the chosen folder…"
        }
        if store.isScanningPhotos {
            return "Scanning Photos…"
        }
        return "Scanning the chosen folder…"
    }
}
