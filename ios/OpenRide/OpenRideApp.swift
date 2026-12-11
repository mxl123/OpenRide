import SwiftUI

@main
struct OpenRideApp: App {
    @State private var store = AppStore.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
                .preferredColorScheme(store.settings.theme.colorScheme)
        }
    }
}
