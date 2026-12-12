import Foundation

/// Signal strength estimates proximity, not a calibrated distance. All timestamps are monotonic (ms).
public struct ProximityConfig: Equatable, Sendable {
    public let enterRssi: Int
    public let hysteresis: Int
    public let dwellMs: Int64
    public let lossMs: Int64
    public let minSamples: Int
    public let maxSampleGapMs: Int64

    public var exitRssi: Int { enterRssi - hysteresis }

    public init(
        enterRssi: Int = -62,
        hysteresis: Int = 13,
        dwellMs: Int64 = 1_800,
        lossMs: Int64 = 15_000,
        minSamples: Int = 3,
        maxSampleGapMs: Int64 = 2_500
    ) {
        precondition((-100 ... -40).contains(enterRssi))
        precondition((6...25).contains(hysteresis) && (enterRssi - hysteresis) >= -120)
        precondition((0...10_000).contains(dwellMs) && lossMs > dwellMs && minSamples >= 1)
        precondition(maxSampleGapMs >= 500 && maxSampleGapMs < lossMs)
        self.enterRssi = enterRssi
        self.hysteresis = hysteresis
        self.dwellMs = dwellMs
        self.lossMs = lossMs
        self.minSamples = minSamples
        self.maxSampleGapMs = maxSampleGapMs
    }
}

public enum ProximityEvent: Equatable, Sendable {
    case none
    case near
    case away
    case lost
}

public enum ProximityState: Equatable, Sendable {
    case waiting
    case approaching
    case near
    case leaving

    public func label(hasSignal: Bool) -> String {
        guard hasSignal else { return "等待信号" }
        switch self {
        case .waiting: return "车辆较远"
        case .approaching: return "正在确认接近"
        case .near: return "车辆就在附近"
        case .leaving: return "正在确认远离"
        }
    }
}

/// Hysteresis, a minimum sampling interval and continuous dwell suppress transient peaks.
public final class ProximityEngine {
    public enum EntryMode {
        case filtered
        case connected
    }

    private var config: ProximityConfig
    private var departureRequired = false
    private var departureDwellMs: Int64 = 0
    private var near = false
    private var lastSample: Int64 = -1
    private var lastClock: Int64 = -1
    private var candidateStart: Int64 = -1
    private var candidateLast: Int64 = -1
    private var count = 0
    private var filtered: Double?
    private var entryMode: EntryMode = .filtered
    private var toleratedDip = false

    public init(initialConfig: ProximityConfig = ProximityConfig()) {
        self.config = initialConfig
    }

    public func reconfigure(_ value: ProximityConfig) {
        if config == value { return }
        config = value
        clearCandidate()
        filtered = nil
    }

    public func requireDeparture(minimumDwellMs: Int64 = 0) {
        departureRequired = true
        departureDwellMs = minimumDwellMs
        clearCandidate()
    }

    public var signal: Int? {
        filtered.map { Int($0) }
    }

    public var state: ProximityState {
        if filtered == nil { return .waiting }
        if near && candidateStart >= 0 { return .leaving }
        if near { return .near }
        if candidateStart >= 0 && departureRequired { return .leaving }
        if candidateStart >= 0 { return .approaching }
        return .waiting
    }

    private func advanceClock(_ now: Int64) {
        precondition(now >= 0 && now >= lastClock)
        lastClock = now
    }

    private func clearCandidate() {
        candidateStart = -1
        candidateLast = -1
        count = 0
        toleratedDip = false
    }

    private func expire(_ now: Int64) -> ProximityEvent {
        if lastSample >= 0 && now - lastSample >= config.lossMs {
            lastSample = -1
            filtered = nil
            clearCandidate()
            return .lost
        }
        return .none
    }

    public func tick(now: Int64) -> ProximityEvent {
        advanceClock(now)
        return expire(now)
    }

    public func confirmNear(rssi: Int, now: Int64) -> ProximityEvent {
        precondition((-127 ... -1).contains(rssi))
        advanceClock(now)
        let wasNear = near
        lastSample = now
        filtered = Double(rssi)
        near = true
        departureRequired = true
        clearCandidate()
        return wasNear ? .none : .near
    }

