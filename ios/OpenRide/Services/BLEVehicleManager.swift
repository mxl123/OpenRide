import CoreBluetooth
import Foundation
import OpenRideCore

/// Known BLE service UUIDs for AIMA and Yadea vehicle modules.
public enum VehicleBLEUUIDs {
    public static let aimaStandardAuth = CBUUID(string: "00007800-0000-1000-8000-00805F9B34FB")
    public static let aimaStandardControl = CBUUID(string: "00007801-0000-1000-8000-00805F9B34FB")
    public static let aimaStandardQuery = CBUUID(string: "00007802-0000-1000-8000-00805F9B34FB")
    public static let aimaStandardIoT = CBUUID(string: "00007804-0000-1000-8000-00805F9B34FB")
    public static let aimaAudioWrite = CBUUID(string: "00007001-0000-1000-8000-00805F9B34FB")
    public static let aimaAudioRead = CBUUID(string: "00007002-0000-1000-8000-00805F9B34FB")

    public static let yadeaAuthService = CBUUID(string: "E7810B92-73AE-499D-8C15-FAA9AEF0C3F2")
    public static let yadeaAuthWriteRead = CBUUID(string: "BEF8E7E0-9C21-4C9E-B632-BD58C1009F9F")
    public static let yadeaAuthNotify = CBUUID(string: "BEF8E7E1-9C21-4C9E-B632-BD58C1009F9F")

    public static let yadeaTtpControlService = CBUUID(string: "E7810BD2-73AE-499D-8C15-FAA9AEF0C3F2")
    public static let yadeaTtpControlWrite = CBUUID(string: "BEF8E821-9C21-4C9E-B632-BD58C1009F9F")
    public static let yadeaTtpStatusNotify = CBUUID(string: "BEF8E820-9C21-4C9E-B632-BD58C1009F9F")

    public static let yadeaClassicControlService = CBUUID(string: "E7810B82-73AE-499D-8C15-FAA9AEF0C3F2")
    public static let yadeaClassicControlWrite = CBUUID(string: "BEF8E7DA-9C21-4C9E-B632-BD58C1009F9F")
    public static let yadeaClassicStatusNotify = CBUUID(string: "BEF8E7DB-9C21-4C9E-B632-BD58C1009F9F")

    public static let nordicUartService = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    public static let nordicUartWrite = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    public static let nordicUartNotify = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")

    public static let knownServiceUUIDs: Set<String> = [
        "E7810B92-73AE-499D-8C15-FAA9AEF0C3F2",
        "E7810BD2-73AE-499D-8C15-FAA9AEF0C3F2",
        "E7810B82-73AE-499D-8C15-FAA9AEF0C3F2",
        "6E400001-B5A3-F393-E0A9-E50E24DCCA9E",
        "FEE7", "FFF0", "7800", "FFB0"
    ]

    public static let backgroundScanServiceUUIDs: [CBUUID] = [
        yadeaAuthService,
        yadeaTtpControlService,
        yadeaClassicControlService,
        nordicUartService,
        CBUUID(string: "FEE7"),
        CBUUID(string: "FFF0"),
        CBUUID(string: "7800"),
        CBUUID(string: "FFB0")
    ]
}

/// Manages CoreBluetooth scanning, proximity RSSI monitoring (foreground & background),
/// state restoration, peripheral retrieval, and GATT sessions.
public final class BLEVehicleManager: NSObject {
    public static let restoreIdentifier = "org.openride.ios.ble.central"

    private let queue = DispatchQueue(label: "org.openride.ios.ble", qos: .userInitiated)
    private var central: CBCentralManager!
    private var peripheralsById: [UUID: CBPeripheral] = [:]

    public var onBluetoothStateChanged: ((CBManagerState) -> Void)?
    public var onDiscoveryResults: ((UUID, DiscoveryResults) -> Void)?
    public enum RSSISource { case advertisement, connected }
    public var onMonitoredRssi: ((UUID, Int, RSSISource) -> Void)?
    public var onMonitoringConnected: ((UUID) -> Void)?
    public var onMonitoringConnectFailed: ((UUID, String) -> Void)?
    public var onMonitoredServiceUUIDs: ((UUID, [String]) -> Void)?
    public var onMonitoredPresenceLost: ((UUID) -> Void)?
    public var onConnectionChanged: ((UUID, Bool) -> Void)?

