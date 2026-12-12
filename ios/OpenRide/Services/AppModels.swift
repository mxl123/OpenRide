import Foundation
import OpenRideCore
import UniformTypeIdentifiers
import SwiftUI

public extension Bundle {
    /// Reads the configured display name from Info.plist (`CFBundleDisplayName`, falling back to `CFBundleName`).
    var appDisplayName: String {
        if let name = object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, !name.isEmpty {
            return name
        }
        if let name = object(forInfoDictionaryKey: "CFBundleName") as? String, !name.isEmpty {
            return name
        }
        return "OpenRide"
    }
}

public enum ThemeMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

public enum ProximityMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case powerOn
    case unlock

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: return "关闭"
        case .powerOn: return "感应上电"
        case .unlock: return "感应解锁"
        }
    }

    public var subtitle: String {
        switch self {
        case .off: return "仅监测信号，不自动操作"
        case .powerOn: return "接近车辆时自动上电"
        case .unlock: return "接近车辆时自动解锁"
        }
    }
}

public struct SavedVehicle: Codable, Equatable, Identifiable, Sendable {
    /// Canonical identifier: normalized MAC address (e.g. "AA:BB:CC:DD:EE:FF") or peripheral UUID string.
    public let id: String
    public var name: String
    public var macAddress: String?
    public var peripheralIdentifier: UUID?
    public var advertisedServiceUUIDs: [String]
    public var brand: VehicleBrand?
    public var vehicleProtocol: VehicleProtocol?

    public init(
        id: String,
        name: String,
        macAddress: String? = nil,
        peripheralIdentifier: UUID? = nil,
        advertisedServiceUUIDs: [String] = [],
        brand: VehicleBrand? = nil,
        vehicleProtocol: VehicleProtocol? = nil
    ) {
        self.id = id
        self.name = name
        self.macAddress = macAddress
        self.peripheralIdentifier = peripheralIdentifier
        self.advertisedServiceUUIDs = advertisedServiceUUIDs
        self.brand = brand
        self.vehicleProtocol = vehicleProtocol
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, macAddress, peripheralIdentifier, advertisedServiceUUIDs, brand, vehicleProtocol
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        macAddress = try container.decodeIfPresent(String.self, forKey: .macAddress)
        peripheralIdentifier = try container.decodeIfPresent(UUID.self, forKey: .peripheralIdentifier)
        advertisedServiceUUIDs = try container.decodeIfPresent([String].self, forKey: .advertisedServiceUUIDs) ?? []
        brand = try container.decodeIfPresent(VehicleBrand.self, forKey: .brand)
        vehicleProtocol = try container.decodeIfPresent(VehicleProtocol.self, forKey: .vehicleProtocol)
    }

    public var displayAddress: String {
        if let macAddress, !macAddress.isEmpty { return macAddress }
        if let peripheralIdentifier {
            return String(peripheralIdentifier.uuidString.prefix(13)) + "…"
        }
        return id
    }
}

public struct VehicleDistanceConfig: Codable, Equatable, Sendable {
    public var enterRssi: Int = -62
    public var calibrationRssi: Int?
    public var distanceHalfMeters: Int = 4

    public init(enterRssi: Int = -62, calibrationRssi: Int? = nil, distanceHalfMeters: Int = 4) {
        self.enterRssi = enterRssi
        self.calibrationRssi = calibrationRssi
        self.distanceHalfMeters = distanceHalfMeters
    }

    public var calibration: DistanceCalibration? {
        guard let rssi = calibrationRssi, (-110 ... -20).contains(rssi) else { return nil }
        return DistanceCalibration(referenceRssi: rssi)
    }

    public var effectiveEnterRssi: Int {
        calibration?.threshold(halfMeters: distanceHalfMeters) ?? enterRssi
    }
}

public struct RideSettings: Codable, Equatable, Sendable {
    public var selectedVehicleId: String = ""
    public var monitoringEnabled: Bool = false
    public var proximityMode: ProximityMode = .off
    public var automaticRetries: Int = 2
    public var automaticRetrySeconds: Int = 2
    public var shortcutFindWhenPowered: Bool = false
    public var dwellSeconds: Int = 2
    public var minSamples: Int = 3
    public var cooldownSeconds: Int = 60
    public var theme: ThemeMode = .system
    public var perVehicleDistance: [String: VehicleDistanceConfig] = [:]

    public init() {}

    public func distanceConfig(for vehicleId: String) -> VehicleDistanceConfig {
        perVehicleDistance[vehicleId] ?? VehicleDistanceConfig()
    }

