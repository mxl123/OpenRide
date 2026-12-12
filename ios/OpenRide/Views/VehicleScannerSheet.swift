import SwiftUI

struct VehicleScannerSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let targetVehicleId: String?

    private var likelyVehicles: [DiscoveredPeripheral] {
        store.discoveredPeripherals.filter(\.isLikelyVehicle)
    }

    private var otherDevices: [DiscoveredPeripheral] {
        store.discoveredPeripherals.filter { !$0.isLikelyVehicle }
    }

    var body: some View {
        NavigationStack {
            List {
                if store.bluetoothState != .poweredOn {
                    Section {
                        Label {
                            Text("请开启蓝牙并允许\(Bundle.main.appDisplayName)访问附近蓝牙设备。")
                                .font(.subheadline)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                }

                if !likelyVehicles.isEmpty {
                    Section("识别到的电动车") {
                        ForEach(likelyVehicles) { device in
                            PeripheralRow(device: device) {
                                select(device)
                            }
                        }
                    }
                }

                Section {
                    if otherDevices.isEmpty && likelyVehicles.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("正在扫描附近蓝牙车辆，请靠近车辆并保持蓝牙开启…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    } else {
                        ForEach(otherDevices) { device in
                            PeripheralRow(device: device) {
                                select(device)
                            }
                        }
                    }
                } header: {
                    Text(likelyVehicles.isEmpty ? "附近蓝牙设备" : "其他附近蓝牙设备")
                } footer: {
                    Text("iOS 隐私保护不会直接暴露蓝牙 MAC 地址，选择对应车辆设备后应用会保存蓝牙配对标识用于后续一键连接。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(targetVehicleId == nil ? "扫描附近车辆" : "关联蓝牙设备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if store.isDiscoveryScanning {
                        ProgressView()
                    } else {
                        Button("重新扫描") { store.startDiscoveryScan() }
                    }
                }
            }
            .onAppear {
                store.startDiscoveryScan()
            }
            .onDisappear {
                store.stopDiscoveryScan()
            }
        }
    }

    private func select(_ device: DiscoveredPeripheral) {
        store.stopDiscoveryScan()
        store.addOrBindPeripheral(device, toExistingVehicleId: targetVehicleId)
        dismiss()
    }
}

private struct PeripheralRow: View {
    let device: DiscoveredPeripheral
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: device.isLikelyVehicle ? "scooter" : "antenna.radiowaves.left.and.right")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(device.isLikelyVehicle ? Color.accentColor : .secondary)
                    .frame(width: 32, height: 32)
                    .background(
                        (device.isLikelyVehicle ? Color.accentColor : Color.secondary).opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    if let mac = device.inferredMac {
                        Text(mac)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    } else {
                        Text(String(device.id.uuidString.prefix(13)) + "…")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    SignalBarsView(bars: device.signalBars)
                    Text("\(device.rssi) dBm")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct SignalBarsView: View {
    let bars: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...4, id: \.self) { level in
                RoundedRectangle(cornerRadius: 1)
                    .fill(level <= bars ? Color.green : Color.secondary.opacity(0.25))
                    .frame(width: 3, height: CGFloat(4 + level * 3))
            }
        }
        .frame(height: 16)
    }
}
