import Foundation

/// Persisted per vehicle. A BLE dropout is only evidence of departure if the
/// vehicle stays absent. No timer needs to run while the app is suspended.
public struct AutomaticApproach: Codable, Equatable, Sendable {
    public private(set) var awaitingDeparture = false
    public private(set) var absentSince: Date?
    private var lastAutomaticAttempt: Date?

    public init() {}

    public mutating func suppress(automatic: Bool, at now: Date) {
        awaitingDeparture = true
        absentSince = nil
        if automatic { lastAutomaticAttempt = now }
    }

    public mutating func signalLost(at now: Date) {
        if awaitingDeparture && absentSince == nil { absentSince = now }
    }

    public mutating func signalReturned(at now: Date) {
        if let absentSince, now.timeIntervalSince(absentSince) >= 30 {
            confirmDeparture()
        }
        absentSince = nil
    }

    public mutating func confirmDeparture() {
        awaitingDeparture = false
        absentSince = nil
    }

    public func coolingDown(at now: Date, seconds: Int) -> Bool {
        guard let lastAutomaticAttempt else { return false }
        return now.timeIntervalSince(lastAutomaticAttempt) < Double(seconds)
    }
}

/// Use only the current authenticated session, never a cached dashboard reading.
public enum AutomaticControlCheck: Equatable, Sendable {
    case proceed, alreadyUnlocked, alreadyPowered, unknown

    public static func unlock(locked: Bool?, powered: Bool?, vehicleProtocol: VehicleProtocol) -> Self {
        if locked == false { return .alreadyUnlocked }
        // Classic represents a locked vehicle as F0 (locked and powered).
        // Scooters also support a separate lock while switched on.
        if powered == true && vehicleProtocol != .yadeaClassic && vehicleProtocol.supportsPowerControl {
            return .alreadyPowered
        }
        return locked == true ? .proceed : .unknown
    }

    public static func powerOn(powered: Bool?) -> Self {
        guard let powered else { return .unknown }
        return powered ? .alreadyPowered : .proceed
    }
}
