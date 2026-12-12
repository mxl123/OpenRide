import Foundation
import XCTest
@testable import OpenRideCore

final class DiscoveryTests: XCTestCase {
    private func packet(_ id: UUID, signal: Int, vehicle: Bool) -> DiscoveredPeripheral {
        DiscoveredPeripheral(id: id, name: vehicle ? "AIMA" : "Device", rssi: signal,
                             inferredMac: nil, advertisedServiceUUIDs: vehicle ? ["FFF0"] : [],
                             isLikelyVehicle: vehicle, lastSeen: Date())
    }

    func testLatestPacketReplacesDeviceAndCanChangeItsGroup() {
        var buffer = DiscoveryBuffer()
        let id = UUID()
        buffer.update(packet(id, signal: -86, vehicle: false))
        let first = buffer.snapshot()
        let latest = packet(id, signal: -50, vehicle: true)
        buffer.update(latest)
        let next = buffer.snapshot()
        XCTAssertEqual(first.others.count, 1)
        XCTAssertTrue(first.vehicles.isEmpty)
        XCTAssertEqual(next.vehicles, [latest])
        XCTAssertTrue(next.others.isEmpty)
    }

    func testBatchPreservesAllDevicesAndStableTies() {
        var buffer = DiscoveryBuffer()
        let ids = (0..<150).map { _ in UUID() }
        var expected = [UUID: DiscoveredPeripheral]()
        for tick in 0..<100 {
            for (i, id) in ids.enumerated() {
                let item = packet(id, signal: -35 - (i + tick) % 30, vehicle: i % 7 == 0)
                expected[id] = item
                buffer.update(item)
            }
        }
        let result = buffer.snapshot()
        let sorted = ids.compactMap { expected[$0] }.sorted { $0.rssi > $1.rssi }
        XCTAssertEqual(result.vehicles, sorted.filter(\.isLikelyVehicle))
        XCTAssertEqual(result.others, sorted.filter { !$0.isLikelyVehicle })
        let newSession = DiscoveryBuffer().snapshot()
        XCTAssertTrue(newSession.vehicles.isEmpty && newSession.others.isEmpty)
    }
}
