import Foundation
import XCTest
@testable import OpenRideCore

final class OpenRideCoreTests: XCTestCase {

    // MARK: - Proximity & Calibration

    func testProximityEngineDwellAndHysteresis() {
        let engine = ProximityEngine(initialConfig: ProximityConfig(
            enterRssi: -62, hysteresis: 13, dwellMs: 1800, lossMs: 15000, minSamples: 3, maxSampleGapMs: 2500
        ))
        // Burst within 250ms should not trigger near prematurely
        XCTAssertEqual(engine.sample(rssi: -50, now: 1000), .none)
        XCTAssertEqual(engine.sample(rssi: -50, now: 1050), .none)
        XCTAssertEqual(engine.sample(rssi: -50, now: 1100), .none)
        XCTAssertEqual(engine.state, .approaching)

        // Spread samples across >= 1800ms dwell
        XCTAssertEqual(engine.sample(rssi: -50, now: 1600), .none)
        XCTAssertEqual(engine.sample(rssi: -50, now: 2200), .none)
        XCTAssertEqual(engine.sample(rssi: -50, now: 2800), .near)
        XCTAssertEqual(engine.state, .near)

        // Mild dip above exitRssi (-75) keeps near
        XCTAssertEqual(engine.sample(rssi: -70, now: 3400), .none)
        XCTAssertEqual(engine.state, .near)

        // Sustained weak signal triggers away
        XCTAssertEqual(engine.sample(rssi: -95, now: 4000), .none)
        XCTAssertEqual(engine.sample(rssi: -95, now: 4600), .none)
        XCTAssertEqual(engine.sample(rssi: -95, now: 5200), .none)
        XCTAssertEqual(engine.sample(rssi: -95, now: 5800), .none)
        XCTAssertEqual(engine.sample(rssi: -95, now: 6400), .away)
        XCTAssertEqual(engine.state, .waiting)
    }

    func testProximityEngineLossExpiry() {
        let engine = ProximityEngine()
        XCTAssertEqual(engine.sample(rssi: -55, now: 1000), .none)
        XCTAssertNotNil(engine.signal)
        XCTAssertEqual(engine.tick(now: 15999), .none)
        XCTAssertEqual(engine.tick(now: 16000), .lost)
        XCTAssertNil(engine.signal)
        XCTAssertEqual(engine.state, .waiting)
    }

    func testBackgroundApproachAfterSparseAdvertisements() {
        let engine = ProximityEngine(initialConfig: ProximityConfig(
            dwellMs: 2_000, minSamples: 3, maxSampleGapMs: 6_000
        ))
        // Sparse advertisements must not accumulate toward an unlock.
        for time: Int64 in [0, 8_000, 16_000] {
            XCTAssertEqual(engine.sample(rssi: -55, now: time), .none)
        }
        // On connection, a weak signal followed by a sustained approach triggers once.
        for time: Int64 in [24_000, 24_500, 25_000] {
            XCTAssertEqual(engine.sample(rssi: -85, now: time), .none)
        }
        var triggers: [Int64] = []
        for time in stride(from: Int64(25_500), through: 38_500, by: 500) {
            if engine.sample(rssi: -50, now: time) == .near { triggers.append(time) }
        }
        XCTAssertEqual(triggers, [28_500])
    }

    func testBackgroundSamplesAfterManualLockRequireDeparture() {
        let engine = ProximityEngine(initialConfig: ProximityConfig(
            dwellMs: 2_000, minSamples: 3, maxSampleGapMs: 6_000
        ))
        engine.requireDeparture()
        for time: Int64 in [0, 500, 1_000, 1_500, 2_000, 10_000, 10_500, 11_000, 11_500, 12_000] {
            XCTAssertEqual(engine.sample(rssi: -45, now: time), .none)
        }
        engine.reconfigure(ProximityConfig(dwellMs: 2_000))
        for time: Int64 in [13_000, 14_000, 15_000] {
            XCTAssertEqual(engine.sample(rssi: -45, now: time), .none)
        }
    }

