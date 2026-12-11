import SwiftUI

struct ContentView: View {
    @Environment(AppStore.self) private var store
    @State private var selectedTab: Tab = .vehicles

    enum Tab: Hashable {
        case vehicles
        case activity
        case settings
    }

    var body: some View {
        ZStack(alignment: .top) {
            TabView(selection: $selectedTab) {
                VehicleDashboardView(onOpenSettings: { selectedTab = .settings })
                    .tabItem {
                        Label("车辆", systemImage: "scooter")
                    }
                    .tag(Tab.vehicles)

                ActivityView()
                    .tabItem {
                        Label("活动", systemImage: "clock.arrow.circlepath")
                    }
                    .tag(Tab.activity)

                SettingsView(onStartDemo: {
                    store.startDemo()
                    selectedTab = .vehicles
                })
                .tabItem {
                    Label("设置", systemImage: "gearshape")
                }
                .tag(Tab.settings)
            }

            if let toast = store.toastMessage {
                Text(toast)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                    .padding(.top, 12)
                    .padding(.horizontal, 20)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .animation(.spring(duration: 0.3), value: store.toastMessage)
    }
}
