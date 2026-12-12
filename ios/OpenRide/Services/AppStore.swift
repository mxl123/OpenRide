import CoreBluetooth
import Foundation
import Observation
import OpenRideCore
import SwiftUI
import UIKit

@Observable
@MainActor
public final class AppStore {
    public static let shared = AppStore()

    // MARK: - Persisted State
    public var settings: RideSettings {
        didSet {
            guard settings != oldValue else { return }
            persistSettings()
            if settings.selectedVehicleId != oldValue.selectedVehicleId { resetProximityEngine() }
            if settings.monitoringEnabled != oldValue.monitoringEnabled ||
                settings.selectedVehicleId != oldValue.selectedVehicleId {
                applyMonitoringState()
            } else {
                if settings.proximityMode == .off { endBackgroundSampling("已关闭自动感应") }
                proximityEngine.reconfigure(
                    settings.proximityConfig(for: settings.selectedVehicleId, background: isAppInBackground)
                )
            }
        }
    }
    public var vehicles: [SavedVehicle] {
        didSet { persistVehicles() }
    }
    public var events: [RideEvent] {
        didSet { persistEvents() }
    }

    // MARK: - Live Runtime State
    public var bluetoothState: CBManagerState = .unknown
    public private(set) var discoveryResults = DiscoveryResults()
    private var discoverySession: UUID?
    public var isDiscoveryScanning: Bool { discoverySession != nil }
    public var control = VehicleControlState()
    public var monitor = MonitorState()
    public var isCalibrating: Bool = false
    public var toastMessage: String?

    // MARK: - Cloud Accounts
    public var cloudAccounts: [VehicleBrand: CloudAccountState] = [
        .aima: CloudAccountState(),
        .yadea: CloudAccountState()
    ]

    // MARK: - Dependencies
    private let keychain: KeychainStore
    private let bleManager: BLEVehicleManager
    private let defaults: UserDefaults
    private var cloudClients: [VehicleBrand: VehicleCloudService] = [:]
    private var cloudSessions: [VehicleBrand: [String: String]] = [:]

    private let operationQueue = DispatchQueue(label: "org.openride.ios.vehicle-ops", qos: .userInitiated)
    private var proximityEngine = ProximityEngine()
    private var calibrationSamples = CalibrationSamples()
    private var calibrationStartTime: Date?
    @ObservationIgnored private var approaches: [String: AutomaticApproach] {
        didSet {
            if approaches != oldValue, let data = try? JSONEncoder().encode(approaches) {
                defaults.set(data, forKey: StorageKey.approaches)
            }
        }
    }
    private var monitorTickTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var isAppInBackground = false
    private var controlBackgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    private var controlOperationID: UUID?
    private struct BackgroundSampling {
        let peripheralId: UUID
        let threshold: Int
        let taskId: UIBackgroundTaskIdentifier
        let timeout: Task<Void, Never>
        var count = 0
        var hits = 0
        var strongest: Int?
        var recent: [Int] = []

        mutating func record(_ rssi: Int) {
            count += 1
            if rssi >= threshold { hits += 1 }
            strongest = max(strongest ?? rssi, rssi)
            if recent.count == 5 { recent.removeFirst() }
            recent.append(rssi)
        }

        var summary: String {
            guard let strongest else { return "未收到有效信号" }
            let tail = recent.map(String.init).joined(separator: "、")
            return "采样 \(count) 次，达标 \(hits) 次，最强 \(strongest) dBm，阈值 \(threshold) dBm。最后 \(recent.count) 次为 \(tail) dBm"
        }
    }
    @ObservationIgnored private var backgroundSampling: BackgroundSampling?
    private var lastConnectFailureLog: Date?

    private enum StorageKey {
        static let settings = "openride.ios.settings.v1"
        static let vehicles = "openride.ios.vehicles.v1"
        static let events = "openride.ios.events.v1"
        static let approaches = "openride.ios.approaches.v1"
    }

    private enum PendingCloudAuth {
        case sms(phone: String, registration: Bool)
        case login(phone: String, code: String)
        case register(phone: String, code: String, password: String)
    }
    private var pendingAuth: [VehicleBrand: PendingCloudAuth] = [:]

    public init(
        keychain: KeychainStore = .shared,
        bleManager: BLEVehicleManager = BLEVehicleManager(),
        defaults: UserDefaults = .standard
    ) {
        self.keychain = keychain
        self.bleManager = bleManager
        self.defaults = defaults
        self.approaches = defaults.data(forKey: StorageKey.approaches).flatMap {
            try? JSONDecoder().decode([String: AutomaticApproach].self, from: $0)
        } ?? [:]

        if let data = defaults.data(forKey: StorageKey.settings),
           let decoded = try? JSONDecoder().decode(RideSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = RideSettings()
        }

        if let data = defaults.data(forKey: StorageKey.vehicles),
           let decoded = try? JSONDecoder().decode([SavedVehicle].self, from: data) {
            self.vehicles = decoded
        } else {
            self.vehicles = []
        }

        if let data = defaults.data(forKey: StorageKey.events),
           let decoded = try? JSONDecoder().decode([RideEvent].self, from: data) {
            self.events = decoded
        } else {
            self.events = []
        }

        let knownProto: (String) -> VehicleProtocol? = { [weak keychain] mac in
            keychain?.readCredentials(for: mac)?.vehicleProtocol
        }
        self.cloudClients[.aima] = AimaCloudClient(existingProtocol: knownProto)
        self.cloudClients[.yadea] = YadeaCloudClient(deviceId: keychain.deviceIdentifier(), existingProtocol: knownProto)

        setupBluetoothCallbacks()
        resetProximityEngine()
        syncControlStateForSelectedVehicle()
        restoreCloudSessions()
        applyMonitoringState()
    }

    // MARK: - Computed Properties

    public var selectedVehicle: SavedVehicle? {
        vehicles.first { $0.id == settings.selectedVehicleId }
    }

    public var selectedDistanceConfig: VehicleDistanceConfig {
        settings.distanceConfig(for: settings.selectedVehicleId)
    }

    public func hasKey(for vehicleId: String) -> Bool {
        keychain.hasCredentials(for: vehicleId)
    }

    public func credentials(for vehicleId: String) -> VehicleCredentials? {
        keychain.readCredentials(for: vehicleId)
    }

    // MARK: - Persistence