    private var monitoredPeripheralId: UUID?
    private var monitoredServiceUUIDs: [CBUUID] = []
    private var discoverySession: UUID?
    private var isDiscoveryScanning: Bool { discoverySession != nil }
    private var discoveryBuffer = DiscoveryBuffer()
    private var updateScheduled = false
    private var isMonitoringScanning = false
    private var isBackgroundMode = false
    private var controlBusy = false
    private var suppressNextDisconnectPresenceLoss = false
    private var monitoringPeripheral: CBPeripheral?
    private var monitoringRssiTimer: DispatchSourceTimer?
    private weak var activeTransport: CoreBluetoothVehicleTransport?

    public override init() {
        super.init()
        self.central = CBCentralManager(
            delegate: self,
            queue: queue,
            options: [
                CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier,
                CBCentralManagerOptionShowPowerAlertKey: true
            ]
        )
    }

    public var bluetoothState: CBManagerState {
        central.state
    }

    public func startDiscoveryScan(session: UUID) {
        queue.async { [weak self] in
            guard let self else { return }
            self.discoverySession = session
            self.discoveryBuffer = DiscoveryBuffer()
            self.updateScheduled = false
            self.updateMonitoringStrategy()
        }
    }

    public func stopDiscoveryScan() {
        queue.async { [weak self] in
            guard let self else { return }
            self.discoverySession = nil
            self.discoveryBuffer = DiscoveryBuffer()
            self.updateMonitoringStrategy()
        }
    }

