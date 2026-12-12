import CoreBluetooth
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
                if let vehicle = store.selectedVehicle {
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
                        onImportKey: { showKeyImporter = true }
                    )
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(Bundle.main.appDisplayName)
            .navigationBarTitleDisplayMode(store.selectedVehicle == nil ? .large : .inline)
            .toolbar {
                if !store.vehicles.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        vehicleSwitcherMenu
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    addActionsMenu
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
                        subtitle: "支持“嘿 Siri，用\(Bundle.main.appDisplayName)上电”，也可添加到锁屏或操作按钮。"
                    )
                }
                .padding(18)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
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
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let vehicle: SavedVehicle
    @Binding var actionHapticTick: Int
    let onPairBluetooth: () -> Void
    let onOpenAccounts: () -> Void

    private var control: VehicleControlState { store.control }
    private var canControl: Bool {
        control.hasKey && vehicle.peripheralIdentifier != nil && !control.busy
    }
    private var supportsPower: Bool { control.vehicleProtocol?.supportsPowerControl ?? true }
    private var supportsFind: Bool { control.vehicleProtocol?.supportsFind ?? true }
    private var stackRows: Bool { typeSize.isAccessibilitySize }
    private var rowLayout: AnyLayout {
        stackRows
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                vehicleHeader

                if vehicle.peripheralIdentifier == nil {
                    setupPrompt("需要关联蓝牙设备", action: "去扫描", perform: onPairBluetooth)
                } else if !control.hasKey {
                    setupPrompt("尚未保存车辆钥匙", action: "去同步", perform: onOpenAccounts)
                }

                // Refresh the highlights only when a reading expires, without polling the vehicle.
                TimelineView(.explicit([Date.now] + [control.powerStatus?.expiresAt, control.lockStatus?.expiresAt]
                    .compactMap { $0 }.filter { $0 > .now }.sorted())) { _ in
                    controls(at: .now)
                }

                proximityCard
                navigationLinksCard
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
        }
    }

    private var connection: (text: String, color: Color) {
        if vehicle.peripheralIdentifier == nil { return ("待关联蓝牙", .orange) }
        switch store.bluetoothState {
        case .poweredOff: return ("蓝牙已关闭", .orange)
        case .unauthorized: return ("蓝牙未授权", .orange)
        case .unsupported: return ("蓝牙不可用", .orange)
        case .poweredOn: break
        default: return ("蓝牙准备中", .secondary)
        }
        if control.connected { return ("蓝牙已连接", .green) }
        if store.monitor.isScanning { return ("感应监测中", .rideBlue) }
        return ("蓝牙未连接", .secondary)
    }

    private var vehicleHeader: some View {
        HStack(spacing: 14) {
            if !stackRows {
                Image(systemName: "scooter")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(Color.rideBlue)
                    .frame(width: 58, height: 58)
                    .background(Color.rideBlue.opacity(0.10), in: Circle())
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(vehicle.name)
                    .font(.title.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    Circle().fill(connection.color).frame(width: 8, height: 8)
                    Text(connection.text)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.rideDetail)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 5)
        .padding(.bottom, 4)
    }

    private func setupPrompt(_ title: String, action: String, perform: @escaping () -> Void) -> some View {
        rowLayout {
            Label(title, systemImage: "exclamationmark.circle.fill")
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .symbolRenderingMode(.hierarchical)
            Button(action, action: perform)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
    }

    private func controls(at now: Date) -> some View {
        VStack(spacing: 10) {
            statusSummary(at: now)
                .padding(.bottom, 4)
            if supportsPower {
                rowLayout {
                    actionButton(.powerOn, reading: control.powerStatus, at: now)
                    actionButton(.powerOff, reading: control.powerStatus, at: now)
                }
            }
            rowLayout {
                actionButton(.unlock, reading: control.lockStatus, at: now)
                actionButton(.lock, reading: control.lockStatus, at: now)
            }
            rowLayout {
                if supportsFind {
                    secondaryButton(.find)
                    if !stackRows { Divider().frame(height: 20) }
                }
                secondaryButton(.refresh)
            }
            if control.busy {
                Divider()
                rowLayout {
                    if control.activeAction == nil { ProgressView() }
                    Text(control.statusMessage ?? "正在连接车辆…")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("取消", role: .cancel) { store.cancelVehicleOperation() }
                        .frame(minHeight: 44)
                }
            } else if let error = control.errorMessage {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let message = control.statusMessage {
                Text("上次操作 · \(message)")
                    .font(.footnote)
                    .foregroundStyle(Color.rideDetail)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 6)
        .dashboardCard()
    }

    @ViewBuilder
    private func statusSummary(at now: Date) -> some View {
        let power = supportsPower ? control.powerStatus : nil
        let lock = control.lockStatus
        let powerTitle = power.map { $0.value ? "已上电" : "已下电" } ?? "电源未知"
        let lockTitle = lock.map { $0.value ? "已锁车" : "已解锁" } ?? "车锁未知"

        if power == nil && lock == nil {
            Label("状态未读取", systemImage: "questionmark.circle")
                .font(.headline)
                .foregroundStyle(Color.rideDetail)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let lock, !supportsPower || lock.updatedAt == power?.updatedAt {
            statusLine(supportsPower ? "\(powerTitle) · \(lockTitle)" : lockTitle, reading: lock, at: now)
        } else {
            VStack(spacing: 6) {
                statusLine(powerTitle, reading: power, at: now)
                statusLine(lockTitle, reading: lock, at: now)
            }
        }
    }

    private func statusLine(_ title: String, reading: VehicleStatusReading?, at now: Date) -> some View {
        let current = reading?.isCurrent(at: now) == true
        let heading = Text(title)
            .font(.title3.bold())
            .foregroundStyle(current ? Color.primary : Color.rideDetail)
        let timestamp = Text(updateDescription(reading, at: now))
            .font(.footnote.monospacedDigit())
            .foregroundStyle(Color.rideDetail)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                heading.fixedSize()
                Spacer(minLength: 0)
                timestamp.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                heading
                timestamp
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func updateDescription(_ reading: VehicleStatusReading?, at now: Date) -> String {
        guard let reading else { return "未读取" }
        let today = Calendar.current.isDate(reading.updatedAt, inSameDayAs: now)
        let time = reading.updatedAt.formatted(date: today ? .omitted : .abbreviated, time: .shortened)
        return reading.isCurrent(at: now) ? "\(time) 更新" : "\(time) · 已过期"
    }

    private func actionButton(_ action: VehicleControlAction, reading: VehicleStatusReading?, at now: Date) -> some View {
        let matches = reading?.value == (action == .powerOn || action == .lock)
        let selected = matches && reading?.isCurrent(at: now) == true
        let busy = control.activeAction == action
        let tint: Color = action == .powerOn ? .rideGreen : .rideBlue
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return Button {
            perform(action)
        } label: {
            VStack(spacing: 6) {
                actionIcon(action)
                    .font(.title3.weight(.semibold))
                Text(action.rawValue)
                    .font(.body.weight(.semibold))
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 70)
            .foregroundStyle(selected ? tint : Color.primary)
            .background(selected ? tint.opacity(0.11) : Color(.tertiarySystemGroupedBackground), in: shape)
            .overlay {
                if selected { shape.strokeBorder(tint.opacity(0.55), lineWidth: 1.5) }
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(tint)
                        .padding(9)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(DashboardButtonStyle(busy: busy))
        .disabled(!canControl)
        .accessibilityLabel(action.rawValue)
        .accessibilityValue(busy ? "正在执行" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: selected)
    }

    private func secondaryButton(_ action: VehicleControlAction) -> some View {
        Button {
            perform(action)
        } label: {
            HStack(spacing: 6) {
                actionIcon(action)
                Text(action.rawValue)
            }
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(DashboardButtonStyle(busy: control.activeAction == action))
        .foregroundStyle(Color.rideBlue)
        .disabled(!canControl)
        .accessibilityLabel(action.rawValue)
        .accessibilityValue(control.activeAction == action ? "正在执行" : "")
    }

    @ViewBuilder
    private func actionIcon(_ action: VehicleControlAction) -> some View {
        if control.activeAction == action {
            ProgressView().tint(Color.rideBlue)
        } else {
            Image(systemName: AppStore.symbol(for: action))
        }
    }

    private func perform(_ action: VehicleControlAction) {
        actionHapticTick += 1
        store.performControl(action)
    }

    private var distanceLabel: String {
        guard store.settings.monitoringEnabled else { return "监测已关闭" }
        guard let signal = store.monitor.signal, store.monitor.isScanning else { return "等待车辆信号" }
        guard let calibration = store.selectedDistanceConfig.calibration else {
            return store.monitor.proximity.label(hasSignal: true) + " · 未校准"
        }
        let meters = calibration.estimateMeters(rssi: signal)
        if meters > 20 { return "距离超过 20 米" }
        let steps = max(1, Int((meters * 2).rounded()))
        return "约 \(DistanceCalibration.distanceText(halfMeters: steps))"
    }

    private var proximityCard: some View {
        @Bindable var bindableStore = store
        return VStack(spacing: 0) {
            Toggle(isOn: $bindableStore.settings.monitoringEnabled) {
                HStack(spacing: 12) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .foregroundStyle(Color.rideBlue)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("蓝牙感应").font(.body.weight(.medium))
                        Text(distanceLabel)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(Color.rideDetail)
                    }
                }
            }
            .disabled(vehicle.peripheralIdentifier == nil)
            .padding(.vertical, 10)
            Divider().padding(.leading, 36)
            rowLayout {
                Text("自动感应模式")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityHidden(true)
                Picker("自动感应模式", selection: $bindableStore.settings.proximityMode) {
                    ForEach(ProximityMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(Color.rideBlue)
                .disabled(!control.hasKey || vehicle.peripheralIdentifier == nil)
                .frame(minHeight: 44)
            }
            .padding(.leading, stackRows ? 0 : 36)
            .padding(.vertical, stackRows ? 10 : 2)
        }
        .padding(.horizontal, 16)
        .dashboardCard()
    }

    private var navigationLinksCard: some View {
        VStack(spacing: 0) {
            NavigationLink {
                VehicleFeaturesView(vehicle: vehicle)
            } label: {
                dashboardRow("车辆功能与设置", symbol: "slider.horizontal.3")
            }
            .disabled(!control.hasKey)

            Divider().padding(.leading, 52)
            NavigationLink {
                VehicleKeyDetailView(vehicle: vehicle, onScanPair: onPairBluetooth)
            } label: {
                dashboardRow("钥匙与蓝牙配对", symbol: "key.horizontal.fill")
            }

            Divider().padding(.leading, 52)
            Button(action: onOpenAccounts) {
                dashboardRow("官方账号与同步", symbol: "person.crop.circle.fill")
            }
        }
        .buttonStyle(.plain)
        .dashboardCard()
    }

    private func dashboardRow(_ title: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .frame(width: 24)
                .foregroundStyle(Color.rideBlue)
                .accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 48)
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
    }
}

private struct DashboardButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    let busy: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.65 : (enabled || busy ? 1 : 0.5))
    }
}

private extension View {
    func dashboardCard() -> some View {
        background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
