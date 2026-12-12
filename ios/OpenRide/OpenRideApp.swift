import SwiftUI
import UIKit

@MainActor
final class OpenRideAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Initialize AppStore/CBCentralManager immediately so iOS CoreBluetooth state restoration
        // delivers pending background wakeups even when launched without a foreground UI scene.
        let restoredCentralIds = launchOptions?[.bluetoothCentrals] as? [String]
        let launchedForBluetoothRestore = !(restoredCentralIds?.isEmpty ?? true)
        AppStore.shared.handleApplicationLaunch(launchedForBluetoothRestore: launchedForBluetoothRestore)
        return true
    }
}

@main
struct OpenRideApp: App {
    @UIApplicationDelegateAdaptor(OpenRideAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = AppStore.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
                .preferredColorScheme(store.settings.theme.colorScheme)
        }
        .onChange(of: scenePhase) { _, newPhase in
            store.handleScenePhaseChange(newPhase)
        }
    }
}