    // Coalesce only the visible device list. Proximity samples bypass this buffer.
    private func enqueueDiscovery(_ item: DiscoveredPeripheral, session: UUID) {
        discoveryBuffer.update(item)
        guard !updateScheduled else { return }
        updateScheduled = true
        queue.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
            guard let self, self.discoverySession == session else { return }
            self.updateScheduled = false
            self.onDiscoveryResults?(session, self.discoveryBuffer.snapshot())
        }
    }

    public func startMonitoring(peripheralId: UUID?, serviceUUIDs: [String] = []) {
        queue.async { [weak self] in
            guard let self else { return }
            if self.monitoredPeripheralId != peripheralId {
                self.teardownMonitoringConnection(intentional: true)
                if self.monitoredPeripheralId != nil { self.monitoredServiceUUIDs = [] }
            }
            self.monitoredPeripheralId = peripheralId
            let parsed = Self.parseServiceUUIDs(serviceUUIDs)
            if !parsed.isEmpty {
                self.monitoredServiceUUIDs = parsed
            }
            self.isMonitoringScanning = (peripheralId != nil)
            self.updateMonitoringStrategy()
        }
    }

    public func stopMonitoring() {
        queue.async { [weak self] in
            guard let self else { return }
            self.teardownMonitoringConnection(intentional: true)
            self.monitoredPeripheralId = nil
            self.monitoredServiceUUIDs = []
            self.isMonitoringScanning = false
            self.updateMonitoringStrategy()
        }
    }

    public func setBackgroundMode(_ inBackground: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.isBackgroundMode != inBackground else { return }
            self.isBackgroundMode = inBackground
            if !inBackground {
                // In foreground, switch back to fast continuous advertisement scanning
                // and release any background-only RSSI monitoring connection.
                self.teardownMonitoringConnection(intentional: true)
            }
            self.updateMonitoringStrategy()
        }
    }

    private func updateMonitoringStrategy() {
        guard central.state == .poweredOn else { return }

        if !isBackgroundMode {
            if isDiscoveryScanning || isMonitoringScanning {
                central.scanForPeripherals(
                    withServices: nil,
                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
                )
            } else {
                central.stopScan()
            }
            return
        }

        // Background mode:
        // 1. iOS ignores scanForPeripherals(withServices: nil) in the background, so always pass
        //    explicit service UUIDs.
        // 2. iOS coalesces background didDiscover callbacks (ignoring AllowDuplicatesKey), and some
        //    vehicles do not advertise service UUIDs. Maintaining a pending central.connect(peripheral)
        //    lets iOS wake the app on connection. Timers alone cannot wake a suspended app.
        if isMonitoringScanning, let targetId = monitoredPeripheralId {
            let scanServices = monitoredServiceUUIDs.isEmpty
                ? VehicleBLEUUIDs.backgroundScanServiceUUIDs
                : monitoredServiceUUIDs
            central.scanForPeripherals(withServices: scanServices, options: nil)

            if !controlBusy, let peripheral = retrievePeripheralLocked(identifier: targetId) {
                monitoringPeripheral = peripheral
                if peripheral.state == .connected {
                    startMonitoringRssiTimer(for: peripheral)
                } else if peripheral.state == .disconnected {
                    central.connect(peripheral, options: nil)
                }
            }
        } else {
            central.stopScan()
            teardownMonitoringConnection(intentional: true)
        }
    }

    private func startMonitoringRssiTimer(for peripheral: CBPeripheral) {
        // Restoration, didConnect and a settings refresh can observe the same connection.
        guard monitoringRssiTimer == nil else { return }
        suppressNextDisconnectPresenceLoss = false
        monitoringPeripheral = peripheral
        peripheral.delegate = self
        onMonitoringConnected?(peripheral.identifier)
        peripheral.readRSSI()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(900), repeating: .milliseconds(900), leeway: .milliseconds(150))
        timer.setEventHandler { [weak self, weak peripheral] in
            guard let self, let peripheral else { return }
            guard self.isBackgroundMode,
                  self.isMonitoringScanning,
                  !self.controlBusy,
                  peripheral.identifier == self.monitoredPeripheralId,
                  peripheral.state == .connected else {
                self.stopMonitoringRssiTimer()
                return
            }
            peripheral.readRSSI()
        }
        monitoringRssiTimer = timer
        timer.resume()
    }

    enum SamplingInterval: Int {
        case approaching = 500
        case normal = 900
        case waitingForDeparture = 2_000
    }

    func setSamplingInterval(_ rate: SamplingInterval, for peripheralId: UUID) {
        queue.async { [weak self] in
            guard let self, self.monitoringPeripheral?.identifier == peripheralId,
                  let timer = self.monitoringRssiTimer else { return }
            let interval = DispatchTimeInterval.milliseconds(rate.rawValue)
            timer.schedule(deadline: .now() + interval, repeating: interval,
                           leeway: .milliseconds(rate == .approaching ? 80 : 150))
        }
    }

    private func stopMonitoringRssiTimer() {
        monitoringRssiTimer?.cancel()
        monitoringRssiTimer = nil
    }

    private func teardownMonitoringConnection(intentional: Bool) {
        stopMonitoringRssiTimer()
        if !controlBusy,
           let peripheral = monitoringPeripheral,
           peripheral.state == .connected || peripheral.state == .connecting {
            if intentional {
                suppressNextDisconnectPresenceLoss = true
            }
            central.cancelPeripheralConnection(peripheral)
        }
        monitoringPeripheral = nil
    }

    private func retrievePeripheralLocked(identifier: UUID) -> CBPeripheral? {
        if let cached = peripheralsById[identifier] {
            return cached
        }
        if let retrieved = central.retrievePeripherals(withIdentifiers: [identifier]).first {
            peripheralsById[identifier] = retrieved
            return retrieved
        }
        return nil
    }

    public func retrievePeripheral(identifier: UUID) -> CBPeripheral? {
        queue.sync {
            retrievePeripheralLocked(identifier: identifier)
        }
    }

    public func makeTransport(
        peripheralId: UUID,
        protocol vehicleProtocol: VehicleProtocol
    ) throws -> CoreBluetoothVehicleTransport {
        return try queue.sync {
            guard let peripheral = retrievePeripheralLocked(identifier: peripheralId) else {
                throw OpenRideError.invalidState("未找到该车辆的蓝牙设备，请在车辆附近重新扫描配对")
            }
            stopMonitoringRssiTimer()
            controlBusy = true

            let transport = CoreBluetoothVehicleTransport(
                central: central,
                peripheral: peripheral,
                protocol: vehicleProtocol,
                queue: queue,
                onConnectionChanged: { [weak self] connected in
                    self?.onConnectionChanged?(peripheralId, connected)
                },
                onClosed: { [weak self] closedTransport in
                    guard let self else { return }
                    guard self.activeTransport == nil || self.activeTransport === closedTransport else { return }
                    self.activeTransport = nil
                    self.controlBusy = false
                    // If cancellation is pending, didDisconnect will re-arm monitoring.
                    // Otherwise submit the request before the control background task ends.
                    self.suppressNextDisconnectPresenceLoss = true
                    if self.isBackgroundMode && self.isMonitoringScanning && peripheral.state == .disconnected {
                        self.updateMonitoringStrategy()
                    }
                }
            )
            self.activeTransport = transport
            return transport
        }
    }

    public func cancelActiveTransport() {
        queue.async { [weak self] in
            self?.activeTransport?.cancel()
        }
    }

    private static func parseServiceUUIDs(_ raw: [String]) -> [CBUUID] {
        var result: [CBUUID] = []
        var seen = Set<String>()
        for entry in raw {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
            let isHex4Or8 = (trimmed.count == 4 || trimmed.count == 8)
                && trimmed.allSatisfy { $0.isHexDigit }
            let isFullUUID = UUID(uuidString: trimmed) != nil
            guard isHex4Or8 || isFullUUID else { continue }
            seen.insert(trimmed)
            result.append(CBUUID(string: trimmed))
        }
        return result
    }

    /// Attempts to extract a 6-byte MAC address embedded in manufacturer advertising data.
    private static func inferMacAddress(from manufacturerData: Data?) -> String? {
        guard let data = manufacturerData, data.count >= 8 else { return nil }
        // Common BLE vehicle beacons place 6-byte MAC right after 2-byte company ID
        let candidate = data.subdata(in: 2..<8)
        let hex = candidate.map { String(format: "%02X", $0) }.joined(separator: ":")
        return CloudMacNormalizer.normalizeMac(hex)
    }

    private static func looksLikeVehicle(name: String, serviceUUIDs: [String]) -> Bool {
        let lower = name.lowercased()
        if lower.contains("aima") || lower.contains("yadea") || lower.contains("am_")
            || lower.contains("yd_") || lower.contains("yd-") || lower.contains("爱玛") || lower.contains("雅迪") {
            return true
        }
        for uuid in serviceUUIDs {
            if VehicleBLEUUIDs.knownServiceUUIDs.contains(uuid.uppercased()) {
                return true
            }
        }
        return false
    }
}