    private func persistSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: StorageKey.settings)
        }
    }

    private func persistVehicles() {
        if let data = try? JSONEncoder().encode(vehicles) {
            defaults.set(data, forKey: StorageKey.vehicles)
        }
    }

    private func persistEvents() {
        if let data = try? JSONEncoder().encode(events) {
            defaults.set(data, forKey: StorageKey.events)
        }
    }

    // MARK: - Toast & Activity Log

    public func showToast(_ text: String) {
        toastTask?.cancel()
        toastMessage = text
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    public func recordEvent(title: String, detail: String, symbol: String = "antenna.radiowaves.left.and.right") {
        let event = RideEvent(title: title, detail: detail, symbolName: symbol)
        events = Array(([event] + events).prefix(120))
    }

    public func clearHistory() {
        events = []
        showToast("已清除活动记录")
    }

    // MARK: - Bluetooth Callbacks & Discovery

    private func setupBluetoothCallbacks() {
        bleManager.onBluetoothStateChanged = { [weak self] state in
            Task { @MainActor in
                self?.bluetoothState = state
                if state != .poweredOn {
                    self?.endBackgroundSampling("蓝牙不可用")
                    self?.monitor.isScanning = false
                    self?.monitor.errorMessage = Self.bluetoothStateHint(state)
                } else {
                    self?.monitor.errorMessage = nil
                    self?.applyMonitoringState()
                }
            }
        }

        bleManager.onDiscoveryResults = { [weak self] session, results in
            Task { @MainActor in
                guard let self, self.discoverySession == session else { return }
                self.discoveryResults = results
            }
        }

        bleManager.onMonitoredRssi = { [weak self] peripheralId, rssi, source in
            Task { @MainActor in
                self?.handleMonitoredRssi(peripheralId: peripheralId, rssi: rssi, source: source)
            }
        }

        bleManager.onMonitoringConnected = { [weak self] peripheralId in
            Task { @MainActor in
                guard let self, self.isAppInBackground, self.settings.monitoringEnabled,
                      let vehicle = self.selectedVehicle, vehicle.peripheralIdentifier == peripheralId else { return }
                self.handleSignalReturn(for: vehicle)
                if self.approaches[vehicle.id]?.awaitingDeparture == true {
                    self.bleManager.setSamplingInterval(.waitingForDeparture, for: peripheralId)
                } else {
                    self.beginBackgroundSampling(peripheralId)
                }
            }
        }

        bleManager.onMonitoringConnectFailed = { [weak self] peripheralId, reason in
            Task { @MainActor in
                guard let self, self.isAppInBackground, self.settings.monitoringEnabled,
                      self.selectedVehicle?.peripheralIdentifier == peripheralId else { return }
                if let last = self.lastConnectFailureLog, Date().timeIntervalSince(last) < 60 { return }
                self.lastConnectFailureLog = Date()
                self.recordEvent(title: "后台蓝牙连接失败", detail: reason)
            }
        }

        bleManager.onMonitoredServiceUUIDs = { [weak self] peripheralId, uuids in
            Task { @MainActor in
                self?.mergeAdvertisedServiceUUIDs(uuids, forPeripheralId: peripheralId)
            }
        }

        bleManager.onMonitoredPresenceLost = { [weak self] peripheralId in
            Task { @MainActor in
                self?.handleMonitoredPresenceLost(peripheralId: peripheralId)
            }
        }

        bleManager.onConnectionChanged = { [weak self] peripheralId, connected in
            Task { @MainActor in
                guard let self, self.selectedVehicle?.peripheralIdentifier == peripheralId else { return }
                self.control.connected = connected
            }
        }
    }

    // MARK: - App Lifecycle & Background BLE Restoration

    public func handleApplicationLaunch(launchedForBluetoothRestore: Bool) {
        let inBackground = launchedForBluetoothRestore || UIApplication.shared.applicationState == .background
        isAppInBackground = inBackground
        bleManager.setBackgroundMode(inBackground)
        applyMonitoringState()
        if launchedForBluetoothRestore, settings.monitoringEnabled {
            recordEvent(title: "系统唤醒蓝牙监测", detail: "正在恢复后台连接")
        }
    }

    public func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            guard isAppInBackground else { return }
            isAppInBackground = false
            endBackgroundSampling("已回到前台")
            bleManager.setBackgroundMode(false)
            applyMonitoringState()
        case .background:
            guard !isAppInBackground else { return }
            isAppInBackground = true
            cancelCalibration()
            if isDiscoveryScanning {
                stopDiscoveryScan()
            }
            bleManager.setBackgroundMode(true)
            applyMonitoringState()
            if settings.monitoringEnabled, selectedVehicle?.peripheralIdentifier != nil {
                recordEvent(title: "开始后台监测", detail: settings.proximityMode.title)
            }
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    private func mergeAdvertisedServiceUUIDs(_ incoming: [String], forPeripheralId peripheralId: UUID) {
        guard !incoming.isEmpty,
              let idx = vehicles.firstIndex(where: { $0.peripheralIdentifier == peripheralId }) else { return }
        let existing = vehicles[idx].advertisedServiceUUIDs
        var merged = existing
        for uuid in incoming where !merged.contains(uuid) {
            merged.append(uuid)
        }
        if merged != existing {
            vehicles[idx].advertisedServiceUUIDs = merged
        }
    }

    private func resetProximityEngine() {
        let id = settings.selectedVehicleId
        proximityEngine = ProximityEngine(
            initialConfig: settings.proximityConfig(for: id, background: isAppInBackground)
        )
        if approaches[id]?.awaitingDeparture == true {
            proximityEngine.requireDeparture(minimumDwellMs: 8_000)
        }
        monitor.signal = nil
        monitor.proximity = .waiting
    }

    private func suppressApproach(for action: VehicleControlAction, automatic: Bool) {
        guard [.unlock, .powerOn, .lock, .powerOff].contains(action) else { return }
        approaches[settings.selectedVehicleId, default: AutomaticApproach()].suppress(automatic: automatic, at: Date())
        proximityEngine.requireDeparture(minimumDwellMs: 8_000)
    }

    private func handleMonitoredPresenceLost(peripheralId: UUID) {
        guard let vehicle = selectedVehicle, vehicle.peripheralIdentifier == peripheralId else { return }
        endBackgroundSampling("蓝牙连接已断开")
        approaches[vehicle.id]?.signalLost(at: Date())
        resetProximityEngine()
    }

    private func handleSignalReturn(for vehicle: SavedVehicle) {
        guard approaches[vehicle.id]?.absentSince != nil else { return }
        approaches[vehicle.id]?.signalReturned(at: Date())
        if approaches[vehicle.id]?.awaitingDeparture == false {
            resetProximityEngine()
            recordEvent(title: "恢复接近检测", detail: "\(vehicle.name) · 信号中断至少 30 秒，重新确认距离")
        }
    }

    private static func bluetoothStateHint(_ state: CBManagerState) -> String? {
        switch state {
        case .poweredOn: return nil
        case .poweredOff: return "蓝牙已关闭，请在控制中心或系统设置中开启"
        case .unauthorized: return "未授予蓝牙权限，请在系统设置中允许\(Bundle.main.appDisplayName)使用蓝牙"
        case .unsupported: return "当前设备不支持低功耗蓝牙"
        default: return "正在初始化蓝牙…"
        }
    }

    public func startDiscoveryScan() {
        let session = UUID()
        discoverySession = session
        discoveryResults = DiscoveryResults()
        bleManager.startDiscoveryScan(session: session)
    }

    public func stopDiscoveryScan(keepResults: Bool = false) {
        if !keepResults { discoveryResults = DiscoveryResults() }
        guard isDiscoveryScanning else { return }
        discoverySession = nil
        bleManager.stopDiscoveryScan()
    }

    // MARK: - Vehicle Management

    public func selectVehicle(_ vehicleId: String) {
        guard settings.selectedVehicleId != vehicleId else { return }
        cancelCalibration()
        settings.selectedVehicleId = vehicleId
        syncControlStateForSelectedVehicle()
        applyMonitoringState()
    }

    public func addOrBindPeripheral(_ peripheral: DiscoveredPeripheral, toExistingVehicleId targetId: String? = nil) {
        if let targetId, let idx = vehicles.firstIndex(where: { $0.id == targetId }) {
            vehicles[idx].peripheralIdentifier = peripheral.id
            if !peripheral.advertisedServiceUUIDs.isEmpty {
                vehicles[idx].advertisedServiceUUIDs = peripheral.advertisedServiceUUIDs
            }
            if vehicles[idx].macAddress == nil, let mac = peripheral.inferredMac {
                vehicles[idx].macAddress = mac
            }
            selectVehicle(targetId)
            applyMonitoringState()
            showToast("已绑定蓝牙设备「\(peripheral.name)」")
            recordEvent(title: "绑定蓝牙设备", detail: "\(vehicles[idx].name) 已关联 \(peripheral.name)", symbol: "link")
            return
        }

        if let mac = peripheral.inferredMac, let idx = vehicles.firstIndex(where: { $0.id == mac || $0.macAddress == mac }) {
            vehicles[idx].peripheralIdentifier = peripheral.id
            if !peripheral.advertisedServiceUUIDs.isEmpty {
                vehicles[idx].advertisedServiceUUIDs = peripheral.advertisedServiceUUIDs
            }
            selectVehicle(vehicles[idx].id)
            applyMonitoringState()
            showToast("已关联车辆「\(vehicles[idx].name)」")
            return
        }

        let vehicleId = peripheral.inferredMac ?? peripheral.id.uuidString
        let newVehicle = SavedVehicle(
            id: vehicleId,
            name: peripheral.name,
            macAddress: peripheral.inferredMac,
            peripheralIdentifier: peripheral.id,
            advertisedServiceUUIDs: peripheral.advertisedServiceUUIDs
        )
        if let idx = vehicles.firstIndex(where: { $0.id == vehicleId }) {
            vehicles[idx] = newVehicle
        } else {
            vehicles.append(newVehicle)
        }
        selectVehicle(vehicleId)
        applyMonitoringState()
        showToast("已添加车辆「\(peripheral.name)」")
        recordEvent(title: "添加车辆", detail: peripheral.name, symbol: "plus.circle.fill")
    }

    public func removeVehicle(_ vehicle: SavedVehicle) {
        keychain.deleteCredentials(for: vehicle.id)
        approaches.removeValue(forKey: vehicle.id)
        settings.perVehicleDistance.removeValue(forKey: vehicle.id)
        vehicles.removeAll { $0.id == vehicle.id }
        if settings.selectedVehicleId == vehicle.id {
            settings.selectedVehicleId = vehicles.first?.id ?? ""
            if settings.selectedVehicleId.isEmpty {
                settings.monitoringEnabled = false
                settings.proximityMode = .off
            }
        }
        syncControlStateForSelectedVehicle()
        applyMonitoringState()
        showToast("已移除车辆「\(vehicle.name)」")
        recordEvent(title: "移除车辆", detail: vehicle.name, symbol: "trash")
    }

    public func renameVehicle(_ vehicleId: String, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = vehicles.firstIndex(where: { $0.id == vehicleId }) else { return }
        vehicles[idx].name = trimmed
    }

    public func updateVehicleMac(_ vehicleId: String, mac: String) {
        guard let normalized = CloudMacNormalizer.normalizeMac(mac),
              let idx = vehicles.firstIndex(where: { $0.id == vehicleId }) else {
            showToast("蓝牙 MAC 地址格式无效")
            return
        }
        vehicles[idx].macAddress = normalized
        showToast("已更新车辆 MAC 地址")
    }

    private func syncControlStateForSelectedVehicle() {
        guard let vehicle = selectedVehicle else {
            control = VehicleControlState()
            return
        }
        let creds = keychain.readCredentials(for: vehicle.id)
        var next = VehicleControlState(vehicleId: vehicle.id)
        next.hasKey = creds != nil
        next.vehicleProtocol = creds?.vehicleProtocol ?? vehicle.vehicleProtocol
        control = next
    }

    // MARK: - Key Management (JSON Import/Export & Offline Pairing)

    public func importKeyJSON(_ json: String, forVehicleId vehicleId: String? = nil) {
        do {
            let expectedMac = vehicleId.flatMap { id in vehicles.first(where: { $0.id == id })?.macAddress }
            let parsed = try VehicleKeyCodec.parse(json: json, expectedMac: expectedMac)
            let targetId = vehicleId ?? parsed.bluetoothMac

            try keychain.saveCredentials(parsed.credentials, for: targetId)

            if let idx = vehicles.firstIndex(where: { $0.id == targetId || $0.macAddress == parsed.bluetoothMac }) {
                vehicles[idx].macAddress = parsed.bluetoothMac
                vehicles[idx].brand = parsed.credentials.vehicleProtocol.brand
                vehicles[idx].vehicleProtocol = parsed.credentials.vehicleProtocol
                if let importedName = parsed.vehicleName, !importedName.isEmpty, vehicles[idx].name == "未知车辆设备" {
                    vehicles[idx].name = importedName
                }
                selectVehicle(vehicles[idx].id)
            } else {
                let vehicle = SavedVehicle(
                    id: targetId,
                    name: parsed.vehicleName ?? "\(parsed.credentials.vehicleProtocol.brand.displayName)车辆",
                    macAddress: parsed.bluetoothMac,
                    brand: parsed.credentials.vehicleProtocol.brand,
                    vehicleProtocol: parsed.credentials.vehicleProtocol
                )
                vehicles.append(vehicle)
                selectVehicle(vehicle.id)
            }

            syncControlStateForSelectedVehicle()
            showToast("车辆钥匙已安全保存至钥匙串")
            recordEvent(title: "导入车辆钥匙", detail: "\(parsed.credentials.vehicleProtocol.displayName) · \(parsed.bluetoothMac)", symbol: "key.fill")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func exportKeyDocument(for vehicle: SavedVehicle) throws -> VehicleKeyDocument {
        guard let creds = keychain.readCredentials(for: vehicle.id) else {
            throw OpenRideError.invalidState("当前车辆尚未保存钥匙")
        }
        let mac = vehicle.macAddress ?? vehicle.id
        let json = try VehicleKeyCodec.exportJSON(mac: mac, vehicleName: vehicle.name, credentials: creds)
        return VehicleKeyDocument(content: json)
    }

    public func saveOfflineCredentials(_ credentials: VehicleCredentials, for vehicleId: String) {
        do {
            try keychain.saveCredentials(credentials, for: vehicleId)
            if let idx = vehicles.firstIndex(where: { $0.id == vehicleId }) {
                vehicles[idx].brand = credentials.vehicleProtocol.brand
                vehicles[idx].vehicleProtocol = credentials.vehicleProtocol
            }
            syncControlStateForSelectedVehicle()
            showToast("离线钥匙已保存")
            recordEvent(title: "保存离线钥匙", detail: credentials.vehicleProtocol.displayName, symbol: "key.horizontal.fill")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    // MARK: - Proximity Monitoring & Calibration

    // A BLE connection can wake us while the rider is still walking toward the vehicle.
    // Request a bounded interval for this connection, never renew it on each RSSI read.
    private func beginBackgroundSampling(_ peripheralId: UUID) {
        guard isAppInBackground, settings.monitoringEnabled, settings.proximityMode != .off,
              selectedVehicle?.peripheralIdentifier == peripheralId, !control.busy,
              approaches[settings.selectedVehicleId]?.awaitingDeparture != true, backgroundSampling == nil else { return }
        let taskId = UIApplication.shared.beginBackgroundTask(withName: "OpenRideProximity") { [weak self] in
            self?.endBackgroundSampling("系统提前结束后台执行")
        }
        let windowSeconds = settings.proximityMode == .unlock ? 20 : 15
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(windowSeconds))
            guard !Task.isCancelled else { return }
            self?.endBackgroundSampling("\(windowSeconds) 秒内未确认接近")
        }
        let config = settings.proximityConfig(for: settings.selectedVehicleId, background: true)
        backgroundSampling = BackgroundSampling(
            peripheralId: peripheralId, threshold: config.enterRssi,
            taskId: taskId, timeout: timeout
        )
        bleManager.setSamplingInterval(.approaching, for: peripheralId)
        recordEvent(title: "后台蓝牙已连接", detail: taskId == .invalid
            ? "系统未授予额外后台时间，尝试采样" : "正在采集信号，确认是否靠近")
    }

    private func endBackgroundSampling(_ reason: String) {
        guard let sampling = backgroundSampling else { return }
        backgroundSampling = nil
        sampling.timeout.cancel()
        bleManager.setSamplingInterval(.normal, for: sampling.peripheralId)
        if sampling.taskId != .invalid {
            UIApplication.shared.endBackgroundTask(sampling.taskId)
        }
        recordEvent(title: "后台感应采样", detail: "\(reason) · \(sampling.summary)")
    }

    private func applyMonitoringState() {
        monitorTickTask?.cancel()
        monitorTickTask = nil

        guard settings.monitoringEnabled,
              let vehicle = selectedVehicle,
              let peripheralId = vehicle.peripheralIdentifier else {
            endBackgroundSampling("监测已停止")
            bleManager.stopMonitoring()
            monitor.isScanning = false
            monitor.signal = nil
            monitor.proximity = .waiting
            return
        }

        if let sampling = backgroundSampling, sampling.peripheralId != peripheralId || settings.proximityMode == .off {
            endBackgroundSampling("感应设置已变更")
        }
        proximityEngine.reconfigure(
            settings.proximityConfig(for: vehicle.id, background: isAppInBackground)
        )
        bleManager.startMonitoring(
            peripheralId: peripheralId,
            serviceUUIDs: vehicle.advertisedServiceUUIDs
        )
        monitor.isScanning = (bluetoothState == .poweredOn)

        if !isAppInBackground {
            monitorTickTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self, !Task.isCancelled else { break }
                    let nowMs = Int64(ProcessInfo.processInfo.systemUptime * 1000)
                    if self.proximityEngine.tick(now: nowMs) == .lost {
                        self.approaches[self.settings.selectedVehicleId]?.signalLost(at: Date())
                    }
                    self.publishSignalIfChanged()
                }
            }
        }
    }

    private func publishSignalIfChanged() {
        let signal = proximityEngine.signal
        let state = proximityEngine.state
        guard monitor.signal != signal || monitor.proximity != state else { return }
        monitor.signal = signal
        monitor.proximity = state
    }

    private func handleMonitoredRssi(peripheralId: UUID, rssi: Int, source: BLEVehicleManager.RSSISource) {
        guard settings.monitoringEnabled, let vehicle = selectedVehicle,
              vehicle.peripheralIdentifier == peripheralId,
              source != .connected || isAppInBackground else { return }
        let nowMs = Int64(ProcessInfo.processInfo.systemUptime * 1000)
        handleSignalReturn(for: vehicle)
        if source == .connected, backgroundSampling?.peripheralId == peripheralId {
            backgroundSampling?.record(rssi)
        }

        if isCalibrating {
            calibrationSamples.add(rssi: rssi, at: nowMs)
            monitor.calibrationSampleCount = calibrationSamples.count
            monitor.calibrationRssi = calibrationSamples.median(now: nowMs)
        }

        let connectedUnlock = source == .connected && settings.proximityMode == .unlock
        let event = proximityEngine.sample(rssi: rssi, now: nowMs, entryMode: connectedUnlock ? .connected : .filtered)
        publishSignalIfChanged()

        if event == .away {
            if approaches[vehicle.id]?.awaitingDeparture == true {
                approaches[vehicle.id]?.confirmDeparture()
                recordEvent(title: "已确认远离", detail: "\(vehicle.name) · 下次靠近时重新确认距离", symbol: "wave.3.right")
                if source == .connected { bleManager.setSamplingInterval(.normal, for: peripheralId) }
            }
            return
        }

        guard event == .near, settings.proximityMode != .off, approaches[vehicle.id]?.awaitingDeparture != true else { return }
        guard !control.busy else {
            endBackgroundSampling("正在控车，跳过本次感应")
            return
        }
        guard hasKey(for: vehicle.id) else {
            endBackgroundSampling("无法读取车辆钥匙")
            return
        }
        if approaches[vehicle.id]?.coolingDown(at: Date(), seconds: settings.cooldownSeconds) == true {
            endBackgroundSampling("仍在冷却期")
            return
        }
        let action: VehicleControlAction = settings.proximityMode == .powerOn ? .powerOn : .unlock
        let source = isAppInBackground ? "后台" : "前台"
        recordEvent(title: "触发\(settings.proximityMode.title)", detail: "\(source)信号 \(rssi) dBm，正在核对车辆状态", symbol: "bolt.horizontal.fill")
        performControl(action, isAutomatic: true)
    }

    public func startCalibration() {
        guard settings.monitoringEnabled, monitor.isScanning else {
            showToast("请先开启蓝牙感应监测并靠近车辆")
            return
        }
        calibrationSamples.clear()
        calibrationStartTime = Date()
        monitor.calibrationRssi = nil
        monitor.calibrationSampleCount = 0
        isCalibrating = true
    }

    public func cancelCalibration() {
        isCalibrating = false
        calibrationStartTime = nil
        calibrationSamples.clear()
        monitor.calibrationRssi = nil
        monitor.calibrationSampleCount = 0
    }

    public func finishCalibration() {
        guard isCalibrating, let rssi = monitor.calibrationRssi else {
            showToast("请保持手机静止，等待采集稳定信号")
            return
        }
        var dist = settings.distanceConfig(for: settings.selectedVehicleId)
        dist.calibrationRssi = rssi
        settings.perVehicleDistance[settings.selectedVehicleId] = dist
        cancelCalibration()
        showToast("距离校准已保存（参考值 \(rssi) dBm）")
    }

    public func updateDistanceConfig(_ transform: (inout VehicleDistanceConfig) -> Void) {
        var dist = settings.distanceConfig(for: settings.selectedVehicleId)
        transform(&dist)
        settings.perVehicleDistance[settings.selectedVehicleId] = dist
    }

    // MARK: - Vehicle Control Actions

    private func beginControlBackgroundTask(operationID: UUID) {
        endControlBackgroundTask()
        controlBackgroundTaskId = UIApplication.shared.beginBackgroundTask(withName: "OpenRideVehicleControl") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.controlOperationID == operationID else { return }
                self.cancelVehicleOperation()
                self.recordEvent(title: "控车已停止", detail: "系统结束后台执行，已取消后续尝试")
            }
        }
    }

    private func endControlBackgroundTask() {
        guard controlBackgroundTaskId != .invalid else { return }
        let taskId = controlBackgroundTaskId
        controlBackgroundTaskId = .invalid
        UIApplication.shared.endBackgroundTask(taskId)
    }

    public func cancelVehicleOperation() {
        bleManager.cancelActiveTransport()
        endControlBackgroundTask()
        controlOperationID = nil
        control.activeAction = nil
        control.busy = false
        control.statusMessage = "已取消操作"
    }

    public func performControl(_ action: VehicleControlAction, isAutomatic: Bool = false) {
        guard let vehicle = selectedVehicle else {
            showToast("请先选择一辆车")
            return
        }
        guard let credentials = keychain.readCredentials(for: vehicle.id) else {
            showToast("该车辆尚未保存蓝牙钥匙，请先同步账号或导入钥匙")
            return
        }
        guard let peripheralId = vehicle.peripheralIdentifier else {
            showToast("该车辆尚未关联蓝牙设备，请先在车辆旁扫描并绑定")
            return
        }
        guard !control.busy else { return }

        let operationID = UUID()
        controlOperationID = operationID
        control.activeAction = action
        control.busy = true
        control.errorMessage = nil
        control.statusMessage = "正在\(action.rawValue)…"

        suppressApproach(for: action, automatic: isAutomatic)

        let maxAttempts = isAutomatic ? (1 + settings.automaticRetries) : 1
        let retryDelay = Double(settings.automaticRetrySeconds)
        let vehicleAddress = vehicle.macAddress
        let vehicleId = vehicle.id
        let vehicleName = vehicle.name
        let ble = self.bleManager
        let keychainRef = self.keychain

        beginControlBackgroundTask(operationID: operationID)
        endBackgroundSampling(isAutomatic ? "已确认接近" : "已切换到手动控车")

        operationQueue.async { [weak self] in
            var lastError: String?
            var finalResult: VehicleDriverResult = .failed
            var lockedState: Bool?
            var poweredState: Bool?
            var readAt: Date?
            var alreadyPowered = false
            var skipped: String?

            // Cancellation can happen while sleeping between attempts, when
            // there is no BLE transport to cancel. Check again after authentication.
            func canContinue(attempt: Int? = nil) -> Bool {
                DispatchQueue.main.sync {
                    guard let self, self.controlOperationID == operationID else { return false }
                    if isAutomatic {
                        guard self.settings.monitoringEnabled,
                              self.selectedVehicle?.id == vehicleId,
                              self.selectedVehicle?.peripheralIdentifier == peripheralId,
                              self.settings.proximityMode == (action == .unlock ? .unlock : .powerOn),
                              self.approaches[vehicleId]?.awaitingDeparture == true else { return false }
                        if let attempt, attempt > 1 {
                            self.recordEvent(title: "自动\(action.rawValue)重试",
                                             detail: "\(vehicleName) · 第 \(attempt) 次控车尝试，最多 \(maxAttempts) 次")
                        }
                    }
                    return true
                }
            }

            for attempt in 1...maxAttempts {
                guard canContinue(attempt: attempt) else {
                    skipped = "感应条件已变更"
                    break
                }
                do {
                    let transport = try ble.makeTransport(peripheralId: peripheralId, protocol: credentials.vehicleProtocol)
                    defer { transport.close() }
                    let driver = try VehicleDriverFactory.makeDriver(
                        credentials: credentials,
                        transport: transport,
                        allowEnrollment: !isAutomatic,
                        onKeyEstablished: { updated in
                            try? keychainRef.saveCredentials(updated, for: vehicleId)
                        },
                        vehicleAddress: vehicleAddress
                    )
                    defer { driver.close() }

                    try driver.authenticate()
                    guard canContinue() else {
                        skipped = "感应条件已变更"
                        break
                    }
                    if isAutomatic {
                        let check: AutomaticControlCheck = action == .unlock
                            ? .unlock(locked: driver.isLocked, powered: driver.isPowered, vehicleProtocol: credentials.vehicleProtocol)
                            : .powerOn(powered: driver.isPowered)
                        switch check {
                        case .proceed: break
                        case .alreadyPowered: skipped = "车辆已上电"
                        case .alreadyUnlocked: skipped = "车辆已解锁"
                        case .unknown: skipped = "未能确认车辆状态"
                        }
                        if skipped != nil {
                            lockedState = driver.isLocked
                            poweredState = driver.isPowered
                            readAt = Date()
                            break
                        }
                    }
                    switch action {
                    case .refresh:
                        try driver.queryState()
                        finalResult = .confirmed
                    case .unlock:
                        finalResult = driver.unlock()
                    case .lock:
                        finalResult = driver.lock()
                    case .powerOn:
                        finalResult = driver.power(true)
                        if let std = driver as? AimaStandardVehicleDriver {
                            alreadyPowered = std.powerOnAlreadyPowered
                        }
                    case .powerOff:
                        finalResult = driver.power(false)
                    case .find:
                        finalResult = driver.find()
                    }
                    lockedState = driver.isLocked
                    poweredState = driver.isPowered
                    readAt = Date()
                    if finalResult == .confirmed || finalResult == .sent {
                        lastError = nil
                        break
                    }
                } catch {
                    lastError = error.localizedDescription
                }
                if attempt < maxAttempts {
                    Thread.sleep(forTimeInterval: retryDelay)
                }
            }

            Task { @MainActor [weak self] in
                guard let self, self.controlOperationID == operationID else { return }
                self.controlOperationID = nil
                self.endControlBackgroundTask()
                let isCurrent = self.control.vehicleId == vehicleId && self.control.activeAction == action
                if isCurrent {
                    self.control.activeAction = nil
                    self.control.busy = false
                    if let readAt {
                        self.control.applyReadings(locked: lockedState, powered: poweredState, action: action,
                                                   result: finalResult, at: readAt)
                    }
                }

                if let skipped {
                    let message = "\(skipped)，未发送本次\(action.rawValue)指令"
                    if isCurrent { self.control.statusMessage = message }
                    self.recordEvent(title: "跳过自动\(action.rawValue)", detail: "\(vehicleName) · \(message)")
                } else if let error = lastError {
                    if isCurrent {
                        self.control.errorMessage = error
                        self.control.statusMessage = nil
                    }
                    self.recordEvent(title: "\(action.rawValue)失败", detail: "\(vehicleName)：\(error)", symbol: "exclamationmark.triangle.fill")
                } else {
                    let msg: String
                    switch finalResult {
                    case .confirmed:
                        msg = alreadyPowered ? "车辆已处于上电状态" : "\(action.rawValue)成功"
                    case .sent:
                        msg = "已发送\(action.rawValue)指令（待车辆状态确认）"
                    case .unavailable:
                        msg = "当前车辆协议不支持\(action.rawValue)"
                    case .notAuthorized:
                        msg = "车辆认证未通过，请检查钥匙"
                    case .failed:
                        msg = "\(action.rawValue)未完成，请重试"
                    }
                    if isCurrent {
                        self.control.statusMessage = msg
                        self.control.errorMessage = (finalResult == .failed || finalResult == .notAuthorized) ? msg : nil
                    }
                    self.recordEvent(
                        title: "\(action.rawValue)\(finalResult == .confirmed ? "成功" : (finalResult == .sent ? "已发送" : "失败"))",
                        detail: "\(vehicleName) · \(msg)",
                        symbol: Self.symbol(for: action)
                    )
                }
            }
        }
    }

    public func performFeature(feature: VehicleFeature, value: Int? = nil) {
        guard let vehicle = selectedVehicle,
              let credentials = keychain.readCredentials(for: vehicle.id),
              let peripheralId = vehicle.peripheralIdentifier else {
            showToast("请先绑定蓝牙车辆并保存钥匙")
            return
        }
        guard !control.busy else { return }
        control.busy = true
        control.errorMessage = nil
        control.statusMessage = value == nil ? "正在读取「\(feature.title)」…" : "正在设置「\(feature.title)」…"

        let ble = self.bleManager
        let mac = vehicle.macAddress
        operationQueue.async { [weak self] in
            do {
                let transport = try ble.makeTransport(peripheralId: peripheralId, protocol: credentials.vehicleProtocol)
                defer { transport.close() }
                let driver = try VehicleDriverFactory.makeDriver(credentials: credentials, transport: transport, vehicleAddress: mac)
                defer { driver.close() }
                try driver.authenticate()

                let result: FeatureValue
                if let value {
                    result = try driver.setFeature(feature, value: value)
                } else {
                    result = try driver.readFeature(feature)
                }

                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.control.busy = false
                    self.control.features[feature] = result
                    let desc = feature.momentary ? "指令已执行" : feature.valueTitle(result.value)
                    self.control.statusMessage = "\(feature.title)：\(desc)"
                    self.recordEvent(title: feature.title, detail: desc, symbol: "slider.horizontal.3")
                }
            } catch {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.control.busy = false
                    self.control.errorMessage = error.localizedDescription
                    self.control.statusMessage = nil
                }
            }
        }
    }

    public func performYadeaQuickSetting(_ setting: YadeaQuickSetting) {
        guard let vehicle = selectedVehicle,
              let credentials = keychain.readCredentials(for: vehicle.id),
              let peripheralId = vehicle.peripheralIdentifier else {
            showToast("请先绑定蓝牙车辆并保存钥匙")
            return
        }
        guard !control.busy else { return }
        control.busy = true
        control.errorMessage = nil
        control.statusMessage = "正在发送「\(setting.title)」…"

        let ble = self.bleManager
        let mac = vehicle.macAddress
        operationQueue.async { [weak self] in
            do {
                let transport = try ble.makeTransport(peripheralId: peripheralId, protocol: credentials.vehicleProtocol)
                defer { transport.close() }
                let driver = try VehicleDriverFactory.makeDriver(credentials: credentials, transport: transport, vehicleAddress: mac)
                defer { driver.close() }
                try driver.authenticate()

                if let ttp = driver as? YadeaTtpVehicleDriver {
                    try ttp.sendQuickSetting(setting)
                } else if let classic = driver as? YadeaClassicVehicleDriver {
                    try classic.sendQuickSetting(setting)
                } else {
                    throw OpenRideError.unsupported("当前协议不支持该快捷设置")
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.control.busy = false
                    self.control.statusMessage = "已发送：\(setting.title)"
                    self.recordEvent(title: setting.title, detail: "雅迪设置指令已发送", symbol: "slider.horizontal.3")
                }
            } catch {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.control.busy = false
                    self.control.errorMessage = error.localizedDescription
                    self.control.statusMessage = nil
                }
            }
        }
    }

    public func performAimaNfcRead() {
        runAimaStandardOp(title: "读取 NFC 钥匙") { driver in
            let nfc = try driver.readNfc()
            Task { @MainActor [weak self] in
                self?.control.nfcSettings = nfc
                self?.control.statusMessage = "已读取 \(nfc.ids.count) 把 NFC 钥匙"
            }
        }
    }

    public func performAimaNfcToggle(_ enabled: Bool) {
        runAimaStandardOp(title: enabled ? "开启 NFC" : "关闭 NFC") { driver in
            let nfc = try driver.setNfcEnabled(enabled)
            Task { @MainActor [weak self] in
                self?.control.nfcSettings = nfc
                self?.control.statusMessage = enabled ? "已开启 NFC 功能" : "已关闭 NFC 功能"
            }
        }
    }

    public func performAimaNfcLearn(slot: Int) {
        control.isLearningNfc = true
        control.nfcLearningResult = .loading
        runAimaStandardOp(title: "学习 NFC 卡片（槽位 \(slot)）") { driver in
            let result = try driver.learnNfc(slot: slot)
            let updated = try? driver.readNfc()
            Task { @MainActor [weak self] in
                self?.control.isLearningNfc = false
                self?.control.nfcLearningResult = result
                if let updated { self?.control.nfcSettings = updated }
                self?.control.statusMessage = result.displayTitle
            }
        }
    }

    public func performAimaNfcDelete(id: String) {
        runAimaStandardOp(title: "删除 NFC 钥匙") { driver in
            let nfc = try driver.deleteNfc(id: id)
            Task { @MainActor [weak self] in
                self?.control.nfcSettings = nfc
                self?.control.statusMessage = "已删除 NFC 钥匙 \(id)"
            }
        }
    }

    public func performAimaSoundRead() {
        runAimaStandardOp(title: "读取音效设置") { driver in
            let sound = try driver.readSound()
            Task { @MainActor [weak self] in
                self?.control.soundSettings = sound
                self?.control.statusMessage = "已读取车辆音效设置"
            }
        }
    }

    public func performAimaSoundPlay(effectId: Int) {
        runAimaStandardOp(title: "试听音效") { driver in
            try driver.playSound(effectId: effectId)
            Task { @MainActor [weak self] in
                self?.control.statusMessage = "已播放音效 #\(effectId)"
            }
        }
    }

    private func runAimaStandardOp(title: String, block: @escaping (AimaStandardVehicleDriver) throws -> Void) {
        guard let vehicle = selectedVehicle,
              let credentials = keychain.readCredentials(for: vehicle.id),
              let peripheralId = vehicle.peripheralIdentifier else {
            showToast("请先绑定蓝牙车辆并保存钥匙")
            return
        }
        guard !control.busy else { return }
        control.busy = true
        control.errorMessage = nil
        control.statusMessage = "正在\(title)…"

        let ble = self.bleManager
        operationQueue.async { [weak self] in
            do {
                let transport = try ble.makeTransport(peripheralId: peripheralId, protocol: credentials.vehicleProtocol)
                defer { transport.close() }
                let driver = try AimaStandardVehicleDriver(credentials: credentials, transport: transport)
                defer { driver.close() }
                try driver.authenticate()
                try block(driver)
                Task { @MainActor [weak self] in
                    self?.control.busy = false
                }
            } catch {
                Task { @MainActor [weak self] in
                    self?.control.busy = false
                    self?.control.isLearningNfc = false
                    self?.control.errorMessage = error.localizedDescription
                    self?.control.statusMessage = nil
                }
            }
        }
    }

    /// Executes an action directly for Siri / AppIntents.
    public func executeIntentAction(_ action: VehicleControlAction) async throws -> String {
        guard let vehicle = selectedVehicle else {
            throw OpenRideError.invalidState("请先在\(Bundle.main.appDisplayName)中添加并选择车辆")
        }
        guard let credentials = keychain.readCredentials(for: vehicle.id) else {
            throw OpenRideError.invalidState("当前车辆尚未保存蓝牙钥匙")
        }
        guard let peripheralId = vehicle.peripheralIdentifier else {
            throw OpenRideError.invalidState("请先在\(Bundle.main.appDisplayName)中完成蓝牙设备配对")
        }

        let ble = self.bleManager
        let mac = vehicle.macAddress
        let findWhenPowered = settings.shortcutFindWhenPowered
        suppressApproach(for: action, automatic: false)

        let (message, didFind): (String, Bool) = try await withCheckedThrowingContinuation { continuation in
            operationQueue.async {
                do {
                    let transport = try ble.makeTransport(peripheralId: peripheralId, protocol: credentials.vehicleProtocol)
                    defer { transport.close() }
                    let driver = try VehicleDriverFactory.makeDriver(credentials: credentials, transport: transport, vehicleAddress: mac)
                    defer { driver.close() }
                    try driver.authenticate()

                    var result: VehicleDriverResult
                    var message: String
                    let findInstead = action == .powerOn && findWhenPowered && driver.isPowered == true
                    if findInstead {
                        result = driver.find()
                        message = "\(vehicle.name)已上电，已鸣笛寻车"
                    } else {
                        switch action {
                        case .powerOn: result = driver.power(true)
                        case .powerOff: result = driver.power(false)
                        case .unlock: result = driver.unlock()
                        case .lock: result = driver.lock()
                        case .find: result = driver.find()
                        case .refresh:
                            try driver.queryState()
                            result = .confirmed
                        }
                        message = result == .confirmed ? "\(vehicle.name)\(action.rawValue)成功" : "已向\(vehicle.name)发送\(action.rawValue)指令"
                    }
                    if result != .confirmed && result != .sent {
                        continuation.resume(throwing: OpenRideError.invalidState("\(action.rawValue)未完成"))
                    } else {
                        continuation.resume(returning: (message, findInstead || action == .find))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        if didFind {
            let reason = action == .powerOn ? "上电时车辆已通电，按设置发送寻车指令" : "已发送寻车指令"
            recordEvent(title: "快捷指令鸣笛寻车", detail: "\(vehicle.name) · \(reason)", symbol: Self.symbol(for: .find))
        }
        return message
    }

    static func symbol(for action: VehicleControlAction) -> String {
        switch action {
        case .powerOn: return "bolt.fill"
        case .powerOff: return "power"
        case .unlock: return "lock.open.fill"
        case .lock: return "lock.fill"
        case .find: return "speaker.wave.2.fill"
        case .refresh: return "arrow.clockwise"
        }
    }

    // MARK: - Cloud Account Operations

    private func restoreCloudSessions() {
        for brand in VehicleBrand.allCases {
            guard let saved = keychain.readCloudSession(for: brand) else { continue }
            cloudSessions[brand] = saved
            var state = cloudAccounts[brand] ?? CloudAccountState()
            state.loggedIn = true
            state.accountDisplay = CloudMacNormalizer.maskedPhone(saved["phone"] ?? "")
            cloudAccounts[brand] = state
            Task { await syncCloudVehicles(brand: brand, refresh: false) }
        }
    }

    public func sendCloudCode(brand: VehicleBrand, phone: String, isRegistration: Bool = false) async {
        guard let client = cloudClients[brand] else { return }
        var state = cloudAccounts[brand] ?? CloudAccountState()
        if let retryAt = state.codeRetryAt, retryAt > Date() {
            state.errorMessage = "请稍后再获取验证码"
            cloudAccounts[brand] = state
            return
        }
        state.busy = true
        state.errorMessage = nil
        state.infoMessage = nil
        state.captchaChallenge = nil
        cloudAccounts[brand] = state
        pendingAuth[brand] = .sms(phone: phone, registration: isRegistration)

        do {
            if isRegistration {
                try await client.sendRegistrationCode(phone: phone)
            } else {
                try await client.sendCode(phone: phone)
            }
            var updated = cloudAccounts[brand] ?? CloudAccountState()
            updated.busy = false
            updated.codeRetryAt = Date().addingTimeInterval(TimeInterval(client.smsRetrySeconds))
            updated.infoMessage = "短信验证码已发送"
            cloudAccounts[brand] = updated
            pendingAuth.removeValue(forKey: brand)
        } catch let error as CloudClientError {
            handleCloudError(error, brand: brand)
        } catch {
            var updated = cloudAccounts[brand] ?? CloudAccountState()
            updated.busy = false
            updated.errorMessage = "无法发送验证码，请检查网络后重试"
            cloudAccounts[brand] = updated
        }
    }

    public func submitCloudCaptcha(brand: VehicleBrand, verifyParam: String) async -> Bool {
        guard let client = cloudClients[brand],
              let challenge = cloudAccounts[brand]?.captchaChallenge else {
            return false
        }
        var state = cloudAccounts[brand] ?? CloudAccountState()
        state.busy = true
        state.errorMessage = nil
        cloudAccounts[brand] = state

        do {
            let accepted = try await client.verifyCaptcha(challenge: challenge, verifyParam: verifyParam)
            var updated = cloudAccounts[brand] ?? CloudAccountState()
            updated.busy = false
            if accepted {
                updated.captchaChallenge = nil
                cloudAccounts[brand] = updated
                if let pending = pendingAuth[brand] {
                    switch pending {
                    case .sms(let phone, let reg):
                        await sendCloudCode(brand: brand, phone: phone, isRegistration: reg)
                    case .login(let phone, let code):
                        await loginCloud(brand: brand, phone: phone, code: code)
                    case .register(let phone, let code, let password):
                        await registerCloud(brand: brand, phone: phone, code: code, password: password)
                    }
                }
            } else {
                updated.errorMessage = "安全验证未通过，请重试"
                cloudAccounts[brand] = updated
            }
            return accepted
        } catch let error as CloudClientError {
            handleCloudError(error, brand: brand)
            return false
        } catch {
            var updated = cloudAccounts[brand] ?? CloudAccountState()
            updated.busy = false
            updated.errorMessage = "安全验证失败，请重试"
            cloudAccounts[brand] = updated
            return false
        }
    }

    public func cancelCloudCaptcha(brand: VehicleBrand) {
        pendingAuth.removeValue(forKey: brand)
        cloudAccounts[brand]?.captchaChallenge = nil
    }

    public func loginCloud(brand: VehicleBrand, phone: String, code: String) async {
        guard let client = cloudClients[brand] else { return }
        var state = cloudAccounts[brand] ?? CloudAccountState()
        state.busy = true
        state.errorMessage = nil
        state.infoMessage = nil
        cloudAccounts[brand] = state
        pendingAuth[brand] = .login(phone: phone, code: code)

        do {
            let session = try await client.login(phone: phone, code: code)
            try keychain.saveCloudSession(session, for: brand)
            cloudSessions[brand] = session
            pendingAuth.removeValue(forKey: brand)

            var updated = cloudAccounts[brand] ?? CloudAccountState()
            updated.loggedIn = true
            updated.accountDisplay = CloudMacNormalizer.maskedPhone(phone)
            updated.busy = false
            cloudAccounts[brand] = updated
            await syncCloudVehicles(brand: brand, refresh: false)
        } catch let error as CloudClientError {
            handleCloudError(error, brand: brand)
        } catch {
            var updated = cloudAccounts[brand] ?? CloudAccountState()
            updated.busy = false
            updated.errorMessage = "登录失败，请稍后重试"
            cloudAccounts[brand] = updated
        }
    }

    public func registerCloud(brand: VehicleBrand, phone: String, code: String, password: String) async {
        guard let client = cloudClients[brand] else { return }
        var state = cloudAccounts[brand] ?? CloudAccountState()
        state.busy = true
        state.errorMessage = nil
        state.infoMessage = nil
        state.registrationCompleted = false
        cloudAccounts[brand] = state
        pendingAuth[brand] = .register(phone: phone, code: code, password: password)

        do {
            if let session = try await client.register(phone: phone, code: code, password: password) {
                try keychain.saveCloudSession(session, for: brand)
                cloudSessions[brand] = session
                var updated = cloudAccounts[brand] ?? CloudAccountState()
                updated.loggedIn = true
                updated.accountDisplay = CloudMacNormalizer.maskedPhone(phone)
                updated.busy = false
                cloudAccounts[brand] = updated
                await syncCloudVehicles(brand: brand, refresh: false)
            } else {
                var updated = cloudAccounts[brand] ?? CloudAccountState()
                updated.busy = false
                updated.registrationCompleted = true
                updated.infoMessage = "注册成功，请切换到登录模式获取登录验证码"
                cloudAccounts[brand] = updated
            }
            pendingAuth.removeValue(forKey: brand)
        } catch let error as CloudClientError {
            handleCloudError(error, brand: brand)
        } catch {
            var updated = cloudAccounts[brand] ?? CloudAccountState()
            updated.busy = false
            updated.errorMessage = "注册失败，请稍后重试"
            cloudAccounts[brand] = updated
        }
    }

    public func syncCloudVehicles(brand: VehicleBrand, refresh: Bool) async {
        guard let client = cloudClients[brand], var session = cloudSessions[brand] else { return }
        var state = cloudAccounts[brand] ?? CloudAccountState()
        state.busy = true
        state.errorMessage = nil
        cloudAccounts[brand] = state

        do {
            let grants = try await client.fetchVehicles(session: &session, refresh: refresh)
            cloudSessions[brand] = session
            try? keychain.saveCloudSession(session, for: brand)

            var savedCount = 0
            var selectedProtos: [String: VehicleProtocol] = [:]
            for grant in grants {
                guard !grant.macAddress.isEmpty else { continue }
                if let creds = grant.credentials {
                    let merged = mergeCredentials(existing: keychain.readCredentials(for: grant.macAddress), incoming: creds)
                    try? keychain.saveCredentials(merged, for: grant.macAddress)
                    selectedProtos[grant.id] = merged.vehicleProtocol
                    savedCount += 1

                    if let idx = vehicles.firstIndex(where: { $0.id == grant.macAddress || $0.macAddress == grant.macAddress }) {
                        vehicles[idx].name = grant.name
                        vehicles[idx].brand = brand
                        vehicles[idx].vehicleProtocol = merged.vehicleProtocol
                    } else {
                        let newVehicle = SavedVehicle(
                            id: grant.macAddress,
                            name: grant.name,
                            macAddress: grant.macAddress,
                            brand: brand,
                            vehicleProtocol: merged.vehicleProtocol
                        )
                        vehicles.append(newVehicle)
                        if settings.selectedVehicleId.isEmpty {
                            selectVehicle(newVehicle.id)
                        }
                    }
                }
            }

            syncControlStateForSelectedVehicle()
            var updated = cloudAccounts[brand] ?? CloudAccountState()
            updated.busy = false
            updated.vehicles = grants
            updated.selectedProtocols = selectedProtos
            updated.infoMessage = grants.isEmpty ? "账号下暂无绑定车辆" : "已同步 \(grants.count) 辆车（保存 \(savedCount) 把钥匙）"
            cloudAccounts[brand] = updated
            recordEvent(title: "同步\(brand.cloudTitle)", detail: updated.infoMessage ?? "", symbol: "arrow.triangle.2.circlepath")
        } catch let error as CloudClientError {
            handleCloudError(error, brand: brand)
        } catch {
            var updated = cloudAccounts[brand] ?? CloudAccountState()
            updated.busy = false
            updated.errorMessage = "同步车辆失败，请稍后重试"
            cloudAccounts[brand] = updated
        }
    }

    public func chooseCloudProtocol(brand: VehicleBrand, grantId: String, protocol vehicleProtocol: VehicleProtocol) {
        guard let grant = cloudAccounts[brand]?.vehicles.first(where: { $0.id == grantId }),
              let creds = grant.protocolOptions[vehicleProtocol],
              !grant.macAddress.isEmpty else { return }
        let merged = mergeCredentials(existing: keychain.readCredentials(for: grant.macAddress), incoming: creds)
        try? keychain.saveCredentials(merged, for: grant.macAddress)
        cloudAccounts[brand]?.selectedProtocols[grantId] = vehicleProtocol
        if let idx = vehicles.firstIndex(where: { $0.id == grant.macAddress || $0.macAddress == grant.macAddress }) {
            vehicles[idx].vehicleProtocol = vehicleProtocol
        }
        syncControlStateForSelectedVehicle()
        showToast("已切换协议为 \(vehicleProtocol.displayName)")
    }

    public func prepareCloudBinding(brand: VehicleBrand, code: String) async {
        guard let client = cloudClients[brand], var session = cloudSessions[brand] else { return }
        var state = cloudAccounts[brand] ?? CloudAccountState()
        state.busy = true
        state.errorMessage = nil
        cloudAccounts[brand] = state

        do {
            let plan = try await client.prepareBinding(session: &session, code: code.trimmingCharacters(in: .whitespacesAndNewlines))
            cloudSessions[brand] = session
            var updated = cloudAccounts[brand] ?? CloudAccountState()
            updated.busy = false
            updated.bindingPlan = plan
            cloudAccounts[brand] = updated
        } catch let error as CloudClientError {
            handleCloudError(error, brand: brand)
        } catch {
            var updated = cloudAccounts[brand] ?? CloudAccountState()
            updated.busy = false
            updated.errorMessage = "查询车辆信息失败"
            cloudAccounts[brand] = updated
        }
    }

    public func cancelCloudBinding(brand: VehicleBrand) {
        cloudAccounts[brand]?.bindingPlan = nil
    }

    public func logoutCloud(brand: VehicleBrand) {
        keychain.deleteCloudSession(for: brand)
        cloudSessions.removeValue(forKey: brand)
        pendingAuth.removeValue(forKey: brand)
        cloudAccounts[brand] = CloudAccountState(infoMessage: "已退出账号，本机已保存的钥匙仍可离线使用")
    }

    private func mergeCredentials(existing: VehicleCredentials?, incoming: VehicleCredentials) -> VehicleCredentials {
        if incoming.k1 == nil, let k0 = incoming.k0,
           let existing, existing.vehicleProtocol == incoming.vehicleProtocol,
           existing.k0?.caseInsensitiveCompare(k0) == .orderedSame,
           let existingK1 = existing.k1,
           let merged = try? VehicleCredentials(
               protocol: incoming.vehicleProtocol,
               userId: incoming.userId,
               bluetoothKey: incoming.bluetoothKey,
               k0: k0,
               k1: existingK1,
               bindingType: incoming.bindingType
           ) {
            return merged
        }
        return incoming
    }

    private func handleCloudError(_ error: CloudClientError, brand: VehicleBrand) {
        var state = cloudAccounts[brand] ?? CloudAccountState()
        state.busy = false
        switch error {
        case .captchaRequired(let challenge):
            state.captchaChallenge = challenge
            state.infoMessage = "请先完成安全验证"
        case .failure(let message, let requiresLogin, let retryAfterSeconds):
            state.errorMessage = message
            if let seconds = retryAfterSeconds {
                state.codeRetryAt = Date().addingTimeInterval(TimeInterval(seconds))
            }
            if requiresLogin {
                keychain.deleteCloudSession(for: brand)
                cloudSessions.removeValue(forKey: brand)
                state.loggedIn = false
                state.accountDisplay = ""
                state.vehicles = []
                state.bindingPlan = nil
            }
        }
        cloudAccounts[brand] = state
    }
}
