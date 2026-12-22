import SwiftUI

enum AppTab: Hashable {
    case overview
    case photos
    case files
}

struct RootView: View {
    @Environment(InventoryStore.self) private var store
    @State private var selectedTab: AppTab = .overview

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("Overview", systemImage: "internaldrive", value: AppTab.overview) {
                OverviewView(selectedTab: $selectedTab)
            }
            Tab("Photos", systemImage: "photo.on.rectangle", value: AppTab.photos) {
                PhotosInventoryView()
            }
            Tab("Files", systemImage: "folder", value: AppTab.files) {
                FilesInventoryView()
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { store.stayOnCompressionScreen && !store.isBatchCompressionPresented },
            set: { _ in }
        )) {
            CompressionStayOnScreenView()
                .environment(store)
        }
        .task {
            store.refreshAccessAndStorage()
            if store.photosAccess.canReadLibrary, store.photoItems.isEmpty, !store.isScanningPhotos {
                await store.scanPhotos()
            }
            if store.selectedFolderName != nil, store.fileItems.isEmpty, !store.isScanningFiles {
                await store.scanSelectedFolder()
            }
        }
    }
}