extension BLEVehicleManager: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        onBluetoothStateChanged?(central.state)
        if central.state == .poweredOn {
            updateMonitoringStrategy()
        } else {
            stopMonitoringRssiTimer()
            activeTransport?.handleDisconnect(error: OpenRideError.invalidState("蓝牙未开启"))
        }
    }

    public func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        if let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] {
            for peripheral in restored {
                peripheralsById[peripheral.identifier] = peripheral
                // The target may not be loaded yet. Keep the restored link in the cache
                // so selecting the initial target doesn't cancel it as an old connection.
                if peripheral.identifier == monitoredPeripheralId {
                    monitoringPeripheral = peripheral
                }
            }
        }
        if let restoredServices = dict[CBCentralManagerRestoredStateScanServicesKey] as? [CBUUID],
           !restoredServices.isEmpty,
           monitoredServiceUUIDs.isEmpty {
            monitoredServiceUUIDs = restoredServices
        }
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rssiValue = RSSI.intValue
        guard isDiscoveryScanning || peripheral.identifier == monitoredPeripheralId else { return }
        guard (-127 ... -1).contains(rssiValue) else { return }
        peripheralsById[peripheral.identifier] = peripheral

        let serviceUUIDs = ((advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? [])
            .map { $0.uuidString }

        if let monitoredId = monitoredPeripheralId, peripheral.identifier == monitoredId {
            if !serviceUUIDs.isEmpty {
                let parsed = Self.parseServiceUUIDs(serviceUUIDs)
                if !parsed.isEmpty && parsed != monitoredServiceUUIDs {
                    monitoredServiceUUIDs = parsed
                    onMonitoredServiceUUIDs?(peripheral.identifier, serviceUUIDs)
                }
            }
            // A coalesced advertisement must not interrupt a run of connected reads.
            if monitoringRssiTimer == nil {
                onMonitoredRssi?(peripheral.identifier, rssiValue, .advertisement)
            }

            if isBackgroundMode && !controlBusy && peripheral.state == .disconnected {
                monitoringPeripheral = peripheral
                central.connect(peripheral, options: nil)
            }
        }

        if let session = discoverySession {
            let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
                ?? peripheral.name
                ?? ""
            let isLikely = Self.looksLikeVehicle(name: localName, serviceUUIDs: serviceUUIDs)

            // Skip unnamed devices that don't advertise any known vehicle services
            guard !localName.isEmpty || isLikely else { return }

            let mfgData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
            let inferredMac = Self.inferMacAddress(from: mfgData)
            let discovered = DiscoveredPeripheral(
                id: peripheral.identifier,
                name: localName.isEmpty ? "未知车辆设备" : localName,
                rssi: rssiValue,
                inferredMac: inferredMac,
                advertisedServiceUUIDs: serviceUUIDs,
                isLikelyVehicle: isLikely,
                lastSeen: Date()
            )
            enqueueDiscovery(discovered, session: session)
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        if controlBusy {
            activeTransport?.handleConnect(peripheral: peripheral)
            return
        }
        if isBackgroundMode && isMonitoringScanning && peripheral.identifier == monitoredPeripheralId {
            startMonitoringRssiTimer(for: peripheral)
        }
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if controlBusy {
            activeTransport?.handleConnectFailure(peripheral: peripheral, error: error)
            return
        }
        if isBackgroundMode && isMonitoringScanning && peripheral.identifier == monitoredPeripheralId {
            onMonitoringConnectFailed?(peripheral.identifier, error?.localizedDescription ?? "连接失败")
            if central.state == .poweredOn {
                central.connect(peripheral, options: [CBConnectPeripheralOptionStartDelayKey: 2])
            }
        }
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if controlBusy {
            activeTransport?.handleDisconnect(error: error ?? OpenRideError.invalidState("车辆蓝牙连接已断开"))
            return
        }
        if peripheral.identifier == monitoredPeripheralId {
            stopMonitoringRssiTimer()
            let wasIntentional = suppressNextDisconnectPresenceLoss
            suppressNextDisconnectPresenceLoss = false
            if !wasIntentional {
                onMonitoredPresenceLost?(peripheral.identifier)
            }
            if isBackgroundMode && isMonitoringScanning {
                monitoringPeripheral = peripheral
                central.connect(peripheral, options: nil)
            }
        }
    }
}

