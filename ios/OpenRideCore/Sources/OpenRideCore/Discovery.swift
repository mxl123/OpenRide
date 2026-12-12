import Foundation

public struct DiscoveredPeripheral: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    public let inferredMac: String?
    public let advertisedServiceUUIDs: [String]
    public let isLikelyVehicle: Bool
    public let lastSeen: Date

    public init(id: UUID, name: String, rssi: Int, inferredMac: String?,
                advertisedServiceUUIDs: [String], isLikelyVehicle: Bool, lastSeen: Date) {
        self.id = id
        self.name = name
        self.rssi = rssi
        self.inferredMac = inferredMac
        self.advertisedServiceUUIDs = advertisedServiceUUIDs
        self.isLikelyVehicle = isLikelyVehicle
        self.lastSeen = lastSeen
    }

    public var signalBars: Int {
        switch rssi {
        case (-55)...0: return 4
        case (-68)..<(-55): return 3
        case (-80)..<(-68): return 2
        default: return 1
        }
    }
}

public struct DiscoveryResults: Sendable {
    public fileprivate(set) var vehicles: [DiscoveredPeripheral] = []
    public fileprivate(set) var others: [DiscoveredPeripheral] = []

    public init() {}
}

/// One scan session. Keep the latest packet for each device in discovery order
/// so ties in signal strength don't cause rows to jump around.
public struct DiscoveryBuffer {
    private var index: [UUID: Int] = [:]
    private var devices: [DiscoveredPeripheral] = []

    public init() {}

    public mutating func update(_ device: DiscoveredPeripheral) {
        if let position = index[device.id] {
            devices[position] = device
        } else {
            index[device.id] = devices.count
            devices.append(device)
        }
    }

    public func snapshot() -> DiscoveryResults {
        var results = DiscoveryResults()
        // Sort indices rather than repeatedly moving names and advertisement arrays.
        for position in devices.indices.sorted(by: { devices[$0].rssi > devices[$1].rssi }) {
            let device = devices[position]
            if device.isLikelyVehicle {
                results.vehicles.append(device)
            } else {
                results.others.append(device)
            }
        }
        return results
    }
}