    public func proximityConfig(for vehicleId: String, background: Bool = false) -> ProximityConfig {
        let dist = distanceConfig(for: vehicleId)
        return ProximityConfig(
            enterRssi: min(-40, max(-100, dist.effectiveEnterRssi)),
            dwellMs: Int64(max(0, min(5, dwellSeconds))) * 1000,
            minSamples: max(1, min(5, minSamples)),
            maxSampleGapMs: background ? 6000 : 2500
        )
    }
}

public struct RideEvent: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let title: String
    public let detail: String
    public let symbolName: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        title: String,
        detail: String,
        symbolName: String = "antenna.radiowaves.left.and.right"
    ) {
        self.id = id
        self.timestamp = timestamp
        self.title = title
        self.detail = detail
        self.symbolName = symbolName
    }
}

public enum VehicleControlAction: String, Sendable {
    case refresh = "读取状态"
    case powerOn = "上电"
    case powerOff = "下电"
    case unlock = "解锁"
    case lock = "锁车"
    case find = "鸣笛寻车"
}

public struct VehicleStatusReading: Equatable {
    public let value: Bool
    public let updatedAt: Date

    var expiresAt: Date { updatedAt.addingTimeInterval(60) }
    func isCurrent(at date: Date) -> Bool { updatedAt <= date && date < expiresAt }
}

public struct VehicleControlState: Equatable {
    public var vehicleId: String = ""
    public var hasKey: Bool = false
    public var busy: Bool = false
    public var connected: Bool = false
    public var activeAction: VehicleControlAction?
    public var lockStatus: VehicleStatusReading?
    public var powerStatus: VehicleStatusReading?
    public var vehicleProtocol: VehicleProtocol?
    public var statusMessage: String?
    public var errorMessage: String?
    public var features: [VehicleFeature: FeatureValue] = [:]
    public var nfcSettings: AimaNfcSettings?
    public var soundSettings: AimaSoundSettings?
    public var isLearningNfc: Bool = false
    public var nfcLearningResult: NfcLearningResult?

    public init(vehicleId: String = "") {
        self.vehicleId = vehicleId
    }

    // A partial response must not refresh the timestamp of the other state.
    mutating func applyReadings(locked: Bool?, powered: Bool?, action: VehicleControlAction,
                                result: VehicleDriverResult, at date: Date) {
        let completed = result == .confirmed || result == .sent
        if locked != nil || (completed && [.refresh, .lock, .unlock].contains(action)) {
            lockStatus = locked.map { VehicleStatusReading(value: $0, updatedAt: date) }
        }
        if powered != nil || (completed && [.refresh, .powerOn, .powerOff].contains(action)) {
            powerStatus = powered.map { VehicleStatusReading(value: $0, updatedAt: date) }
        }
    }
}

public struct MonitorState: Equatable {
    public var isScanning: Bool = false
    public var signal: Int?
    public var proximity: ProximityState = .waiting
    public var errorMessage: String?
    public var calibrationRssi: Int?
    public var calibrationSampleCount: Int = 0
}

// MARK: - Cloud Account Models

public struct CloudCaptchaChallenge: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let brand: VehicleBrand
    public let createdAt: Date

    public init(id: UUID = UUID(), brand: VehicleBrand, createdAt: Date = Date()) {
        self.id = id
        self.brand = brand
        self.createdAt = createdAt
    }
}

public struct CloudVehicleGrant: Identifiable, Equatable, Sendable {
    public let id: String
    public let macAddress: String
    public let name: String
    public let credentials: VehicleCredentials?
    public let unavailableReason: String?
    public let protocolOptions: [VehicleProtocol: VehicleCredentials]

    public var availableProtocols: [VehicleProtocol] {
        VehicleProtocol.allCases.filter { protocolOptions[$0] != nil }
    }
}

public struct CloudBindingPlan: Equatable, Sendable {
    public let code: String
    public let macAddress: String
    public let name: String
    public let credentials: VehicleCredentials?
    public let vin: String?
    public let evcuType: String?
    public let requiresAdvertisementVerification: Bool
}

public struct CloudAccountState: Equatable {
    public var loggedIn: Bool = false
    public var accountDisplay: String = ""
    public var busy: Bool = false
    public var errorMessage: String?
    public var infoMessage: String?
    public var codeRetryAt: Date?
    public var vehicles: [CloudVehicleGrant] = []
    public var selectedProtocols: [String: VehicleProtocol] = [:]
    public var captchaChallenge: CloudCaptchaChallenge?
    public var bindingPlan: CloudBindingPlan?
    public var registrationCompleted: Bool = false
}

// MARK: - Export FileDocument

public struct VehicleKeyDocument: FileDocument {
    public static var readableContentTypes: [UTType] { [.json] }

    public var content: String

    public init(content: String = "{}") {
        self.content = content
    }

    public init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else {
            throw OpenRideError.invalidArgument("无法读取钥匙文件")
        }
        self.content = text
    }

    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(content.utf8))
    }
}