extension BLEVehicleManager: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard error == nil,
              isBackgroundMode, monitoringRssiTimer != nil,
              !controlBusy,
              peripheral.identifier == monitoredPeripheralId else {
            return
        }
        let rssiValue = RSSI.intValue
        guard (-127 ... -1).contains(rssiValue) else { return }
        onMonitoredRssi?(peripheral.identifier, rssiValue, .connected)
    }
}

// MARK: - CoreBluetooth Synchronous VehicleTransport

/// Bridges CoreBluetooth delegate callbacks to OpenRideCore's synchronous `VehicleTransport` interface.
/// All calls must happen on a background thread (never on the BLE queue or MainActor).
public final class CoreBluetoothVehicleTransport: NSObject, VehicleTransport {
    private let central: CBCentralManager
    private let peripheral: CBPeripheral
    private let vehicleProtocol: VehicleProtocol
    private let queue: DispatchQueue
    private let onConnectionChanged: (Bool) -> Void
    private let onClosed: ((CoreBluetoothVehicleTransport) -> Void)?

    private let stateLock = NSLock()
    private var cancelled = false
    private var didNotifyClosed = false
    private var ready = false
    private var isConnected = false

    private var reader: CBCharacteristic?
    private var writer: CBCharacteristic?
    private var channels: [Int: CBCharacteristic] = [:]
    private var writers: [Int: CBCharacteristic] = [:]

    private var connectWaiter: DispatchSemaphore?
    private var connectError: Error?

    private var servicesWaiter: DispatchSemaphore?
    private var servicesError: Error?

    private var charsWaiter: DispatchSemaphore?
    private var charsRemaining = 0
    private var charsError: Error?

    private var notifyWaiter: DispatchSemaphore?
    private var notifyError: Error?

    private var writeWaiter: DispatchSemaphore?
    private var writeError: Error?

    private var readValueWaiter: DispatchSemaphore?
    private var readValueResult: Result<Data, Error>?

    private let inboxCondition = NSCondition()
    private var inbox: [Result<Data, Error>] = []

    private var isStandard: Bool { vehicleProtocol == .standard || vehicleProtocol == .standard21 }
    private var isYadea: Bool { vehicleProtocol.brand == .yadea }

    init(
        central: CBCentralManager,
        peripheral: CBPeripheral,
        protocol vehicleProtocol: VehicleProtocol,
        queue: DispatchQueue,
        onConnectionChanged: @escaping (Bool) -> Void,
        onClosed: ((CoreBluetoothVehicleTransport) -> Void)? = nil
    ) {
        self.central = central
        self.peripheral = peripheral
        self.vehicleProtocol = vehicleProtocol
        self.queue = queue
        self.onConnectionChanged = onConnectionChanged
        self.onClosed = onClosed
        super.init()
    }

    private func checkActive() throws {
        stateLock.lock()
        let isCancelled = cancelled
        stateLock.unlock()
        if isCancelled { throw OpenRideError.cancelled }
    }

    public func cancel() {
        stateLock.lock()
        cancelled = true
        stateLock.unlock()
        failAllWaiters(with: OpenRideError.cancelled)
        close()
    }

