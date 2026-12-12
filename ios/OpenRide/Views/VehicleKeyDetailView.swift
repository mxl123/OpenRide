import OpenRideCore
import SwiftUI
import UniformTypeIdentifiers

struct VehicleKeyDetailView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let vehicle: SavedVehicle
    let onScanPair: () -> Void

    @State private var editedName: String = ""
    @State private var editedMac: String = ""
    @State private var showOfflinePairSheet = false
    @State private var showKeyImporter = false
    @State private var showKeyExporter = false
    @State private var exportDocument = VehicleKeyDocument()
    @State private var showDeleteConfirm = false

    private var currentVehicle: SavedVehicle {
        store.vehicles.first(where: { $0.id == vehicle.id }) ?? vehicle
    }

    // The view only needs metadata. Avoid re-reading the keychain on each keystroke.
    private struct KeySummary {
        let protocolName: String
        let hasOwnerKey: Bool
        let hasFactoryKey: Bool
    }
    @State private var keySummary: KeySummary?

    private func refreshKeySummary() {
        keySummary = store.credentials(for: currentVehicle.id).map {
            KeySummary(protocolName: $0.vehicleProtocol.displayName, hasOwnerKey: $0.k1 != nil, hasFactoryKey: $0.k0 != nil)
        }
    }

    var body: some View {
        let paired = currentVehicle.peripheralIdentifier != nil
        Form {
            Section {
                RideSummary(symbol: paired ? "checkmark.shield.fill" : "antenna.radiowaves.left.and.right",
                            title: currentVehicle.name, detail: paired ? "蓝牙设备已关联" : "尚未关联蓝牙设备",
                            color: paired ? .rideGreen : .rideBlue)
                Button(action: onScanPair) {
                    Label(paired ? "重新关联蓝牙设备" : "扫描并关联蓝牙设备", systemImage: "dot.radiowaves.left.and.right")
                }
            }
            Section("车辆信息") {
                HStack {
                    Text("车辆名称")
                    TextField("车辆名称", text: $editedName)
                        .multilineTextAlignment(.trailing)
                        .onSubmit {
                            store.renameVehicle(currentVehicle.id, newName: editedName)
                        }
                }

                HStack {
                    Text("蓝牙 MAC")
                    TextField("AA:BB:CC:DD:EE:FF", text: $editedMac)
                        .multilineTextAlignment(.trailing)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .onSubmit {
                            store.updateVehicleMac(currentVehicle.id, mac: editedMac)
                        }
                }
            }

            Section {
                RideSummary(symbol: "key.horizontal.fill",
                            title: keySummary == nil ? "未保存钥匙" : "钥匙已加密保存",
                            detail: keySummary?.protocolName ?? "可同步官方账号或导入钥匙文件",
                            color: keySummary == nil ? .rideBlue : .rideGreen)
                if let keySummary {
                    if keySummary.hasOwnerKey {
                        LabeledContent("车主密钥 K1", value: "已建立")
                    } else if keySummary.hasFactoryKey {
                        LabeledContent("出厂密钥 K0", value: "待首次连接派生 K1")
                    }
                }

                Button {
                    showOfflinePairSheet = true
                } label: {
                    Label("手动配置离线钥匙", systemImage: "key.horizontal")
                }
            } header: {
                Text("蓝牙钥匙与协议")
            } footer: {
                Text("本机钥匙保存在系统钥匙串中。请妥善保管导出的 JSON 文件。")
            }

            Section("导入与导出") {
                Button {
                    showKeyImporter = true
                } label: {
                    Label("从「文件」导入 JSON 钥匙", systemImage: "square.and.arrow.down")
                }

                Button {
                    do {
                        exportDocument = try store.exportKeyDocument(for: currentVehicle)
                        showKeyExporter = true
                    } catch {
                        store.showToast(error.localizedDescription)
                    }
                } label: {
                    Label("导出当前车辆 JSON 钥匙", systemImage: "square.and.arrow.up")
                }
                .disabled(keySummary == nil)
            }

            Section {
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    HStack {
                        Spacer()
                        Label("移除此车辆与本机钥匙", systemImage: "trash")
                        Spacer()
                    }
                }
            }
        }
        .navigationTitle("钥匙与配对")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            refreshKeySummary()
            editedName = currentVehicle.name
            editedMac = currentVehicle.macAddress ?? ""
        }
        .onDisappear {
            if editedName != currentVehicle.name && !editedName.trimmingCharacters(in: .whitespaces).isEmpty {
                store.renameVehicle(currentVehicle.id, newName: editedName)
            }
        }
        .onChange(of: store.control.busy) { _, busy in
            if !busy { refreshKeySummary() }
        }
        .sheet(isPresented: $showOfflinePairSheet, onDismiss: refreshKeySummary) {
            OfflineKeyConfigSheet(vehicle: currentVehicle)
        }
        .fileImporter(
            isPresented: $showKeyImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                if let text = try? String(contentsOf: url, encoding: .utf8) {
                    store.importKeyJSON(text, forVehicleId: currentVehicle.id)
                    refreshKeySummary()
                } else {
                    store.showToast("无法读取钥匙文件")
                }
            case .failure:
                break
            }
        }
        .fileExporter(
            isPresented: $showKeyExporter,
            document: exportDocument,
            contentType: .json,
            defaultFilename: "\(currentVehicle.name)-key.json"
        ) { result in
            switch result {
            case .success:
                store.showToast("钥匙文件已导出，请妥善保管")
            case .failure:
                store.showToast("导出钥匙取消或失败")
            }
        }
        .confirmationDialog(
            "确定移除「\(currentVehicle.name)」？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("移除车辆与钥匙", role: .destructive) {
                store.removeVehicle(currentVehicle)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将停止监测并从钥匙串中删除该车辆的本机钥匙。")
        }
    }
}

