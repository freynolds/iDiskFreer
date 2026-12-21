import SwiftUI

@main
struct iDiskFreerApp: App {
    @State private var store = InventoryStore()

    init() {
        CompressionBackgroundService.shared.registerAtLaunch()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
        }
    }
}