    public func sample(rssi: Int, now: Int64, entryMode: EntryMode = .filtered) -> ProximityEvent {
        advanceClock(now)
        let expiration = expire(now)
        guard (-127 ... -1).contains(rssi) else { return expiration }

        if lastSample >= 0 && now - lastSample > max(config.maxSampleGapMs, config.dwellMs) {
            clearCandidate()
            filtered = nil
        }

        // Coalesce bursts; a burst must not make the filter or dwell converge prematurely.
        if lastSample >= 0 && now - lastSample < 250 {
            return expiration
        }

        lastSample = now
        if let prev = filtered {
            filtered = prev * 0.60 + Double(rssi) * 0.40
        } else {
            filtered = Double(rssi)
        }

        guard let level = filtered else { return expiration }
        let leaving = near || departureRequired
        if self.entryMode != entryMode {
            self.entryMode = entryMode
            if !leaving { clearCandidate() }
        }

        // Connected reads arrive at roughly 0.5–1 s intervals. Start dwell at the
        // first real hit, without waiting for distant readings to wash out of the EMA.
        let direct = entryMode == .connected && !leaving
        if direct, candidateLast >= 0, now - candidateLast > min(config.maxSampleGapMs, 2_500) {
            clearCandidate()
        }
        let entryLevel = direct ? Double(rssi) : level
        let qualifies = leaving ? (level <= Double(config.exitRssi)) : (entryLevel >= Double(config.enterRssi))

        if !qualifies {
            // Allow one small fluctuation per approach. It never counts as a hit
            // or confirms entry, even when the dwell time has elapsed.
            if direct, candidateStart >= 0, !toleratedDip, rssi >= config.enterRssi - 2 {
                toleratedDip = true
                return expiration
            }
            if departureRequired && !near && level >= Double(config.enterRssi) {
                near = true
            }
            clearCandidate()
            return expiration
        }

        if candidateStart < 0 {
            candidateStart = now
            candidateLast = now
            count = 1
        } else if now - candidateLast >= 250 {
            count += 1
            candidateLast = now
        }

        let dwell = leaving ? max(config.dwellMs, departureDwellMs) : config.dwellMs
        if count >= config.minSamples && now - candidateStart >= dwell {
            near = !leaving
            if leaving { departureDwellMs = 0 }
            clearCandidate()
            departureRequired = near
            return near ? .near : .away
        }
        return expiration
    }
}

/// One-point RSSI calibration using an assumed indoor path-loss exponent of 2.
public struct DistanceCalibration: Equatable, Sendable {
    public let referenceRssi: Int
    public let referenceHalfMeters: Int

    public init(referenceRssi: Int, referenceHalfMeters: Int = 2) {
        precondition((-110 ... -20).contains(referenceRssi) && (1...10).contains(referenceHalfMeters))
        self.referenceRssi = referenceRssi
        self.referenceHalfMeters = referenceHalfMeters
    }

    public func threshold(halfMeters: Int) -> Int {
        precondition((1...10).contains(halfMeters))
        let raw = Double(referenceRssi) - 20.0 * log10(Double(halfMeters) / Double(referenceHalfMeters))
        return min(-45, max(-85, Int(raw.rounded())))
    }

    public func estimateMeters(rssi: Int) -> Double {
        Double(referenceHalfMeters) / 2.0 * pow(10.0, Double(referenceRssi - rssi) / 20.0)
    }

    public static func distanceText(halfMeters: Int) -> String {
        if halfMeters % 2 == 0 {
            return "\(halfMeters / 2) 米"
        }
        return "\(halfMeters / 2).5 米"
    }
}

/// Bounded collection of time-separated measurements; transient or stale signals cannot calibrate.
public final class CalibrationSamples {
    private struct Sample {
        let rssi: Int
        let at: Int64
    }

    private var samples: [Sample] = []

    public init() {}

    public func clear() {
        samples.removeAll()
    }

    public var count: Int { samples.count }

    public func add(rssi: Int, at: Int64) {
        guard (-110 ... -20).contains(rssi), at >= 0 else { return }
        if let last = samples.last, at - last.at < 500 { return }
        samples.removeAll { at - $0.at > 30_000 }
        if samples.count == 20 {
            samples.removeFirst()
        }
        samples.append(Sample(rssi: rssi, at: at))
    }

    public func median(now: Int64) -> Int? {
        let recent = samples.filter { (0...30_000).contains(now - $0.at) }
        guard recent.count >= 5,
              let first = recent.first,
              let last = recent.last,
              last.at - first.at >= 2_000,
              now - last.at <= 6_000 else {
            return nil
        }
        let sorted = recent.map(\.rssi).sorted()
        guard sorted[sorted.count * 3 / 4] - sorted[sorted.count / 4] <= 10 else {
            return nil
        }
        return sorted[sorted.count / 2]
    }
}

public final class ScanSampleGate {
    private let minimumIntervalMs: Int64
    private let maxAgeMs: Int64
    private var last: Int64 = -1

    public init(minimumIntervalMs: Int64 = 500, maxAgeMs: Int64 = 3_000) {
        precondition(minimumIntervalMs > 0 && maxAgeMs > 0)
        self.minimumIntervalMs = minimumIntervalMs
        self.maxAgeMs = maxAgeMs
    }

    public func reset() { last = -1 }

    public func accept(rssi: Int, capturedAt: Int64, now: Int64) -> Bool {
        guard (-127 ... -1).contains(rssi),
              capturedAt >= 0,
              capturedAt <= now,
              now - capturedAt <= maxAgeMs else {
            return false
        }
        if last >= 0 && capturedAt - last < minimumIntervalMs { return false }
        last = capturedAt
        return true
    }
}

public final class ScanRetryPolicy {
    private var attempt = 0

    public init() {}

    public func nextDelay() -> Int64? {
        defer { attempt += 1 }
        switch attempt {
        case 0: return 30_000
        case 1: return 60_000
        case 2: return 120_000
        default: return nil
        }
    }

    public func reset() { attempt = 0 }
}
