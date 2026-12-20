import SwiftUI

@main
struct iDiskFreerApp: App {
    @State private var store = InventoryStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
        }
    }
}
