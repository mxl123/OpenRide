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

                SettingsView()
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

extension Color {
    static let rideBlue = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.43, green: 0.76, blue: 1, alpha: 1)
            : UIColor(red: 0.02, green: 0.31, blue: 0.74, alpha: 1)
    })
    static let rideGreen = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.39, green: 0.88, blue: 0.58, alpha: 1)
            : UIColor(red: 0, green: 0.40, blue: 0.22, alpha: 1)
    })
    static let rideDetail = Color.primary.opacity(0.68)
}

struct RideIcon: View {
    let symbol: String
    var color: Color = .rideBlue

    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.medium))
            .foregroundStyle(color)
            .frame(width: 36, height: 36)
            .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct RideSummary: View {
    let symbol: String
    let title: String
    let detail: String
    var color: Color = .rideBlue

    var body: some View {
        HStack(spacing: 12) {
            RideIcon(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(detail).font(.subheadline).foregroundStyle(Color.rideDetail)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