    func testDistanceCalibrationAndSamples() {
        let cal = DistanceCalibration(referenceRssi: -58, referenceHalfMeters: 2)
        XCTAssertEqual(cal.threshold(halfMeters: 2), -58)
        XCTAssertEqual(cal.threshold(halfMeters: 4), -64)
        XCTAssertEqual(cal.estimateMeters(rssi: -58), 1.0, accuracy: 0.01)
        XCTAssertEqual(cal.estimateMeters(rssi: -64), 2.0, accuracy: 0.05)
        XCTAssertEqual(DistanceCalibration.distanceText(halfMeters: 3), "1.5 米")
        XCTAssertEqual(DistanceCalibration.distanceText(halfMeters: 4), "2 米")

        let samples = CalibrationSamples()
        for idx in 0..<5 {
            samples.add(rssi: -60 + (idx % 2), at: Int64(1000 + idx * 600))
        }
        XCTAssertEqual(samples.median(now: 4000), -60)
    }

    func testAutoUnlockControllerAndProximityEngine() {
        final class MockVehicleDriver: VehicleDriver {
            let supportsUnlock = true
            let isAuthorized = true
            var locked = true
            var isLocked: Bool? { locked }
            func unlock() -> VehicleDriverResult {
                locked = false
                return .confirmed
            }
        }

        let driver = MockVehicleDriver()
        let engine = ProximityEngine(initialConfig: ProximityConfig(enterRssi: -60, dwellMs: 1000, minSamples: 3))
        let controller = AutoUnlockController(driver: driver, cooldownMs: 30_000)
        controller.enabled = true
        XCTAssertTrue(driver.locked)

        XCTAssertEqual(controller.onEvent(engine.sample(rssi: -45, now: 1000), now: 1000), .ignored)
        XCTAssertEqual(controller.onEvent(engine.sample(rssi: -45, now: 1500), now: 1500), .ignored)
        XCTAssertEqual(controller.onEvent(engine.sample(rssi: -45, now: 2000), now: 2000), .confirmed)
        XCTAssertFalse(driver.locked)

        // Manual lock suppresses re-trigger during the same approach
        driver.locked = true
        engine.requireDeparture()
        controller.suppressCurrentApproach()
        XCTAssertTrue(driver.locked)
        XCTAssertEqual(controller.onEvent(engine.sample(rssi: -45, now: 2600), now: 2600), .ignored)
        XCTAssertEqual(controller.onEvent(engine.sample(rssi: -45, now: 3200), now: 3200), .ignored)
        XCTAssertEqual(controller.onEvent(engine.sample(rssi: -45, now: 3800), now: 3800), .ignored)
        XCTAssertTrue(driver.locked)
    }

    // MARK: - AIMA Standard Protocol

    func testAimaStandardCodecRoundTripAndCrc() throws {
        let codec = AimaStandardCodec()
        let key = try OpenRideCrypto.fromHex("00112233445566778899AABBCCDDEEFF")

        // Unencrypted
        let plainPacket = try codec.encode(command: 5, data: Data([1, 2, 3]), key: nil)
        let plainReply = try codec.decode(plainPacket, key: nil)
        XCTAssertEqual(plainReply.command, 5)
        XCTAssertEqual(plainReply.data, Data([1, 2, 3]))

        // Encrypted
        let encPacket = try codec.encode(command: 0x82, data: Data([0x01]), key: key)
        XCTAssertTrue((encPacket.u8(0) & 0x80) != 0)
        let encReply = try codec.decode(encPacket, key: key)
        XCTAssertEqual(encReply.command, 0x82)
        XCTAssertEqual(encReply.data, Data([0x01]))

        // Corrupt checksum fails
        var corrupted = plainPacket
        corrupted[3] ^= 0xFF
        XCTAssertThrowsError(try codec.decode(corrupted, key: nil))
    }

