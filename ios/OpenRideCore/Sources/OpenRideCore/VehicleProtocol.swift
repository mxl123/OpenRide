import Foundation

public enum VehicleBrand: String, Codable, CaseIterable, Sendable, Identifiable {
    case aima = "AIMA"
    case yadea = "YADEA"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .aima: return "爱玛"
        case .yadea: return "雅迪"
        }
    }

    public var cloudTitle: String {
        switch self {
        case .aima: return "爱玛出行"
        case .yadea: return "雅迪智行"
        }
    }
}

public enum VehicleProtocol: String, Codable, CaseIterable, Sendable, Identifiable {
    case v1 = "V1"
    case v2 = "V2"
    case v3Bind = "V3_BIND"
    case standard = "STANDARD"
    case standard21 = "STANDARD_2_1"
    case yadeaTtp = "YADEA_TTP"
    case yadeaClassic = "YADEA_CLASSIC"
    case yadeaScooter = "YADEA_SCOOTER"
    case yadeaScooterTtp = "YADEA_SCOOTER_TTP"

    public var id: String { rawValue }

    public var brand: VehicleBrand {
        switch self {
        case .v1, .v2, .v3Bind, .standard, .standard21:
            return .aima
        case .yadeaTtp, .yadeaClassic, .yadeaScooter, .yadeaScooterTtp:
            return .yadea
        }
    }

    public var supportsPowerControl: Bool {
        self != .yadeaScooter && self != .yadeaScooterTtp
    }

    public var supportsFind: Bool {
        self != .yadeaScooter && self != .yadeaScooterTtp
    }

    public var displayName: String {
        switch self {
        case .standard: return "爱玛标准协议"
        case .standard21: return "爱玛标准协议 2.1"
        case .v1: return "爱玛 V1"
        case .v2: return "爱玛 V2"
        case .v3Bind: return "爱玛 V3Bind"
        case .yadeaTtp: return "雅迪 TTP"
        case .yadeaClassic: return "雅迪 Classic"
        case .yadeaScooter: return "雅迪踏板车 UART"
        case .yadeaScooterTtp: return "雅迪踏板车 TTP"
        }
    }

    public static func parse(_ raw: String) -> VehicleProtocol? {
        switch raw.uppercased() {
        case "1", "V1": return .v1
        case "2", "V2": return .v2
        case "3", "V3_BIND": return .v3Bind
        case "STANDARD": return .standard
        case "STANDARD_2_1": return .standard21
        case "YADEA_TTP": return .yadeaTtp
        case "YADEA_CLASSIC": return .yadeaClassic
        case "YADEA_SCOOTER": return .yadeaScooter
        case "YADEA_SCOOTER_TTP": return .yadeaScooterTtp
        default: return nil
        }
    }
}

public struct VehicleCredentials: Equatable, Codable, Sendable, CustomStringConvertible {
    public let vehicleProtocol: VehicleProtocol
    public let userId: String
    public let bluetoothKey: String
    public let k0: String?
    public let k1: String?
    public let bindingType: Int

    public init(
        protocol vehicleProtocol: VehicleProtocol,
        userId: String = "",
        bluetoothKey: String = "",
        k0: String? = nil,
        k1: String? = nil,
        bindingType: Int = 1
    ) throws {
        switch vehicleProtocol {
        case .yadeaClassic, .yadeaScooter:
            guard userId.isEmpty, bluetoothKey.isEmpty, k0 == nil, k1 == nil else {
                throw OpenRideError.invalidArgument("该协议仅使用车辆蓝牙地址，不需要额外密钥")
            }
        case .yadeaTtp, .yadeaScooterTtp:
            let tokenData = try OpenRideCrypto.fromHex(bluetoothKey)
            guard tokenData.count == 16 else {
                throw OpenRideError.invalidArgument("雅迪车主令牌必须为 16 字节（32 位十六进制）")
            }
            guard (0...7).contains(bindingType) else {
                throw OpenRideError.invalidArgument("雅迪绑定类型无效（应为 0–7）")
            }
        case .standard, .standard21:
            guard k0 != nil || k1 != nil else {
                throw OpenRideError.invalidArgument("爱玛标准协议需要 K0 或 K1 密钥")
            }
            for keyHex in [k0, k1].compactMap({ $0 }) {
                let bytes = try OpenRideCrypto.fromHex(keyHex)
                guard bytes.count == 16 else {
                    throw OpenRideError.invalidArgument("车辆密钥必须为 16 字节（32 位十六进制）")
                }
            }
        case .v1, .v2, .v3Bind:
            guard userId.utf8.count == 32 else {
                throw OpenRideError.invalidArgument("用户 UUID 必须为 32 个 UTF-8 字节")
            }
            guard (16...128).contains(bluetoothKey.utf8.count) else {
                throw OpenRideError.invalidArgument("蓝牙钥匙长度须为 16–128 字节")
            }
        }

        self.vehicleProtocol = vehicleProtocol
        self.userId = userId
        self.bluetoothKey = bluetoothKey
        self.k0 = k0
        self.k1 = k1
        self.bindingType = bindingType
    }

    public var description: String {
        "VehicleCredentials(protocol=\(vehicleProtocol.rawValue))"
    }
}

public enum VehicleDriverResult: String, Equatable, Sendable {
    case confirmed
    case sent
    case unavailable
    case notAuthorized
    case failed
}

