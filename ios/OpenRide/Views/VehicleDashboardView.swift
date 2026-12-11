import OpenRideCore
import SwiftUI
import UniformTypeIdentifiers

struct VehicleDashboardView: View {
    @Environment(AppStore.self) private var store
    let onOpenSettings: () -> Void

    @State private var showScanner = false
    @State private var scannerTargetVehicleId: String?
    @State private var showCloudAccounts = false
    @State private var showKeyImporter = false
    @State private var actionHapticTick = 0

    var body: some View {
        NavigationStack {
            Group {
                if store.demo.active {
                    DemoDashboardContent()
                } else if let vehicle = store.selectedVehicle {
                    ActiveVehicleContent(
                        vehicle: vehicle,
                        actionHapticTick: $actionHapticTick,
                        onPairBluetooth: {
                            scannerTargetVehicleId = vehicle.id
                            showScanner = true
                        },
                        onOpenAccounts: { showCloudAccounts = true }
                    )
                } else {
                    WelcomeEmptyContent(
                        onLoginAccounts: { showCloudAccounts = true },
                        onScanVehicle: {
                            scannerTargetVehicleId = nil
                            showScanner = true
                        },
                        onImportKey: { showKeyImporter = true },
                        onStartDemo: { store.startDemo() }
                    )
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(store.demo.active ? "演示模式" : "OpenRide")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                if !store.demo.active {
                    if !store.vehicles.isEmpty {
                        ToolbarItem(placement: .topBarLeading) {
                            vehicleSwitcherMenu
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        addActionsMenu
                    }
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("退出") {
                            store.endDemo()
                        }
                        .fontWeight(.semibold)
                    }
                }
            }
            .sheet(isPresented: $showScanner) {
                VehicleScannerSheet(targetVehicleId: scannerTargetVehicleId)
            }
            .sheet(isPresented: $showCloudAccounts) {
                NavigationStack {
                    CloudAccountsView(onBindVehicle: { vehicleId in
                        showCloudAccounts = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            scannerTargetVehicleId = vehicleId
                            showScanner = true
                        }
                    })
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { showCloudAccounts = false }
                                .fontWeight(.semibold)
                        }
                    }
                }
            }
            .fileImporter(
                isPresented: $showKeyImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                handleKeyImport(result)
            }
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: actionHapticTick)
        }
    }

    private var vehicleSwitcherMenu: some View {
        Menu {
            Section("我的车辆") {
                ForEach(store.vehicles) { vehicle in
                    Button {
                        store.selectVehicle(vehicle.id)
                    } label: {
                        if vehicle.id == store.settings.selectedVehicleId {
                            Label(vehicle.name, systemImage: "checkmark")
                        } else {
                            Text(vehicle.name)
                        }
                    }
                }
            }
            Divider()
            Button {
                store.startDemo()
            } label: {
                Label("体验演示模式", systemImage: "flask")
            }
        } label: {
            Label("切换车辆", systemImage: "chevron.down.circle.fill")
                .labelStyle(.iconOnly)
                .font(.title3)
        }
    }

    private var addActionsMenu: some View {
        Menu {
            Button {
                showCloudAccounts = true
            } label: {
                Label("登录官方账号同步", systemImage: "person.crop.circle.badge.plus")
            }
            Button {
                scannerTargetVehicleId = nil
                showScanner = true
            } label: {
                Label("扫描附近蓝牙车辆", systemImage: "dot.radiowaves.left.and.right")
            }
            Button {
                showKeyImporter = true
            } label: {
                Label("导入 JSON 钥匙文件", systemImage: "doc.badge.plus")
            }
            Divider()
            Button {
                store.startDemo()
            } label: {
                Label("演示模式", systemImage: "flask")
            }
        } label: {
            Image(systemName: "plus")
                .fontWeight(.semibold)
        }
    }

    private func handleKeyImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let text = try String(contentsOf: url, encoding: .utf8)
                store.importKeyJSON(text)
            } catch {
                store.showToast("无法读取所选钥匙文件")
            }
        case .failure:
            store.showToast("未选择钥匙文件")
        }
    }
}

// MARK: - Welcome State