private struct OfflineKeyConfigSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let vehicle: SavedVehicle

    @State private var selectedProtocol: VehicleProtocol = .standard
    @State private var userId: String = ""
    @State private var bluetoothKey: String = ""
    @State private var k0: String = ""
    @State private var k1: String = ""
    @State private var bindingType: Int = 1
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("蓝牙协议") {
                    Picker("协议类型", selection: $selectedProtocol) {
                        ForEach(VehicleProtocol.allCases) { proto in
                            Text(proto.displayName).tag(proto)
                        }
                    }
                }

                Section {
                    switch selectedProtocol {
                    case .standard, .standard21:
                        TextField("车主密钥 K1（32 位十六进制，可选）", text: $k1)
                            .font(.body.monospaced())
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.characters)
                        TextField("出厂密钥 K0（32 位十六进制，首次配对用）", text: $k0)
                            .font(.body.monospaced())
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.characters)
                    case .v1, .v2, .v3Bind:
                        TextField("用户 UUID（32 字符，不含连字符）", text: $userId)
                            .font(.body.monospaced())
                            .autocorrectionDisabled()
                        TextField("蓝牙钥匙（16–128 字节）", text: $bluetoothKey)
                            .font(.body.monospaced())
                            .autocorrectionDisabled()
                    case .yadeaTtp, .yadeaScooterTtp:
                        TextField("雅迪车主令牌（32 位十六进制）", text: $bluetoothKey)
                            .font(.body.monospaced())
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.characters)
                        Stepper("绑定类型：\(bindingType)", value: $bindingType, in: 0...7)
                    case .yadeaClassic, .yadeaScooter:
                        Text("此协议无需额外密钥，连接时直接使用车辆蓝牙地址完成认证。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("认证凭据")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("离线钥匙配对")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                }
            }
            .onAppear {
                if let existing = store.credentials(for: vehicle.id) {
                    selectedProtocol = existing.vehicleProtocol
                    userId = existing.userId
                    bluetoothKey = existing.bluetoothKey
                    k0 = existing.k0 ?? ""
                    k1 = existing.k1 ?? ""
                    bindingType = existing.bindingType
                } else if let proto = vehicle.vehicleProtocol {
                    selectedProtocol = proto
                }
            }
        }
    }

    private func save() {
        do {
            let trimmedK0 = k0.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedK1 = k1.trimmingCharacters(in: .whitespacesAndNewlines)
            let creds = try VehicleCredentials(
                protocol: selectedProtocol,
                userId: userId.replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespacesAndNewlines),
                bluetoothKey: bluetoothKey.trimmingCharacters(in: .whitespacesAndNewlines),
                k0: trimmedK0.isEmpty ? nil : trimmedK0,
                k1: trimmedK1.isEmpty ? nil : trimmedK1,
                bindingType: bindingType
            )
            store.saveOfflineCredentials(creds, for: vehicle.id)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