public protocol VehicleTransport: AnyObject {
    func connect() throws
    func write(_ packet: Data) throws
    func read(timeoutMs: Int64) throws -> Data
    func readValue() throws -> Data
    func selectChannel(_ channel: Int) throws
    func discardResponses()
    func close()
}

public extension VehicleTransport {
    func readValue() throws -> Data {
        throw OpenRideError.unsupported("Characteristic reading is unavailable")
    }

    func selectChannel(_ channel: Int) throws {
        guard channel == 0 else {
            throw OpenRideError.invalidArgument("Unsupported channel \(channel)")
        }
    }

    func discardResponses() {}
}

public protocol VehicleDriver: AnyObject {
    var supportsUnlock: Bool { get }
    var isAuthorized: Bool { get }
    var isLocked: Bool? { get }
    func unlock() -> VehicleDriverResult
}

public protocol AuthenticatedVehicleDriver: VehicleDriver {
    var isPowered: Bool? { get }
    func authenticate() throws
    func queryState() throws
    func lock() -> VehicleDriverResult
    func power(_ enabled: Bool) -> VehicleDriverResult
    func find() -> VehicleDriverResult
    func close()
}

public protocol ConfigurableVehicleDriver: AuthenticatedVehicleDriver {
    func setFeature(_ feature: VehicleFeature, value: Int) throws -> FeatureValue
    func readFeature(_ feature: VehicleFeature) throws -> FeatureValue
}

public final class UnavailableVehicle: VehicleDriver {
    public init() {}
    public let supportsUnlock = false
    public let isAuthorized = false
    public let isLocked: Bool? = nil
    public func unlock() -> VehicleDriverResult { .unavailable }
}

public final class DemoVehicle: VehicleDriver {
    public init() {}
    public let supportsUnlock = true
    public let isAuthorized = true
    public private(set) var locked = true
    public var isLocked: Bool? { locked }
    public private(set) var unlockCount = 0

    public func unlock() -> VehicleDriverResult {
        locked = false
        unlockCount += 1
        return .confirmed
    }

    public func lock() {
        locked = true
    }
}

/// A fresh automatic attempt requires an observed departure; loss of signal does not rearm.
public final class AutoUnlockController {
    public enum Outcome: Equatable, Sendable {
        case ignored
        case unavailable
        case notAuthorized
        case cooldown
        case confirmed
        case sent
        case failed
    }

    private let driver: VehicleDriver
    private var cooldownMs: Int64
    public var enabled = false
    private var attempted = false
    private var lastAttempt: Int64?
    private var clock: Int64 = -1

    public init(driver: VehicleDriver, cooldownMs: Int64 = 60_000) {
        precondition(cooldownMs >= 0)
        self.driver = driver
        self.cooldownMs = cooldownMs
    }

    public func reconfigureCooldown(_ value: Int64) {
        precondition(value >= 0)
        cooldownMs = value
    }

    public func onEvent(_ event: ProximityEvent, now: Int64) -> Outcome {
        precondition(now >= 0 && now >= clock)
        clock = now
        if event == .away {
            attempted = false
            return .ignored
        }
        if event != .near || !enabled || attempted {
            return .ignored
        }
        attempted = true
        if !driver.supportsUnlock { return .unavailable }
        if !driver.isAuthorized { return .notAuthorized }
        if driver.isLocked != true { return .ignored }
        if let lastAttempt, now - lastAttempt < cooldownMs { return .cooldown }
        self.lastAttempt = now
        switch driver.unlock() {
        case .confirmed: return .confirmed
        case .sent: return .sent
        case .unavailable: return .unavailable
        case .notAuthorized: return .notAuthorized
        case .failed: return .failed
        }
    }

    public func suppressCurrentApproach() {
        attempted = true
    }
}

/// Deterministic, isolated simulation used by Demo Mode and unit tests.
public final class DemoSession {
    private let engine: ProximityEngine
    private let driver = DemoVehicle()
    private let controller: AutoUnlockController

    public init(config: ProximityConfig = ProximityConfig(), cooldownMs: Int64 = 60_000) {
        self.engine = ProximityEngine(initialConfig: config)
        self.controller = AutoUnlockController(driver: driver, cooldownMs: cooldownMs)
    }

    public var autoUnlock: Bool {
        get { controller.enabled }
        set { controller.enabled = newValue }
    }

    public var locked: Bool { driver.locked }
    public var state: ProximityState { engine.state }
    public var signal: Int? { engine.signal }

    @discardableResult
    public func sample(rssi: Int, now: Int64) -> AutoUnlockController.Outcome {
        controller.onEvent(engine.sample(rssi: rssi, now: now), now: now)
    }

    @discardableResult
    public func tick(now: Int64) -> AutoUnlockController.Outcome {
        controller.onEvent(engine.tick(now: now), now: now)
    }

    public func reconfigure(config: ProximityConfig, cooldownMs: Int64) {
        engine.reconfigure(config)
        controller.reconfigureCooldown(cooldownMs)
    }

    public func lock() {
        driver.lock()
        engine.requireDeparture()
        controller.suppressCurrentApproach()
    }

    @discardableResult
    public func unlock() -> VehicleDriverResult {
        engine.requireDeparture()
        controller.suppressCurrentApproach()
        return driver.unlock()
    }
}