    public func connect() throws {
        try checkActive()
        guard central.state == .poweredOn else {
            throw OpenRideError.invalidState("请先开启 iPhone 蓝牙并授予应用蓝牙权限")
        }
        discardResponses()

        if ready && isConnected {
            if isStandard || isYadea {
                try selectChannel(0)
            }
            return
        }

        peripheral.delegate = self

        // 1. Connect
        if peripheral.state != .connected {
            let sem = DispatchSemaphore(value: 0)
            stateLock.lock()
            connectWaiter = sem
            connectError = nil
            stateLock.unlock()

            queue.async { [weak self] in
                guard let self else { return }
                self.central.connect(self.peripheral, options: nil)
            }
            if sem.wait(timeout: .now() + .seconds(8)) == .timedOut {
                close()
                throw OpenRideError.timeout("连接车辆蓝牙超时，请确认在车辆附近")
            }
            if let error = connectError {
                close()
                throw error
            }
        }
        isConnected = true
        onConnectionChanged(true)

        // 2. Discover services
        let svcSem = DispatchSemaphore(value: 0)
        stateLock.lock()
        servicesWaiter = svcSem
        servicesError = nil
        stateLock.unlock()

        queue.async { [weak self] in
            self?.peripheral.discoverServices(nil)
        }
        if svcSem.wait(timeout: .now() + .seconds(6)) == .timedOut {
            close()
            throw OpenRideError.timeout("发现车辆蓝牙服务超时")
        }
        if let error = servicesError {
            close()
            throw error
        }

        guard let services = peripheral.services, !services.isEmpty else {
            close()
            throw OpenRideError.invalidState("未发现任何车辆蓝牙服务")
        }

        // 3. Discover characteristics for all services
        let charSem = DispatchSemaphore(value: 0)
        stateLock.lock()
        charsWaiter = charSem
        charsRemaining = services.count
        charsError = nil
        stateLock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            for service in services {
                self.peripheral.discoverCharacteristics(nil, for: service)
            }
        }
        if charSem.wait(timeout: .now() + .seconds(6)) == .timedOut {
            close()
            throw OpenRideError.timeout("发现车辆蓝牙特征超时")
        }
        if let error = charsError {
            close()
            throw error
        }

        // 4. Bind characteristics per protocol
        channels.removeAll()
        writers.removeAll()
        let subscriptions: [CBCharacteristic]

        if isYadea {
            func findChar(service: CBUUID, char: CBUUID) throws -> CBCharacteristic {
                guard let svc = services.first(where: { $0.uuid == service }),
                      let found = svc.characteristics?.first(where: { $0.uuid == char }) else {
                    throw OpenRideError.invalidState("未找到匹配的雅迪蓝牙特征，请检查协议类型")
                }
                return found
            }

            if vehicleProtocol == .yadeaScooter {
                channels[0] = try findChar(service: VehicleBLEUUIDs.nordicUartService, char: VehicleBLEUUIDs.nordicUartNotify)
                writers[0] = try findChar(service: VehicleBLEUUIDs.nordicUartService, char: VehicleBLEUUIDs.nordicUartWrite)
            } else {
                let classic = vehicleProtocol == .yadeaClassic
                let ctrlSvc = classic ? VehicleBLEUUIDs.yadeaClassicControlService : VehicleBLEUUIDs.yadeaTtpControlService
                let ctrlNotify = classic ? VehicleBLEUUIDs.yadeaClassicStatusNotify : VehicleBLEUUIDs.yadeaTtpStatusNotify
                let ctrlWrite = classic ? VehicleBLEUUIDs.yadeaClassicControlWrite : VehicleBLEUUIDs.yadeaTtpControlWrite

                channels[0] = try findChar(service: VehicleBLEUUIDs.yadeaAuthService, char: VehicleBLEUUIDs.yadeaAuthNotify)
                writers[0] = try findChar(service: VehicleBLEUUIDs.yadeaAuthService, char: VehicleBLEUUIDs.yadeaAuthWriteRead)
                channels[1] = try findChar(service: ctrlSvc, char: ctrlNotify)
                writers[1] = try findChar(service: ctrlSvc, char: ctrlWrite)
            }
            subscriptions = Array(channels.values)
            try selectChannel(0)
        } else if isStandard {
            let matchingServices = services.filter { svc in
                let chars = svc.characteristics ?? []
                return chars.contains { $0.uuid == VehicleBLEUUIDs.aimaStandardAuth }
                    && chars.contains { $0.uuid == VehicleBLEUUIDs.aimaStandardControl }
                    && chars.contains { $0.uuid == VehicleBLEUUIDs.aimaStandardQuery }
            }
            guard matchingServices.count == 1, let stdSvc = matchingServices.first, let chars = stdSvc.characteristics else {
                close()
                throw OpenRideError.invalidState("未找到兼容的爱玛标准协议服务，请检查车辆协议类型")
            }
            channels[0] = chars.first { $0.uuid == VehicleBLEUUIDs.aimaStandardAuth }
            channels[1] = chars.first { $0.uuid == VehicleBLEUUIDs.aimaStandardControl }
            channels[2] = chars.first { $0.uuid == VehicleBLEUUIDs.aimaStandardQuery }
            if let iot = chars.first(where: { $0.uuid == VehicleBLEUUIDs.aimaStandardIoT }),
               iot.properties.contains(.notify) || iot.properties.contains(.indicate) {
                channels[4] = iot
            }
            let allChars = services.flatMap { $0.characteristics ?? [] }
            if let audioW = allChars.first(where: { $0.uuid == VehicleBLEUUIDs.aimaAudioWrite }),
               let audioR = allChars.first(where: { $0.uuid == VehicleBLEUUIDs.aimaAudioRead }) {
                channels[3] = audioR
                writers[3] = audioW
            }
            subscriptions = Array(channels.values)
            try selectChannel(0)
        } else {
            var matchedPair: (CBCharacteristic, CBCharacteristic)?
            for svc in services {
                let chars = svc.characteristics ?? []
                let notifyChars = chars.filter { $0.uuid.uuidString.lowercased().contains("adb1") }
                let writeChars = chars.filter { $0.uuid.uuidString.lowercased().contains("adb2") }
                if notifyChars.count == 1, writeChars.count == 1 {
                    matchedPair = (notifyChars[0], writeChars[0])
                    break
                }
            }
            guard let pair = matchedPair else {
                close()
                throw OpenRideError.invalidState("未找到兼容的爱玛 V1/V2 蓝牙服务，请检查协议类型")
            }
            reader = pair.0
            writer = pair.1
            subscriptions = [pair.0]
        }