    func testAimaStandardEnrollmentAndControl() throws {
        let k0Hex = "00112233445566778899AABBCCDDEEFF"
        let factoryKey = try OpenRideCrypto.fromHex(k0Hex)
        let transport = MockStandardTransport(factoryKey: factoryKey)
        var savedCredentials: VehicleCredentials?

        let creds = try VehicleCredentials(protocol: .standard, k0: k0Hex)
        let driver = try AimaStandardVehicleDriver(
            credentials: creds,
            transport: transport,
            allowEnrollment: true,
            onKeyEstablished: { savedCredentials = $0 }
        )

        try driver.authenticate()
        XCTAssertTrue(driver.isAuthorized)
        XCTAssertEqual(driver.isLocked, true)
        XCTAssertEqual(driver.isPowered, false)
        XCTAssertNotNil(savedCredentials?.k1)

        XCTAssertEqual(driver.unlock(), .confirmed)
        XCTAssertEqual(driver.isLocked, false)

        XCTAssertEqual(driver.power(true), .confirmed)
        XCTAssertEqual(driver.isPowered, true)

        XCTAssertEqual(driver.lock(), .confirmed)
        XCTAssertEqual(driver.isLocked, true)

        let autoDefense = try driver.readFeature(.autoDefense)
        XCTAssertEqual(autoDefense.value, 1)
        XCTAssertTrue(autoDefense.readBack)

        driver.close()
        XCTAssertFalse(driver.isAuthorized)
    }

    // MARK: - AIMA V2 Codec

    func testAimaV2CodecEncryptAndVerify() throws {
        let codec = AimaV2Codec()
        let creds = try VehicleCredentials(
            protocol: .v2,
            userId: "0123456789abcdef0123456789abcdef",
            bluetoothKey: "0123456789abcdef0123456789abcdef"
        )
        let frame = try codec.handshake(credentials: creds, serial: 1, bind: false)
        XCTAssertGreaterThan(frame.count, 48)

        let query = try codec.query(serial: 2, now: LocalTimestamp(year: 2026, month: 6, day: 1, hour: 12, minute: 0, second: 0))
        XCTAssertGreaterThan(query.count, 48)
    }

    // MARK: - Yadea Protocols

    func testYadeaTtpAuthAndStateDecode() throws {
        let codec = YadeaTtpCodec()
        let token = try OpenRideCrypto.fromHex("00112233445566778899AABBCCDDEEFF")
        let ts = LocalTimestamp(year: 2026, month: 12, day: 11, hour: 9, minute: 30, second: 45)
        let auth = try codec.authentication(token: token, now: ts)
        XCTAssertEqual(auth.count, 32)
        XCTAssertEqual(auth.u8(16), 0x26) // BCD 26
        XCTAssertEqual(auth.u8(17), 0x12) // BCD 12
        XCTAssertEqual(auth.u8(18), 0x11) // BCD 11
        XCTAssertEqual(auth.u8(19), 0x09) // BCD 09
        XCTAssertEqual(auth.u8(20), 0x30) // BCD 30
        XCTAssertEqual(auth.u8(21), 0x45) // BCD 45
        XCTAssertEqual(auth.u8(22), 0x7F)
        XCTAssertEqual(auth.u8(23), 0x10)
        XCTAssertEqual(xorByte(auth), 0) // Last byte is XOR of first 31 bytes

        let cmd = try codec.command(4, bindingType: 1) // unlock
        XCTAssertEqual(cmd.u16(0), 0x5944)
        XCTAssertEqual(cmd.u8(2), 0x3E)
        XCTAssertEqual(cmd.u16(cmd.count - 2), 0x4B4A)

        // Build synthetic 82-byte state frame: unlocked (0), powered on (0)
        var stateFrame = Data(count: 82)
        stateFrame[0] = 0x59
        stateFrame[1] = 0x44
        stateFrame[2] = 0x3E
        stateFrame[3] = UInt8(82 - 7)
        stateFrame[77] = 0 // unlocked
        stateFrame[78] = 1 // powered on (0..7)
        let checksum = stateFrame.slice(2, 79).reduce(0) { ($0 + Int($1)) & 0xFF }
        stateFrame[79] = UInt8(checksum)
        stateFrame[80] = 0x4B
        stateFrame[81] = 0x4A

        let decoded = try codec.decodeState(stateFrame)
        XCTAssertEqual(decoded.locked, false)
        XCTAssertEqual(decoded.powered, true)
    }

