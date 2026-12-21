import SwiftUI

struct RootView: View {
    @Environment(InventoryStore.self) private var store

    var body: some View {
        TabView {
            Tab("Overview", systemImage: "internaldrive") {
                OverviewView()
            }
            Tab("Photos", systemImage: "photo.on.rectangle") {
                PhotosInventoryView()
            }
            Tab("Files", systemImage: "folder") {
                FilesInventoryView()
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { store.stayOnCompressionScreen },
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
