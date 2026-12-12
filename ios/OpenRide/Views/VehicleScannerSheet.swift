import CoreBluetooth
import OpenRideCore
import SwiftUI

struct VehicleScannerSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let targetVehicleId: String?

    var body: some View {
        let results = store.discoveryResults
        NavigationStack {
            List {
                if store.bluetoothState != .poweredOn {
                    RideSummary(symbol: "exclamationmark.triangle", title: "蓝牙不可用",
                                detail: store.monitor.errorMessage ?? "请开启蓝牙并允许应用访问蓝牙设备。", color: .orange)
                } else {
                    Section {
                        HStack(spacing: 12) {
                            if store.isDiscoveryScanning { ProgressView() }
                            Text(store.isDiscoveryScanning ? "正在扫描附近设备" : "扫描已停止")
                                .font(.headline)
                            Spacer()
                            Button(store.isDiscoveryScanning ? "暂停" : "重新扫描") {
                                if store.isDiscoveryScanning { store.stopDiscoveryScan(keepResults: true) }
                                else { store.startDiscoveryScan() }
                            }
                            .buttonStyle(.borderless)
                        }
                        .frame(minHeight: 44)
                    } footer: {
                        Text("靠近车辆，核对设备名称和标识后再选择。")
                    }
                }
                if !results.vehicles.isEmpty {
                    Section("可能是车辆 · \(results.vehicles.count)") {
                        ForEach(results.vehicles) { device in peripheralRow(device) }
                    }
                }
                if !results.others.isEmpty {
                    Section("其他设备 · \(results.others.count)") {
                        ForEach(results.others) { device in peripheralRow(device) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(targetVehicleId == nil ? "扫描附近车辆" : "关联蓝牙设备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear { store.startDiscoveryScan() }
            .onDisappear { store.stopDiscoveryScan() }
        }
    }

    private func peripheralRow(_ device: DiscoveredPeripheral) -> some View {
        Button {
            store.stopDiscoveryScan()
            store.addOrBindPeripheral(device, toExistingVehicleId: targetVehicleId)
            dismiss()
        } label: {
            let info = RideSummary(symbol: device.isLikelyVehicle ? "scooter" : "antenna.radiowaves.left.and.right",
                                   title: device.name, detail: device.inferredMac ?? String(device.id.uuidString.prefix(13)) + "…",
                                   color: device.isLikelyVehicle ? .rideBlue : .secondary)
            let signal = VStack(alignment: .trailing, spacing: 4) {
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(1...4, id: \.self) { level in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(level <= device.signalBars ? Color.rideGreen : Color.secondary.opacity(0.25))
                            .frame(width: 3, height: CGFloat(4 + level * 3))
                    }
                }
                .accessibilityHidden(true)
                Text("\(device.rssi) dBm").font(.caption.monospacedDigit()).foregroundStyle(Color.rideDetail)
            }
            ViewThatFits(in: .horizontal) {
                HStack { info.fixedSize(); Spacer(); signal.fixedSize() }
                VStack(alignment: .leading) { info; signal.padding(.leading, 48) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.bluetoothState != .poweredOn)
    }
}