    func testYadeaClassicAndScooterCodecs() throws {
        let classic = YadeaClassicCodec()
        let auth = try classic.authentication(
            address: "AA:BB:CC:DD:EE:FF",
            challenge: Data([0x11, 0x22, 0x33]),
            now: LocalTimestamp(year: 2026, month: 1, day: 1, hour: 8, minute: 30, second: 15)
        )
        XCTAssertEqual(auth.count, 9)
        XCTAssertEqual(try classic.command(4), Data([7, 1, 2]))
        let parsedClassic = try classic.state(Data([4, 2, 0, 0xF1, 0]))
        XCTAssertEqual(parsedClassic?.locked, false)
        XCTAssertEqual(parsedClassic?.powered, true)

        let scooter = YadeaScooterCodec()
        let unlockTtp = try scooter.command(2, positionXor: false)
        XCTAssertEqual(try scooter.validate(unlockTtp), unlockTtp)
        let unlockNus = try scooter.command(2, positionXor: true)
        XCTAssertEqual(unlockNus.count, unlockTtp.count)
        XCTAssertNotEqual(unlockNus, unlockTtp)
    }

    // MARK: - Cloud Crypto & Key JSON Compatibility

    func testYadeaGatewayMatchesAndroidVectors() throws {
        let plain1 = "gatewayTimestamp=1700000000000&json={\"mobile\":\"10000000000\",\"code\":\"123456\",\"loginAppType\":1,\"registrationId\":null,\"vendorPushId\":\"\",\"_gateway\":\"True\"}"
        let expectedCipher1 = "qmdb2ir3RrsMTaaxCXxvsYQzP6y8w98YEWUdS6Vw0ScXZo+Dxqv6tLviqGNxTuaU9zdT38t45GycDNtBlB+g78/EtJbI1F8/u4Ybo3UgkUv5DqOtoB7NVj4kU+aHSNdLB8q6xOguEFyWhH+Eu5ADb8G4fn0ZepfZzGAkq6bctHy0NtN5okgw05hYKceV1O5T3m+CFvPS4nFcx7kPttCnBw=="
        XCTAssertEqual(try YadeaCloudGateway.encryptPlaintext(plain1), expectedCipher1)

        let cipher2 = "lZd9JPEjey3DJW9TqmXeF+pkDEPr2XMb7tRUFm8DEjzc67un/Q0rAgLo/liiQuYnai6UfiA+3PmxLIp0s0FrE7OZxrsFfj5UYy0R6kvVoqbhkZ3ABQaUiAmXX6r9fRJJ6duU4LP1pFi6js6KL6i5YA=="
        let decoded2 = try YadeaCloudGateway.decryptResponse(cipher2)
        XCTAssertEqual(decoded2["success"] as? Bool, true)
        XCTAssertEqual(decoded2["code"] as? String, "000000")
        let dataDict = decoded2["data"] as? [String: Any]
        XCTAssertEqual(dataDict?["token"] as? String, "synthetic-session-token")
        XCTAssertEqual(dataDict?["userId"] as? String, "synthetic-user")
    }

    func testAimaCloudSigningDeterministic() throws {
        XCTAssertEqual(CloudMacNormalizer.normalizeChinaPhone("+86 138-0013-8000"), "13800138000")
        XCTAssertTrue(CloudMacNormalizer.isValidChinaPhone("+86 138 0013 8000"))
        XCTAssertFalse(CloudMacNormalizer.isValidChinaPhone("138001380001"))

        let signed = try AimaCloudSigning.signedBody(
            path: "/user/appUser/sendSmsCode",
            data: ["mobile": "13800138000", "type": "2"],
            nowMs: 1700000000000,
            nonce: "1234567890abcdefghij"
        )
        XCTAssertEqual(signed["url"] as? String, "/appUser/sendSmsCode")
        XCTAssertEqual(signed["timestamp"] as? String, "1700000000000")
        XCTAssertEqual((signed["sign"] as? String)?.count, 40)
    }

