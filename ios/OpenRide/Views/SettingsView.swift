import OpenRideCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppStore.self) private var store

    @State private var showCalibrationSheet = false

    private var distConfig: VehicleDistanceConfig {
        store.selectedDistanceConfig
    }

    var body: some View {
        NavigationStack {
            Form {
                proximityDistanceSection
                autoControlSection
                shortcutsSection
                appearanceSection
                aboutSection
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .sheet(isPresented: $showCalibrationSheet) {
                CalibrationSheet()
            }
        }
    }

    private var proximityDistanceSection: some View {
        Section {
            if let cal = distConfig.calibration {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("触发距离")
                        Spacer()
                        Text(DistanceCalibration.distanceText(halfMeters: distConfig.distanceHalfMeters))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(
                        value: Binding(
                            get: { Double(distConfig.distanceHalfMeters) },
                            set: { newValue in
                                store.updateDistanceConfig { $0.distanceHalfMeters = Int(newValue.rounded()) }
                            }
                        ),
                        in: 1...10,
                        step: 1
                    )
                    Text("当前触发阈值：\(cal.threshold(halfMeters: distConfig.distanceHalfMeters)) dBm（1 米参考：\(cal.referenceRssi) dBm）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button("改用信号灵敏度（dBm）") {
                    let threshold = cal.threshold(halfMeters: distConfig.distanceHalfMeters)
                    store.updateDistanceConfig {
                        $0.enterRssi = threshold
                        $0.calibrationRssi = nil
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("信号灵敏度")
                        Spacer()
                        Text("\(distConfig.enterRssi) dBm")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(
                        value: Binding(
                            get: { Double(-distConfig.enterRssi) },
                            set: { newValue in
                                store.updateDistanceConfig { $0.enterRssi = -Int(newValue.rounded()) }
                            }
                        ),
                        in: 45...100,
                        step: 1
                    )
                    HStack {
                        Text("更近触发")
                        Spacer()
                        Text("更远触发")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }

            Button {
                showCalibrationSheet = true
            } label: {
                Label(
                    distConfig.calibrationRssi == nil ? "开始 1 米距离校准" : "重新校准 1 米距离",
                    systemImage: "ruler"
                )
            }
            .disabled(store.selectedVehicle == nil)
        } header: {
            Text("感应距离")
        } footer: {
            Text("距车辆约 1 米处以日常持握姿势静止校准后，即可按 0.5–5 米直观调节触发距离。应用不会因蓝牙断连或远离而自动锁车或下电。")
        }
    }

    private var autoControlSection: some View {
        @Bindable var bindableStore = store
        return Group {
            Section {
                Picker("自动感应模式", selection: $bindableStore.settings.proximityMode) {
                    ForEach(ProximityMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            } header: {
                Text("自动感应策略")
            } footer: {
                Text("感应上电与感应解锁互斥。单次接近仅自动触发一次，离开车辆并重新接近后才再次触发。支持后台与锁屏自动感应；请保持应用在后台挂起，不要在多任务界面手动上滑关闭，否则 iOS 系统会停止蓝牙后台唤醒。")
            }
            Section {
                Stepper(
                    "失败后重试：\(store.settings.automaticRetries) 次",
                    value: $bindableStore.settings.automaticRetries,
                    in: 0...5
                )
                Stepper(
                    "重试间隔：\(store.settings.automaticRetrySeconds) 秒",
                    value: $bindableStore.settings.automaticRetrySeconds,
                    in: 1...10
                )
                .disabled(store.settings.automaticRetries == 0)
            } header: {
                Text("同一次接近")
            } footer: {
                Text("蓝牙信号采样不占用重试次数。自动解锁或上电最多尝试 \(store.settings.automaticRetries + 1) 次（含首次），显示「已发送」或「成功」后停止重试。")
            }
            Section {
                Stepper(
                    "冷却间隔：\(store.settings.cooldownSeconds) 秒",
                    value: $bindableStore.settings.cooldownSeconds,
                    in: 15...120,
                    step: 15
                )
            } header: {
                Text("下一次接近")
            } footer: {
                Text("从上次自动尝试开始计时。再次触发需同时满足两个条件，冷却已结束，且已确认离开后重新靠近。短暂断连不会重置感应。")
            }
        }
    }

    private var shortcutsSection: some View {
        @Bindable var bindableStore = store
        return Section {
            Toggle(isOn: $bindableStore.settings.shortcutFindWhenPowered) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已上电时快捷指令改为寻车")
                    Text("通过 Siri 或快捷指令一键上电时，若车辆已上电则鸣笛寻车")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Label("已支持 Siri 与「快捷指令」", systemImage: "sparkles")
                    .font(.subheadline.weight(.medium))
                Text("可以说“嘿 Siri，用\(Bundle.main.appDisplayName)上电 / 解锁 / 锁车 / 寻车”，或在 iPhone 操作按钮、锁屏小组件中绑定快捷指令。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        } header: {
            Text("Siri 与快捷指令")
        }
    }

    private var appearanceSection: some View {
        @Bindable var bindableStore = store
        return Section("外观") {
            Picker("界面主题", selection: $bindableStore.settings.theme) {
                ForEach(ThemeMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private var aboutSection: some View {
        Section {
            LabeledContent("版本", value: "0.7.1 (iOS)")
            LabeledContent("开源协议", value: "Apache License 2.0")
            LabeledContent("支持品牌", value: "爱玛 · 雅迪（9 种协议）")
            VStack(alignment: .leading, spacing: 4) {
                Label("本地隐私保护", systemImage: "lock.shield.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.green)
                Text("车辆钥匙与账号令牌仅加密存储在您的 iPhone 钥匙串中，不请求定位权限，不上传蓝牙记录。本地控车完全支持离线使用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        } header: {
            Text("隐私与关于")
        }
    }
}

private struct CalibrationSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.12))
                        .frame(width: 96, height: 96)
                    Image(systemName: store.monitor.calibrationRssi == nil ? "dot.radiowaves.left.and.right" : "checkmark.circle.fill")
                        .font(.system(size: 40, weight: .semibold))
                        .foregroundStyle(store.monitor.calibrationRssi == nil ? Color.accentColor : .green)
                }
                .padding(.top, 16)

                VStack(spacing: 8) {
                    Text(store.monitor.calibrationRssi == nil ? "正在采集 1 米处信号" : "已采集到稳定参考信号")
                        .font(.title3.bold())
                    Text("请站在距车辆约 1 米处，按日常方式携带或手持 iPhone 保持静止几秒钟。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                if let rssi = store.monitor.calibrationRssi {
                    Text("\(rssi) dBm")
                        .font(.system(size: 36, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.green)
                } else {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("已采集 \(store.monitor.calibrationSampleCount) 个样本（需至少 5 个稳定样本）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !store.settings.monitoringEnabled || !store.monitor.isScanning {
                    Label("请先在车辆主页开启「蓝牙感应监测」并靠近车辆", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                }

                Spacer()

                Button {
                    store.finishCalibration()
                    dismiss()
                } label: {
                    Text("保存校准结果")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(store.monitor.calibrationRssi == nil)
            }
            .padding(24)
            .navigationTitle("距离校准")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") {
                        store.cancelCalibration()
                        dismiss()
                    }
                }
            }
            .onAppear {
                if store.settings.monitoringEnabled && store.monitor.isScanning {
                    store.startCalibration()
                }
            }
            .onDisappear {
                store.cancelCalibration()
            }
        }
        .presentationDetents([.medium])
    }
}