        // 5. Subscribe to notifications/indications
        for char in subscriptions {
            guard char.properties.contains(.notify) || char.properties.contains(.indicate) else {
                close()
                throw OpenRideError.invalidState("车辆缺少应答通知特征")
            }
            let nSem = DispatchSemaphore(value: 0)
            stateLock.lock()
            notifyWaiter = nSem
            notifyError = nil
            stateLock.unlock()

            queue.async { [weak self] in
                self?.peripheral.setNotifyValue(true, for: char)
            }
            if nSem.wait(timeout: .now() + .seconds(5)) == .timedOut {
                close()
                throw OpenRideError.timeout("订阅车辆通知超时")
            }
            if let error = notifyError {
                close()
                throw error
            }
        }

        ready = true
    }

    public func selectChannel(_ channel: Int) throws {
        guard (isStandard || isYadea), let readChar = channels[channel] else {
            throw OpenRideError.invalidArgument("不支持的蓝牙通道 \(channel)")
        }
        stateLock.lock()
        reader = readChar
        writer = writers[channel] ?? readChar
        stateLock.unlock()
    }

    public func write(_ packet: Data) throws {
        try checkActive()
        stateLock.lock()
        let writeChar = writer
        stateLock.unlock()
        guard let characteristic = writeChar else {
            throw OpenRideError.invalidState("车辆写入特征未就绪")
        }
        let withResponse = characteristic.properties.contains(.write)
        let writeType: CBCharacteristicWriteType = withResponse ? .withResponse : .withoutResponse

        if withResponse {
            let sem = DispatchSemaphore(value: 0)
            stateLock.lock()
            writeWaiter = sem
            writeError = nil
            stateLock.unlock()

            queue.async { [weak self] in
                self?.peripheral.writeValue(packet, for: characteristic, type: writeType)
            }
            if sem.wait(timeout: .now() + .seconds(5)) == .timedOut {
                throw OpenRideError.timeout("写入车辆蓝牙指令超时")
            }
            if let error = writeError {
                throw error
            }
        } else {
            queue.sync {
                peripheral.writeValue(packet, for: characteristic, type: .withoutResponse)
            }
        }
    }

    public func read(timeoutMs: Int64) throws -> Data {
        try checkActive()
        inboxCondition.lock()
        defer { inboxCondition.unlock() }

        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while inbox.isEmpty {
            if !inboxCondition.wait(until: deadline) {
                throw OpenRideError.timeout("车辆应答超时")
            }
        }
        let next = inbox.removeFirst()
        return try next.get()
    }

    public func readValue() throws -> Data {
        try checkActive()
        stateLock.lock()
        let targetChar = writer
        stateLock.unlock()
        guard let characteristic = targetChar, characteristic.properties.contains(.read) else {
            throw OpenRideError.invalidState("车辆缺少认证读取特征")
        }

        let sem = DispatchSemaphore(value: 0)
        stateLock.lock()
        readValueWaiter = sem
        readValueResult = nil
        stateLock.unlock()

        queue.async { [weak self] in
            self?.peripheral.readValue(for: characteristic)
        }
        if sem.wait(timeout: .now() + .seconds(5)) == .timedOut {
            throw OpenRideError.timeout("读取车辆认证特征超时")
        }
        guard let result = readValueResult else {
            throw OpenRideError.invalidState("未读取到车辆认证数据")
        }
        return try result.get()
    }

    public func discardResponses() {
        inboxCondition.lock()
        inbox.removeAll()
        inboxCondition.unlock()
    }

    public func close() {
        ready = false
        if isConnected {
            isConnected = false
            onConnectionChanged(false)
        }
        discardResponses()

        stateLock.lock()
        let shouldNotify = !didNotifyClosed
        didNotifyClosed = true
        stateLock.unlock()

        guard shouldNotify else { return }
        let closedCallback = onClosed
        let centralRef = central
        let peripheralRef = peripheral
        queue.async {
            if peripheralRef.state == .connected || peripheralRef.state == .connecting {
                centralRef.cancelPeripheralConnection(peripheralRef)
            }
            closedCallback?(self)
        }
    }

    // MARK: - Central Delegate Forwarding

    func handleConnect(peripheral: CBPeripheral) {
        guard peripheral.identifier == self.peripheral.identifier else { return }
        stateLock.lock()
        let sem = connectWaiter
        connectWaiter = nil
        stateLock.unlock()
        sem?.signal()
    }

    func handleConnectFailure(peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == self.peripheral.identifier else { return }
        stateLock.lock()
        connectError = error ?? OpenRideError.invalidState("蓝牙连接失败")
        let sem = connectWaiter
        connectWaiter = nil
        stateLock.unlock()
        sem?.signal()
    }

    func handleDisconnect(error: Error) {
        ready = false
        if isConnected {
            isConnected = false
            onConnectionChanged(false)
        }
        failAllWaiters(with: error)
    }

    private func failAllWaiters(with error: Error) {
        stateLock.lock()
        connectError = error
        servicesError = error
        charsError = error
        notifyError = error
        writeError = error
        readValueResult = .failure(error)

        let waiters = [connectWaiter, servicesWaiter, charsWaiter, notifyWaiter, writeWaiter, readValueWaiter]
        connectWaiter = nil
        servicesWaiter = nil
        charsWaiter = nil
        notifyWaiter = nil
        writeWaiter = nil
        readValueWaiter = nil
        stateLock.unlock()

        for waiter in waiters {
            waiter?.signal()
        }

        inboxCondition.lock()
        inbox.append(.failure(error))
        inboxCondition.signal()
        inboxCondition.unlock()
    }
}