    func testVehicleKeyJsonImportExportCompatibility() throws {
        let androidJson = """
        {
          "protocol": "STANDARD",
          "bluetoothMac": "AA:BB:CC:DD:EE:FF",
          "k1": "00112233445566778899AABBCCDDEEFF"
        }
        """
        let imported = try VehicleKeyCodec.parse(json: androidJson, expectedMac: "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(imported.bluetoothMac, "AA:BB:CC:DD:EE:FF")
        XCTAssertEqual(imported.credentials.vehicleProtocol, .standard)
        XCTAssertEqual(imported.credentials.k1, "00112233445566778899AABBCCDDEEFF")

        let exported = try VehicleKeyCodec.exportJSON(
            mac: imported.bluetoothMac,
            vehicleName: "小金豆 TZ",
            credentials: imported.credentials
        )
        let reimported = try VehicleKeyCodec.parse(json: exported, expectedMac: "AA:BB:CC:DD:EE:FF")
        XCTAssertEqual(reimported.credentials, imported.credentials)
        XCTAssertEqual(reimported.vehicleName, "小金豆 TZ")
    }
}

// MARK: - Synthetic AIMA Standard Transport for Testing

private final class MockStandardTransport: VehicleTransport {
    private let codec = AimaStandardCodec()
    private let factoryKey: Data
    private var ownerKey: Data?
    private var sessionKey: Data?
    private var channel = 0
    private var queue: [Data] = []
    private var locked = true
    private var powered = false

    init(factoryKey: Data) {
        self.factoryKey = factoryKey
    }

    func connect() throws {}
    func selectChannel(_ channel: Int) throws { self.channel = channel }
    func discardResponses() { queue.removeAll() }
    func close() { queue.removeAll() }

    func write(_ packet: Data) throws {
        if channel == 0 {
            let encrypted = (packet.u8(0) & 0x80) != 0
            let req = try codec.decode(packet, key: encrypted ? ownerKey : nil)
            if req.command == 1 {
                let phoneRandom = req.data.slice(0, 16)
                let bikeRandom = OpenRideCrypto.randomBytes(count: 16)
                var proofIn = bikeRandom
                proofIn.append(factoryKey)
                let proof = OpenRideCrypto.sha256(proofIn)

                var k1In = phoneRandom
                k1In.append(bikeRandom)
                k1In.append(factoryKey)
                ownerKey = OpenRideCrypto.sha256(k1In).slice(0, 16)

                var resp = bikeRandom
                resp.append(proof)
                queue.append(try codec.encode(command: 0x81, data: resp, key: nil))
            } else if req.command == 2, let k1 = ownerKey {
                let challenge = OpenRideCrypto.randomBytes(count: 16)
                var sIn = k1
                sIn.append(challenge)
                sessionKey = OpenRideCrypto.sha256(sIn).slice(0, 16)
                queue.append(try codec.encode(command: 0x82, data: challenge, key: k1))
            }
        } else if channel == 1, let sk = sessionKey {
            let req = try codec.decode(packet, key: sk)
            switch req.command {
            case 1:
                locked = req.data.u8(0) != 0
                queue.append(try codec.encode(command: 0x81, data: Data([0]), key: sk))
            case 2:
                powered = req.data.u8(0) != 0
                if powered { locked = false }
                queue.append(try codec.encode(command: 0x82, data: Data([0]), key: sk))
            default:
                queue.append(try codec.encode(command: req.command | 0x80, data: Data([0]), key: sk))
            }
        } else if channel == 2, let sk = sessionKey {
            let req = try codec.decode(packet, key: sk)
            switch req.command {
            case 8:
                queue.append(try codec.encode(command: 0x88, data: Data([locked ? 1 : 0]), key: sk))
            case 2:
                queue.append(try codec.encode(command: 0x82, data: Data([powered ? 1 : 0]), key: sk))
            case 14:
                queue.append(try codec.encode(command: 0x8E, data: Data([1]), key: sk))
            default:
                queue.append(try codec.encode(command: req.command | 0x80, data: Data([0]), key: sk))
            }
        }
    }

    func read(timeoutMs: Int64) throws -> Data {
        guard !queue.isEmpty else {
            throw OpenRideError.timeout("No queued mock reply")
        }
        return queue.removeFirst()
    }
}
