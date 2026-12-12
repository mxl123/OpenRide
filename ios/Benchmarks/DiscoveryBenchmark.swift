// Run from the repo root:
// swiftc -O -whole-module-optimization ios/OpenRideCore/Sources/OpenRideCore/Discovery.swift \
//   ios/Benchmarks/DiscoveryBenchmark.swift -o /tmp/ride-scan-bench && /tmp/ride-scan-bench
import Foundation

/// Original array maintenance, without UI invalidation or actor hops.
private struct PerPacketList {
    var devices = [DiscoveredPeripheral]()

    mutating func update(_ item: DiscoveredPeripheral) {
        if let index = devices.firstIndex(where: { $0.id == item.id }) {
            devices[index] = item
        } else {
            devices.append(item)
        }
        devices.sort { lhs, rhs in
            if lhs.isLikelyVehicle != rhs.isLikelyVehicle { return lhs.isLikelyVehicle }
            return lhs.rssi > rhs.rssi
        }
    }
}

@main
private enum DiscoveryBenchmark {
    // Replay 20 seconds at 5 packets per device per second, with 4 UI snapshots per second.
    // Only the list algorithm is timed. There is no radio, scheduling delay or rendering.
    static func main() {
        for count in [10, 50, 150, 300] {
            let ids = (0..<count).map { _ in UUID() }
            var packets = [DiscoveredPeripheral]()
            for tick in 0..<100 {
                for i in ids.indices {
                    let level = -35 - ((i * 37 + tick * 17) % 60)
                    packets.append(DiscoveredPeripheral(
                        id: ids[i], name: "Device \(i)", rssi: level, inferredMac: nil,
                        advertisedServiceUUIDs: ["FFF0"], isLikelyVehicle: i % 7 == 0,
                        lastSeen: Date(timeIntervalSince1970: Double(packets.count) / Double(count * 5))
                    ))
                }
            }
            func measure(batched: Bool) -> (ms: Double, checksum: Int) {
                var old = PerPacketList()
                var buffer = DiscoveryBuffer()
                var checksum = 0
                let start = DispatchTime.now().uptimeNanoseconds
                for frame in 0..<80 {
                    let lower = frame * packets.count / 80
                    let upper = (frame + 1) * packets.count / 80
                    if batched {
                        for item in packets[lower..<upper] { buffer.update(item) }
                        let output = buffer.snapshot()
                        checksum += output.vehicles.count + output.others.count + output.vehicles[0].rssi
                    } else {
                        for item in packets[lower..<upper] { old.update(item) }
                        checksum += old.devices.count + old.devices[0].rssi
                    }
                }
                return (Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6, checksum)
            }
            var baseline = [Double]()
            var optimized = [Double]()
            for pass in 0...7 {
                let a = measure(batched: pass.isMultiple(of: 2))
                let b = measure(batched: !pass.isMultiple(of: 2))
                precondition(a.checksum == b.checksum)
                if pass == 0 { continue }
                baseline.append(pass.isMultiple(of: 2) ? b.ms : a.ms)
                optimized.append(pass.isMultiple(of: 2) ? a.ms : b.ms)
            }
            let before = baseline.sorted()[3]
            let after = optimized.sorted()[3]
            print(count, "devices,", packets.count, "packets:",
                  String(format: "%.3f ms -> %.3f ms (%.1fx)", before, after, before / after))
        }
    }
}
