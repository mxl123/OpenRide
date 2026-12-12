import Foundation
import XCTest
@testable import OpenRideCore

final class AutomaticApproachTests: XCTestCase {
    private let config = ProximityConfig(enterRssi: -63, dwellMs: 2_000, minSamples: 3, maxSampleGapMs: 6_000)

    private func triggers(_ values: [Int], mode: ProximityEngine.EntryMode) -> [Int] {
        let engine = ProximityEngine(initialConfig: config)
        return values.indices.filter { i in
            engine.sample(rssi: values[i], now: Int64(i * 1_000), entryMode: mode) == .near
        }
    }

    func testApproachNearEndOfBackgroundWindow() {
        // Synthetic trace with 15 samples and a -61 dBm peak. Raw hits are
        // sustained, but the old filter still reflects the distant readings.
        let samples = [-87, -86, -85, -82, -81, -80, -79, -76, -74, -72, -69, -68, -63, -61, -63]
        XCTAssertEqual(triggers(samples, mode: .filtered), [])
        XCTAssertEqual(triggers(samples, mode: .connected), [14])
        XCTAssertEqual(triggers(Array(repeating: -80, count: 15) + [-63, -64, -61, -62, -61], mode: .connected), [18])
    }

    func testSpikesBurstsAndGapsDoNotConfirmEntry() {
        XCTAssertEqual(triggers(Array(repeating: -80, count: 14) + [-61], mode: .connected), [])
        XCTAssertEqual(triggers([-63, -64, -62, -64, -62, -65], mode: .connected), [])
        XCTAssertEqual(triggers([-63, -61, -66, -61, -62], mode: .connected), [])
        let engine = ProximityEngine(initialConfig: config)
        for t: Int64 in [0, 50, 80, 2_000, 5_000, 6_000] {
            XCTAssertEqual(engine.sample(rssi: -61, now: t, entryMode: .connected), .none)
        }
        XCTAssertEqual(engine.sample(rssi: -61, now: 7_000, entryMode: .connected), .near)
    }

    func testAdvertisementCannotCountTowardConnectedConfirmation() {
        let engine = ProximityEngine(initialConfig: config)
        XCTAssertEqual(engine.sample(rssi: -55, now: 0), .none)
        XCTAssertEqual(engine.sample(rssi: -55, now: 1_000), .none)
        XCTAssertEqual(engine.sample(rssi: -55, now: 2_000, entryMode: .connected), .none)
        XCTAssertEqual(engine.sample(rssi: -55, now: 3_000, entryMode: .connected), .none)
        XCTAssertEqual(engine.sample(rssi: -55, now: 4_000, entryMode: .connected), .near)
    }

    func testRidingWithTemporaryWeakSignalRequiresSustainedDeparture() {
        let engine = ProximityEngine(initialConfig: config)
        engine.requireDeparture(minimumDwellMs: 8_000)
        for t in 0...120 {
            let rssi = (65...69).contains(t) ? -92 : -55
            XCTAssertEqual(engine.sample(rssi: rssi, now: Int64(t * 1000), entryMode: .connected), .none)
        }
        var events: [ProximityEvent] = []
        for t in 121...150 {
            let event = engine.sample(rssi: t < 140 ? -90 : -61, now: Int64(t * 1000), entryMode: .connected)
            if event != .none { events.append(event) }
        }
        XCTAssertEqual(events, [.away, .near])
    }

    func testShortReconnectionsAfterCooldownAndRestorationDoNotRearm() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        var state = AutomaticApproach()
        state.suppress(automatic: true, at: start)
        XCTAssertFalse(state.coolingDown(at: start + 61, seconds: 60))
        XCTAssertTrue(state.awaitingDeparture)
        state.signalLost(at: start + 70)
        let encoded = try JSONEncoder().encode(state)
        state = try JSONDecoder().decode(AutomaticApproach.self, from: encoded)
        state.signalReturned(at: start + 90)
        XCTAssertTrue(state.awaitingDeparture)
        state.signalLost(at: start + 95)
        state.signalReturned(at: start + 115)
        XCTAssertTrue(state.awaitingDeparture)
        state.signalLost(at: start + 120)
        state.signalReturned(at: start + 150)
        XCTAssertFalse(state.awaitingDeparture)
    }

    func testCooldownAndDepartureAreIndependent() {
        let start = Date()
        var state = AutomaticApproach()
        state.suppress(automatic: true, at: start)
        state.confirmDeparture()
        XCTAssertFalse(state.awaitingDeparture)
        XCTAssertTrue(state.coolingDown(at: start + 59, seconds: 60))
        state.suppress(automatic: false, at: start + 59)
        XCTAssertFalse(state.coolingDown(at: start + 60, seconds: 60))
        XCTAssertTrue(state.awaitingDeparture)
    }

    func testFreshVehicleStateBeforeAutomaticCommands() {
        XCTAssertEqual(AutomaticControlCheck.unlock(locked: false, powered: nil, vehicleProtocol: .standard), .alreadyUnlocked)
        XCTAssertEqual(AutomaticControlCheck.unlock(locked: nil, powered: true, vehicleProtocol: .standard), .alreadyPowered)
        XCTAssertEqual(AutomaticControlCheck.unlock(locked: nil, powered: nil, vehicleProtocol: .standard), .unknown)
        XCTAssertEqual(AutomaticControlCheck.unlock(locked: true, powered: false, vehicleProtocol: .standard), .proceed)
        XCTAssertEqual(AutomaticControlCheck.unlock(locked: true, powered: true, vehicleProtocol: .yadeaClassic), .proceed)
        XCTAssertEqual(AutomaticControlCheck.powerOn(powered: true), .alreadyPowered)
        XCTAssertEqual(AutomaticControlCheck.powerOn(powered: nil), .unknown)
        XCTAssertEqual(AutomaticControlCheck.powerOn(powered: false), .proceed)
    }
}
