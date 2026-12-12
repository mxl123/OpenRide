import OpenRideCore
import SwiftUI

struct VehicleFeaturesView: View {
    @Environment(AppStore.self) private var store
    let vehicle: SavedVehicle

    @State private var search = ""
    @State private var editingFeature: VehicleFeature?
    @State private var selectedSoundEffectId: Int = 0
    @State private var showFactoryResetConfirm = false

    private var vehicleProtocol: VehicleProtocol? {
        store.control.vehicleProtocol ?? vehicle.vehicleProtocol
    }

    private var isEnabled: Bool {
        store.control.hasKey && vehicle.peripheralIdentifier != nil && !store.control.busy
    }

    var body: some View {
        Form {
            if search.isEmpty {
                RideSummary(symbol: "scooter", title: vehicle.name,
                            detail: vehicle.peripheralIdentifier == nil ? "请先关联蓝牙设备" : (vehicleProtocol?.displayName ?? "等待配置协议"))
            }
            if store.control.busy {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(store.control.statusMessage ?? "正在与车辆通信…")
                            .font(.subheadline)
                        Spacer()
                        Button("取消") { store.cancelVehicleOperation() }
                            .foregroundStyle(.red)
                    }
                }
            }

            if let error = store.control.errorMessage {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }
            }

            if let proto = vehicleProtocol {
                let groups = filteredGroups(for: proto)
                let standard = proto == .standard || proto == .standard21
                let showNFC = standard && matches("爱玛 NFC 管理 钥匙 卡片")
                let showSound = standard && matches("车辆音效 音量 试听")
                let quickSettings = filteredQuickSettings(for: proto)

                if !search.isEmpty && groups.isEmpty && !showNFC && !showSound && quickSettings.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
                ForEach(FeatureGroup.allCases) { group in
                    if let features = groups[group] {
                        Section {
                            ForEach(features) { feature in
                                featureRow(feature: feature, proto: proto)
                            }
                        } header: {
                            Label(group.title, systemImage: group.symbolName)
                        }
                    }
                }

                if showNFC { aimaNfcSection }
                if showSound { aimaSoundSection }
                if !quickSettings.isEmpty { yadeaQuickSettingsSection(quickSettings) }
            } else {
                Section {
                    ContentUnavailableView(
                        "尚未配置车辆协议",
                        systemImage: "slider.horizontal.3",
                        description: Text("请先通过官方账号同步或导入钥匙以确定车辆支持的协议。")
                    )
                }
            }
        }
        .navigationTitle("车辆功能与设置")
        .searchable(text: $search, prompt: "搜索车辆功能")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editingFeature) { feature in
            if let proto = vehicleProtocol {
                FeatureEditSheet(feature: feature, vehicleProtocol: proto, isEnabled: isEnabled)
            }
        }
        .confirmationDialog(
            "确定要恢复出厂设置？",
            isPresented: $showFactoryResetConfirm,
            titleVisibility: .visible
        ) {
            Button("恢复出厂设置", role: .destructive) {
                store.performFeature(feature: .factoryReset, value: 1)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("车辆中保存的个性化设置将被清除。")
        }
    }

    private static let featuresByProtocol = Dictionary(uniqueKeysWithValues: VehicleProtocol.allCases.map { proto in
        (proto, Dictionary(grouping: VehicleFeature.allCases.filter { $0.supports(proto) }, by: \.group))
    })

    private func matches(_ title: String) -> Bool {
        search.isEmpty || title.localizedStandardContains(search)
    }

    private func filteredGroups(for proto: VehicleProtocol) -> [FeatureGroup: [VehicleFeature]] {
        let groups = Self.featuresByProtocol[proto] ?? [:]
        guard !search.isEmpty else { return groups }
        return groups.compactMapValues { features in
            let results = features.filter { matches($0.title) || matches($0.group.title) }
            return results.isEmpty ? nil : results
        }
    }

    private func featureRow(feature: VehicleFeature, proto: VehicleProtocol) -> some View {
        let confirmed = store.control.features[feature]
        let reset = feature == .factoryReset
        let label = HStack(spacing: 12) {
            Text(feature.title)
                .foregroundStyle(reset ? Color.red : Color.primary)
            Spacer(minLength: 0)
            if let confirmed {
                Text(statusText(for: feature, value: confirmed, brand: proto.brand))
                    .font(.footnote)
                    .foregroundStyle(Color.rideDetail)
                    .multilineTextAlignment(.trailing)
            }
        }
        return HStack {
            if feature.momentary {
                label
                Button(reset ? "重置" : "执行", role: reset ? .destructive : nil) {
                    if reset { showFactoryResetConfirm = true }
                    else { store.performFeature(feature: feature, value: 1) }
                }
                .buttonStyle(.bordered)
                .tint(reset ? .red : .rideBlue)
                .controlSize(.regular)
            } else {
                Button { editingFeature = feature } label: {
                    HStack {
                        label
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
            }
        }
        .frame(minHeight: 34)
        .disabled(!isEnabled)
    }

    private func statusText(for feature: VehicleFeature, value: FeatureValue, brand: VehicleBrand) -> String {
        if feature.momentary {
            return brand == .yadea ? "已发送指令" : "车辆已确认"
        }
        let source = value.readBack ? "车辆返回" : (brand == .yadea ? "已发送指令" : "车辆已确认")
        return "\(feature.valueTitle(value.value)) · \(source)"
    }

    private var aimaNfcSection: some View {
        Section {
            HStack {
                Text("NFC 钥匙")
                Spacer()
                Button("读取列表") {
                    store.performAimaNfcRead()
                }
                .disabled(!isEnabled)
            }

            if let nfc = store.control.nfcSettings {
                Toggle("NFC 功能开关", isOn: Binding(
                    get: { nfc.isEnabled },
                    set: { store.performAimaNfcToggle($0) }
                ))
                .disabled(!isEnabled)

                if nfc.ids.isEmpty {
                    Text("车辆中暂未录入 NFC 卡片")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(nfc.ids, id: \.self) { cardId in
                        HStack {
                            Label(cardId, systemImage: "wave.3.right.circle")
                                .font(.subheadline.monospaced())
                            Spacer()
                            Button("删除", role: .destructive) {
                                store.performAimaNfcDelete(id: cardId)
                            }
                            .buttonStyle(.borderless)
                            .disabled(!isEnabled)
                        }
                    }
                }
            }

            if store.control.isLearningNfc {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("请将 NFC 卡片贴近车辆感应区…")
                        .font(.subheadline)
                }
            } else {
                Menu("添加新 NFC 卡片") {
                    Button("学习到槽位 1") { store.performAimaNfcLearn(slot: 1) }
                    Button("学习到槽位 2") { store.performAimaNfcLearn(slot: 2) }
                    Button("学习到槽位 3") { store.performAimaNfcLearn(slot: 3) }
                }
                .disabled(!isEnabled)
            }
        } header: {
            Label("爱玛 NFC 管理", systemImage: "sensor.tag.radiowaves.forward.fill")
        }
    }

    private var aimaSoundSection: some View {
        Section {
            HStack {
                Text("车辆音效设置")
                Spacer()
                Button("读取") {
                    store.performAimaSoundRead()
                }
                .disabled(!isEnabled)
            }

            if let sound = store.control.soundSettings {
                LabeledContent("当前音效编号", value: "#\(sound.effectId)")
                if let volume = sound.volume {
                    LabeledContent("音量等级", value: "\(volume + 1) 级")
                }
            }

            Stepper("试听音效编号：#\(selectedSoundEffectId)", value: $selectedSoundEffectId, in: 0...30)

            Button {
                store.performAimaSoundPlay(effectId: selectedSoundEffectId)
            } label: {
                Label("试听当前音效", systemImage: "speaker.wave.2")
            }
            .disabled(!isEnabled)
        } header: {
            Label("车辆音效", systemImage: "music.note")
        }
    }

    private func filteredQuickSettings(for proto: VehicleProtocol) -> [YadeaQuickSetting] {
        guard proto == .yadeaTtp || proto == .yadeaClassic else { return [] }
        return YadeaQuickSetting.allCases.filter {
            $0.isClassicOnly == (proto == .yadeaClassic) && (matches($0.title) || matches("雅迪扩展设置"))
        }
    }

    private func yadeaQuickSettingsSection(_ items: [YadeaQuickSetting]) -> some View {
        Section {
            ForEach(items) { item in
                Button {
                    store.performYadeaQuickSetting(item)
                } label: {
                    HStack {
                        Text(item.title)
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "paperplane")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .disabled(!isEnabled)
            }
        } header: {
            Label("雅迪扩展设置", systemImage: "wrench.and.screwdriver")
        } footer: {
            Text("不同车型与固件支持的功能有所差异，实际效果以车辆响应为准。")
        }
    }
}

private struct FeatureEditSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let feature: VehicleFeature
    let vehicleProtocol: VehicleProtocol
    let isEnabled: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(feature.choices(for: vehicleProtocol), id: \.self) { choice in
                        Button {
                            store.performFeature(feature: feature, value: choice)
                            dismiss()
                        } label: {
                            HStack {
                                Text(feature.valueTitle(choice))
                                    .foregroundStyle(.primary)
                                Spacer()
                                if store.control.features[feature]?.value == choice {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                        .fontWeight(.semibold)
                                }
                            }
                        }
                        .disabled(!isEnabled)
                    }
                } header: {
                    Text("选择目标值")
                } footer: {
                    if feature.requiresPower {
                        Text("此项设置可能需要车辆处于上电状态才能生效。")
                    }
                }

                if feature.canRead(vehicleProtocol) {
                    Section {
                        Button {
                            store.performFeature(feature: feature, value: nil)
                            dismiss()
                        } label: {
                            Label("读取车辆当前设置", systemImage: "arrow.clockwise")
                        }
                        .disabled(!isEnabled)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(feature.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