extension CoreBluetoothVehicleTransport: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        stateLock.lock()
        servicesError = error
        let sem = servicesWaiter
        servicesWaiter = nil
        stateLock.unlock()
        sem?.signal()
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        stateLock.lock()
        if let error, charsError == nil {
            charsError = error
        }
        charsRemaining -= 1
        let sem = charsRemaining <= 0 ? charsWaiter : nil
        if charsRemaining <= 0 { charsWaiter = nil }
        stateLock.unlock()
        sem?.signal()
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        stateLock.lock()
        notifyError = error
        let sem = notifyWaiter
        notifyWaiter = nil
        stateLock.unlock()
        sem?.signal()
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        stateLock.lock()
        writeError = error
        let sem = writeWaiter
        writeWaiter = nil
        stateLock.unlock()
        sem?.signal()
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        stateLock.lock()
        let pendingRead = readValueWaiter
        let currentReader = reader
        let currentWriter = writer
        stateLock.unlock()

        if let pendingRead, characteristic.uuid == currentWriter?.uuid {
            stateLock.lock()
            if let error {
                readValueResult = .failure(error)
            } else {
                readValueResult = .success(characteristic.value ?? Data())
            }
            readValueWaiter = nil
            stateLock.unlock()
            pendingRead.signal()
            return
        }

        guard characteristic.uuid == currentReader?.uuid else { return }
        if let error {
            inboxCondition.lock()
            inbox.append(.failure(error))
            inboxCondition.signal()
            inboxCondition.unlock()
            return
        }
        guard let value = characteristic.value, !value.isEmpty else { return }
        inboxCondition.lock()
        if inbox.count >= 64 {
            inbox.removeAll()
            inbox.append(.failure(OpenRideError.invalidState("车辆应答过多，请重新连接")))
        } else {
            inbox.append(.success(value))
        }
        inboxCondition.signal()
        inboxCondition.unlock()
    }
}