private struct WelcomeEmptyContent: View {
    let onLoginAccounts: () -> Void
    let onScanVehicle: () -> Void
    let onImportKey: () -> Void
    let onStartDemo: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 16) {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 88, height: 88)
                        Image(systemName: "scooter")
                            .font(.system(size: 40, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .padding(.top, 8)

                    VStack(spacing: 8) {
                        Text("你的车钥匙，随身携带")
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                        Text("支持爱玛出行与雅迪智行账号同步、蓝牙无感控车及 Siri 快捷指令，所有钥匙安全保存在系统钥匙串中。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(spacing: 10) {
                        Button(action: onLoginAccounts) {
                            Label("登录账号同步车辆", systemImage: "person.crop.circle.fill")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)

                        HStack(spacing: 10) {
                            Button(action: onScanVehicle) {
                                Label("扫描车辆", systemImage: "antenna.radiowaves.left.and.right")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)

                            Button(action: onImportKey) {
                                Label("导入钥匙", systemImage: "key.horizontal")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                        }
                    }
                    .padding(.top, 6)
                }
                .padding(24)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                VStack(alignment: .leading, spacing: 14) {
                    FeatureHighlightRow(
                        icon: "bolt.shield.fill",
                        tint: .green,
                        title: "本机钥匙串加密",
                        subtitle: "车辆钥匙与令牌保存在 iOS Keychain，退出账号后仍可离线蓝牙控车。"
                    )
                    Divider().padding(.leading, 44)
                    FeatureHighlightRow(
                        icon: "wave.3.right",
                        tint: .blue,
                        title: "蓝牙感应上电与解锁",
                        subtitle: "靠近车辆自动确认距离并上电或解锁，离开后不会误锁车。"
                    )
                    Divider().padding(.leading, 44)
                    FeatureHighlightRow(
                        icon: "sparkles",
                        tint: .purple,
                        title: "Siri 与快捷指令",
                        subtitle: "支持“嘿 Siri，用 OpenRide 上电”，也可添加到锁屏或操作按钮。"
                    )
                }
                .padding(18)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                Button(action: onStartDemo) {
                    Label("无需实车，体验演示模式", systemImage: "flask")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.borderless)
                .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }
}

private struct FeatureHighlightRow: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Active Vehicle Dashboard

private struct ActiveVehicleContent: View {
    @Environment(AppStore.self) private var store
    let vehicle: SavedVehicle
    @Binding var actionHapticTick: Int
    let onPairBluetooth: () -> Void
    let onOpenAccounts: () -> Void

    private var control: VehicleControlState { store.control }
    private var canControl: Bool {
        control.hasKey && vehicle.peripheralIdentifier != nil && !control.busy
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                heroCard

                if vehicle.peripheralIdentifier == nil {
                    pairingPromptBanner
                } else if !control.hasKey {
                    missingKeyBanner
                }

                controlGridCard

                proximityCard

                navigationLinksCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private var stateAccent: Color {
        if control.powered == true { return .green }
        if control.locked == false { return .blue }
        if control.locked == true { return .indigo }
        return .secondary
    }

    private var stateSymbol: String {
        if control.powered == true { return "bolt.fill" }
        if control.locked == false { return "lock.open.fill" }
        if control.locked == true { return "lock.fill" }
        return "scooter"
    }

    private var stateHeadline: String {
        if control.powered == true { return "已上电" }
        if control.locked == false { return "已解锁" }
        if control.locked == true { return "已锁车" }
        return "状态未读取"
    }

    private var connectionBadgeText: String {
        if control.connected { return "蓝牙已连接" }
        if vehicle.peripheralIdentifier == nil { return "待关联蓝牙" }
        if store.monitor.isScanning { return "感应监测中" }
        if store.settings.monitoringEnabled { return "等待信号" }
        return "蓝牙已就绪"
    }

    private var connectionBadgeColor: Color {
        if control.connected { return .green }
        if vehicle.peripheralIdentifier == nil { return .orange }
        if store.monitor.isScanning { return .blue }
        return .secondary
    }

    private var heroCard: some View {
        VStack(spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(vehicle.name)
                        .font(.title3.bold())
                        .lineLimit(1)
                    if let proto = control.vehicleProtocol ?? vehicle.vehicleProtocol {
                        Text(proto.displayName)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(vehicle.displayAddress)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(connectionBadgeColor)
                        .frame(width: 7, height: 7)
                    Text(connectionBadgeText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(connectionBadgeColor)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(connectionBadgeColor.opacity(0.12), in: Capsule())
            }

            HStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(stateAccent.opacity(0.14))
                        .frame(width: 68, height: 68)
                    Image(systemName: stateSymbol)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(stateAccent)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(stateHeadline)
                        .font(.title2.bold())
                    if control.powered == false {
                        Text("电源已关闭")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if control.powered == true && control.locked == true {
                        Text("防盗已设防")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if let msg = control.statusMessage {
                        Text(msg)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    } else {
                        Text("点击下方按钮控制车辆")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }

            if store.settings.monitoringEnabled {
                Divider()
                SignalStatusBar(
                    signal: store.monitor.signal,
                    proximity: store.monitor.proximity,
                    calibration: store.selectedDistanceConfig.calibration
                )
            }
        }
        .padding(20)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var pairingPromptBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("需要关联蓝牙设备")
                    .font(.subheadline.weight(.semibold))
                Text("iOS 需要扫描并选中附近车辆后才能蓝牙控车。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("去扫描", action: onPairBluetooth)
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
        }
        .padding(14)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var missingKeyBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.fill")
                .font(.title3)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("尚未保存车辆钥匙")
                    .font(.subheadline.weight(.semibold))
                Text("登录官方账号同步，或在钥匙详情中导入 JSON 文件。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("去同步", action: onOpenAccounts)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(14)
        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var controlGridCard: some View {
        let supportsPower = control.vehicleProtocol?.supportsPowerControl ?? true
        let supportsFind = control.vehicleProtocol?.supportsFind ?? true

        return VStack(spacing: 12) {
            if control.busy {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(control.statusMessage ?? "正在连接车辆…")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Button("取消") {
                        store.cancelVehicleOperation()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if let error = control.errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                    Spacer()
                }
                .padding(.horizontal, 4)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                if supportsPower {
                    VehicleActionButton(
                        title: "上电",
                        symbol: "bolt.fill",
                        style: .prominent,
                        tint: .green,
                        disabled: !canControl
                    ) {
                        actionHapticTick += 1
                        store.performControl(.powerOn)
                    }
                }

                VehicleActionButton(
                    title: "解锁",
                    symbol: "lock.open.fill",
                    style: .tinted,
                    tint: .blue,
                    disabled: !canControl
                ) {
                    actionHapticTick += 1
                    store.performControl(.unlock)
                }

                VehicleActionButton(
                    title: "锁车",
                    symbol: "lock.fill",
                    style: .neutral,
                    tint: .indigo,
                    disabled: !canControl
                ) {
                    actionHapticTick += 1
                    store.performControl(.lock)
                }

                if supportsPower {
                    VehicleActionButton(
                        title: "下电",
                        symbol: "power",
                        style: .neutral,
                        tint: .orange,
                        disabled: !canControl
                    ) {
                        actionHapticTick += 1
                        store.performControl(.powerOff)
                    }
                }

                if supportsFind {
                    VehicleActionButton(
                        title: "鸣笛寻车",
                        symbol: "speaker.wave.2.fill",
                        style: .neutral,
                        tint: .teal,
                        disabled: !canControl
                    ) {
                        actionHapticTick += 1
                        store.performControl(.find)
                    }
                }

                VehicleActionButton(
                    title: "读取状态",
                    symbol: "arrow.clockwise",
                    style: .neutral,
                    tint: .primary,
                    disabled: !canControl
                ) {
                    actionHapticTick += 1
                    store.performControl(.refresh)
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var proximityCard: some View {
        @Bindable var bindableStore = store
        return VStack(spacing: 14) {
            Toggle(isOn: $bindableStore.settings.monitoringEnabled) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("蓝牙感应监测")
                            .font(.body)
                        Text("在车辆附近时实时检测信号与距离")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .disabled(vehicle.peripheralIdentifier == nil)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("自动感应模式")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(store.settings.proximityMode.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Picker("自动感应模式", selection: $bindableStore.settings.proximityMode) {
                    ForEach(ProximityMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(!control.hasKey || vehicle.peripheralIdentifier == nil)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var navigationLinksCard: some View {
        VStack(spacing: 0) {
            NavigationLink {
                VehicleFeaturesView(vehicle: vehicle)
            } label: {
                DashboardRowLabel(
                    title: "车辆功能与设置",
                    subtitle: "防盗、灯光、骑行辅助、NFC 与音效",
                    symbol: "slider.horizontal.3",
                    tint: .blue
                )
            }
            .disabled(!control.hasKey)

            Divider().padding(.leading, 56)

            NavigationLink {
                VehicleKeyDetailView(vehicle: vehicle, onScanPair: onPairBluetooth)
            } label: {
                DashboardRowLabel(
                    title: "钥匙与蓝牙配对",
                    subtitle: control.hasKey ? "钥匙已加密保存 · 支持导入导出" : "导入钥匙、离线配对或绑定蓝牙",
                    symbol: "key.horizontal.fill",
                    tint: .indigo
                )
            }

            Divider().padding(.leading, 56)

            Button(action: onOpenAccounts) {
                DashboardRowLabel(
                    title: "官方账号与同步",
                    subtitle: "爱玛出行 · 雅迪智行账号管理",
                    symbol: "person.crop.circle.fill",
                    tint: .teal
                )
            }
            .buttonStyle(.plain)
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

private struct VehicleActionButton: View {
    enum ButtonVisualStyle {
        case prominent
        case tinted
        case neutral
    }

    let title: String
    let symbol: String
    let style: ButtonVisualStyle
    let tint: Color
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 68)
            .foregroundStyle(foregroundColor)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.42 : 1.0)
    }

    private var foregroundColor: Color {
        switch style {
        case .prominent: return .white
        case .tinted: return tint
        case .neutral: return .primary
        }
    }

    private var backgroundColor: Color {
        switch style {
        case .prominent: return tint
        case .tinted: return tint.opacity(0.14)
        case .neutral: return Color(.tertiarySystemGroupedBackground)
        }
    }
}

private struct DashboardRowLabel: View {
    let title: String
    let subtitle: String
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

struct SignalStatusBar: View {
    let signal: Int?
    let proximity: ProximityState
    let calibration: DistanceCalibration?

    private var normalizedProgress: Double {
        guard let signal else { return 0 }
        return min(1, max(0, Double(signal + 100) / 65.0))
    }

    private var distanceLabel: String? {
        guard let signal, let calibration else { return nil }
        let meters = calibration.estimateMeters(rssi: signal)
        if meters > 20 { return "约 >20 米" }
        let halfMeters = max(1, Int((meters * 2).rounded()))
        return "约 \(DistanceCalibration.distanceText(halfMeters: halfMeters))"
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(proximity.label(hasSignal: signal != nil))
                    .font(.subheadline.weight(.medium))
                if let distanceLabel {
                    Text("· \(distanceLabel)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(signal.map { "\($0) dBm" } ?? "无信号")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: normalizedProgress)
                .tint(proximity == .near ? .green : .accentColor)
        }
    }
}

// MARK: - Demo Mode Dashboard

private struct DemoDashboardContent: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 16) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("小金豆 · 模拟车辆")
                                .font(.title3.bold())
                            Text("离线本地模拟，不发送任何蓝牙指令")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Label("安全演示", systemImage: "flask.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.purple)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.purple.opacity(0.12), in: Capsule())
                    }

                    ZStack {
                        Circle()
                            .fill((store.demo.locked ? Color.indigo : Color.green).opacity(0.15))
                            .frame(width: 84, height: 84)
                        Image(systemName: store.demo.locked ? "lock.fill" : "lock.open.fill")
                            .font(.system(size: 36, weight: .semibold))
                            .foregroundStyle(store.demo.locked ? .indigo : .green)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .padding(.vertical, 6)

                    Text(store.demo.locked ? "已锁车" : "已解锁")
                        .font(.title2.bold())

                    Button {
                        store.toggleDemoLock()
                    } label: {
                        Label(store.demo.locked ? "模拟解锁" : "模拟锁车", systemImage: store.demo.locked ? "lock.open.fill" : "lock.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(store.demo.locked ? .blue : .indigo)
                    .controlSize(.large)
                }
                .padding(20)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                VStack(alignment: .leading, spacing: 14) {
                    Toggle(isOn: Binding(
                        get: { store.demo.autoUnlock },
                        set: { store.setDemoAutoUnlock($0) }
                    )) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("感应解锁")
                                Text("模拟接近车辆达到阈值时自动解锁")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "wave.3.right")
                                .foregroundStyle(Color.accentColor)
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("模拟蓝牙信号")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text("\(store.demo.inputRssi) dBm")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        Slider(
                            value: Binding(
                                get: { Double(store.demo.inputRssi) },
                                set: { store.setDemoRssi(Int($0.rounded())) }
                            ),
                            in: -100 ... -35,
                            step: 1
                        )

                        HStack(spacing: 12) {
                            Button {
                                store.setDemoRssi(-95)
                            } label: {
                                Label("走远", systemImage: "figure.walk.departure")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)

                            Button {
                                store.setDemoRssi(-42)
                            } label: {
                                Label("走近", systemImage: "figure.walk.arrival")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }

                    Divider()

                    SignalStatusBar(signal: store.demo.signal, proximity: store.demo.proximity, calibration: nil)
                }
                .padding(18)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }
}
