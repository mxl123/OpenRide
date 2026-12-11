import Foundation

/// Native V2 and V3 binding modules share this encrypted envelope.
public final class AimaV2Codec {
    private let key: Data
    private let iv: Data
    private let macKey: Data

    public init() {
        self.key = (try? OpenRideCrypto.fromHex("FBBEC2E10221F96FB56E625AB71D91B2")) ?? Data()
        self.iv = (try? OpenRideCrypto.fromHex("E3177768FB213BAE066632E3676575F8")) ?? Data()
        self.macKey = Data("01234567890123456789012345678912".utf8)
    }

    private func encode(kind: Int, operation: Int, body: Data) throws -> Data {
        var header = Data([0x25, 0x25, 1, 0, UInt8(kind & 0xFF), UInt8(operation & 0xFF), 0])
        header.append(try be16(body.count))
        var plaintext = header
        plaintext.append(body)
        plaintext.append(xorByte(plaintext))
        let encrypted = try OpenRideCrypto.aesCBC(data: plaintext, key: key, iv: iv, encrypt: true)
        let mac = OpenRideCrypto.hmacSHA256(data: Data(OpenRideCrypto.hex(encrypted).utf8), key: macKey)
        var out = encrypted
        out.append(mac)
        return out
    }

    public func handshake(credentials: VehicleCredentials, serial: Int, bind: Bool = false) throws -> Data {
        let operation = bind ? 1 : 2
        var payload = Data([0])
        payload.append(Data(credentials.userId.utf8))
        payload.append(Data(credentials.bluetoothKey.utf8))
        var body = Data([UInt8(operation), 0xFE])
        body.append(try be16(payload.count))
        body.append(try be16(serial))
        body.append(payload)
        return try encode(kind: 1, operation: operation, body: body)
    }

    public func command(serial: Int, command: Int, enabled: Bool, now: LocalTimestamp = .now()) throws -> Data {
        guard [1, 2, 3, 4, 16].contains(command) else {
            throw OpenRideError.invalidArgument("Unsupported V2 command: \(command)")
        }
        var payload = now.aimaBytes
        payload.append(try be16(serial))
        payload.append(contentsOf: [UInt8(command), enabled ? 1 : 0])
        return try application(operation: 1, payload: payload)
    }

    public func query(serial: Int, now: LocalTimestamp = .now()) throws -> Data {
        var payload = now.aimaBytes
        payload.append(try be16(serial))
        return try application(operation: 3, payload: payload)
    }

    public func sensing(serial: Int, direction: Int, enabled: Bool, now: LocalTimestamp = .now()) throws -> Data {
        guard (1...5).contains(direction) else {
            throw OpenRideError.invalidArgument("Invalid sensing direction: \(direction)")
        }
        var payload = now.aimaBytes
        payload.append(try be16(serial))
        payload.append(contentsOf: [UInt8(direction), enabled ? 1 : 0])
        return try application(operation: 4, payload: payload)
    }

    public func setting(serial: Int, command: Int, value: Int, now: LocalTimestamp = .now()) throws -> Data {
        guard [1, 2, 4].contains(command) else {
            throw OpenRideError.invalidArgument("Unsupported V2 setting command: \(command)")
        }
        if command == 4 {
            guard (0...3).contains(value) else { throw OpenRideError.invalidArgument("Invalid V2 setting value") }
        } else {
            guard (0...65535).contains(value) else { throw OpenRideError.invalidArgument("Invalid V2 setting value") }
        }
        var payload = now.aimaBytes
        payload.append(try be16(serial))
        payload.append(UInt8(command))
        if command == 4 {
            payload.append(UInt8(value))
        } else {
            payload.append(try be16(value))
        }
        return try application(operation: 2, payload: payload)
    }

    private func application(operation: Int, payload: Data) throws -> Data {
        var body = Data([0x40, 0x40, UInt8(operation), 0xFE])
        body.append(try be16(payload.count))
        body.append(payload)
        return try encode(kind: 3, operation: operation, body: body)
    }

    public func decode(_ packet: Data) throws -> Data {
        guard packet.count >= 50, packet.u8(0) == 0x26, packet.u8(1) == 0x26 else {
            throw OpenRideError.invalidArgument("Invalid V2 reply")
        }
        let encrypted = packet.slice(2, packet.count - 32)
        guard encrypted.count % 16 == 0 else {
            throw OpenRideError.invalidArgument("Invalid V2 encrypted block alignment")
        }
        let expected = OpenRideCrypto.hmacSHA256(data: Data(OpenRideCrypto.hex(encrypted).utf8), key: macKey)
        let receivedMac = packet.slice(packet.count - 32, packet.count)
        guard OpenRideCrypto.constantTimeEqual(expected, receivedMac) else {
            throw OpenRideError.authenticationFailed("Invalid reply authentication")
        }
        let plaintext = try OpenRideCrypto.aesCBC(data: encrypted, key: key, iv: iv, encrypt: false)
        guard plaintext.count >= 13, plaintext.u16(7) + 10 == plaintext.count else {
            throw OpenRideError.invalidArgument("Invalid reply length")
        }
        guard xorByte(plaintext) == 0 else {
            throw OpenRideError.invalidArgument("Invalid reply checksum")
        }
        let body = plaintext.slice(9, plaintext.count - 1)
        if body.count >= 2 && body.u16(0) == 0x4040 {
            guard body.count >= 6 && body.u16(4) + 6 == body.count else {
                throw OpenRideError.invalidArgument("Invalid application length")
            }
        }
        return body
    }
}

private struct V1Keys {
    let phoneWrite: Data
    let bikeWrite: Data
    let phoneMac: Data
    let bikeMac: Data
    let phoneIv: Data
    let bikeIv: Data
}

public final class AimaV1Codec {
    private let credentials: VehicleCredentials
    private var phoneRandom = Data()
    private var keys: V1Keys?
    private var counter = 0

    public init(credentials: VehicleCredentials) {
        self.credentials = credentials
    }

    private func header(kind: Int, operation: Int, length: Int) throws -> Data {
        var out = Data([0x25, 0x25, 1, 0, UInt8(kind & 0xFF), UInt8(operation & 0xFF), 1])
        out.append(try be16(length))
        return out
    }

    private func handshakeFrame(operation: Int, payload: Data) throws -> Data {
        var body = Data([UInt8(operation & 0xFF)])
        body.append(try be16(payload.count))
        body.append(payload)
        var data = try header(kind: 1, operation: operation, length: body.count + 1)
        data.append(body)
        data.append(xorByte(data))
        return data
    }

    public func hello(epochSeconds: Int64 = Int64(Date().timeIntervalSince1970)) throws -> Data {
        var rand = Data([
            UInt8((epochSeconds >> 24) & 0xFF),
            UInt8((epochSeconds >> 16) & 0xFF),
            UInt8((epochSeconds >> 8) & 0xFF),
            UInt8(epochSeconds & 0xFF)
        ])
        rand.append(OpenRideCrypto.randomBytes(count: 28))
        phoneRandom = rand
        keys = nil
        counter = 0

        let iv = OpenRideCrypto.randomBytes(count: 16)
        let key16 = Data(Data(credentials.bluetoothKey.utf8).prefix(16))
        var plain = phoneRandom
        plain.append(OpenRideCrypto.sha256(phoneRandom))
        let encrypted = try OpenRideCrypto.aesCBC(data: plain, key: key16, iv: iv, encrypt: true)

        var param = Data([16])
        param.append(iv)
        param.append(encrypted)

        var payload = Data([1, 0, 1])
        payload.append(Data(credentials.userId.utf8))
        payload.append(try be16(1))
        payload.append(try be16(1))
        payload.append(try be16(param.count))
        payload.append(param)
        return try handshakeFrame(operation: 1, payload: payload)
    }

    public func answerChallenge(_ packet: Data) throws -> Data {
        guard phoneRandom.count == 32 else {
            throw OpenRideError.invalidState("Handshake has not started")
        }
        guard packet.count >= 24, packet.u16(7) + 9 == packet.count, xorByte(packet) == 0 else {
            throw OpenRideError.invalidArgument("Invalid challenge frame")
        }
        let firstLength = packet.u16(19)
        let ivSize = packet.u8(21)
        guard ivSize == 16, firstLength > 17, 21 + firstLength + 4 < packet.count else {
            throw OpenRideError.invalidArgument("Malformed V1 challenge")
        }
        let iv = packet.slice(22, 38)
        let key16 = Data(Data(credentials.bluetoothKey.utf8).prefix(16))
        let challenge = try OpenRideCrypto.aesCBC(data: packet.slice(38, 21 + firstLength), key: key16, iv: iv, encrypt: false)
        guard challenge.count == 64,
              OpenRideCrypto.constantTimeEqual(OpenRideCrypto.sha256(challenge.slice(0, 32)), challenge.slice(32, 64)) else {
            throw OpenRideError.authenticationFailed("Invalid vehicle challenge")
        }

        let bikeRandom = challenge.slice(0, 32)
        let keyBytes = Data(credentials.bluetoothKey.utf8)
        var secret = try be16(keyBytes.count)
        secret.append(keyBytes)

        var masterSeed = phoneRandom
        masterSeed.append(bikeRandom)
        let master = OpenRideCrypto.tls12PRF(secret: secret, label: "adb ble master secret", seed: masterSeed, size: 48)

        var expandSeed = bikeRandom
        expandSeed.append(phoneRandom)
        let material = OpenRideCrypto.tls12PRF(secret: master, label: "adb ble key expansion", seed: expandSeed, size: 128)
        let derived = V1Keys(
            phoneWrite: material.slice(0, 16),
            bikeWrite: material.slice(16, 32),
            phoneMac: material.slice(32, 48),
            bikeMac: material.slice(48, 64),
            phoneIv: material.slice(64, 80),
            bikeIv: material.slice(80, 96)
        )

        let secondOffset = firstLength + 23
        let secondLength = packet.u16(secondOffset)
        guard secondLength >= 48, secondOffset + 2 + secondLength <= packet.count - 1 else {
            throw OpenRideError.invalidArgument("Invalid challenge proof length")
        }
        let encrypted = packet.slice(secondOffset + 2, secondOffset + 2 + secondLength - 32)
        let mac = packet.slice(secondOffset + 2 + secondLength - 32, secondOffset + 2 + secondLength)
        guard OpenRideCrypto.constantTimeEqual(OpenRideCrypto.hmacSHA256(data: encrypted, key: derived.bikeMac), mac) else {
            throw OpenRideError.authenticationFailed("Invalid challenge authentication")
        }
        let proof = try OpenRideCrypto.aesCBC(data: encrypted, key: derived.bikeWrite, iv: derived.bikeIv, encrypt: false)
        guard proof.count >= 16 else {
            throw OpenRideError.authenticationFailed("Incomplete V1 challenge proof")
        }
        let response = try OpenRideCrypto.aesCBC(data: proof.slice(0, 16), key: derived.phoneWrite, iv: derived.phoneIv, encrypt: true)
        keys = derived

        var finishPayload = response
        finishPayload.append(OpenRideCrypto.hmacSHA256(data: response, key: derived.phoneMac))
        return try handshakeFrame(operation: 3, payload: finishPayload)
    }

    public func command(serial: Int, command: Int, enabled: Bool, now: LocalTimestamp = .now()) throws -> Data {
        guard [1, 2, 3, 4, 16].contains(command) else {
            throw OpenRideError.invalidArgument("Unsupported V1 command")
        }
        var payload = now.aimaBytes
        payload.append(try be16(serial))
        payload.append(contentsOf: [UInt8(command), enabled ? 1 : 0])
        return try application(operation: 0x85, payload: payload)
    }

    public func query(serial: Int, now: LocalTimestamp = .now()) throws -> Data {
        var payload = now.aimaBytes
        payload.append(try be16(serial))
        payload.append(0x81)
        return try application(operation: 0x86, payload: payload)
    }

    private func application(operation: Int, payload: Data) throws -> Data {
        guard let k = keys else {
            throw OpenRideError.invalidState("Vehicle session is not authenticated")
        }
        guard counter < Int.max else {
            throw OpenRideError.invalidState("Vehicle session must be renewed")
        }
        var iv = Data([
            UInt8((counter >> 24) & 0xFF),
            UInt8((counter >> 16) & 0xFF),
            UInt8((counter >> 8) & 0xFF),
            UInt8(counter & 0xFF)
        ])
        iv.append(OpenRideCrypto.randomBytes(count: 12))
        counter += 1

        var plain = Data([0x40, 0x40, UInt8(operation), 0xFE])
        plain.append(try be16(payload.count))
        plain.append(payload)
        let encrypted = try OpenRideCrypto.aesCBC(data: plain, key: k.phoneWrite, iv: iv, encrypt: true)

        var body = Data([16])
        body.append(iv)
        body.append(encrypted)

        var frame = try header(kind: 3, operation: operation, length: body.count + 32)
        frame.append(body)
        frame.append(OpenRideCrypto.hmacSHA256(data: frame, key: k.phoneMac))
        return frame
    }

    public func decode(_ packet: Data) throws -> Data {
        guard let k = keys else {
            throw OpenRideError.invalidState("Vehicle session is not authenticated")
        }
        guard packet.count >= 74, packet.u16(7) + 9 == packet.count, packet.u8(9) == 16 else {
            throw OpenRideError.invalidArgument("Invalid V1 reply length")
        }
        let data = packet.slice(0, packet.count - 32)
        let receivedMac = packet.slice(packet.count - 32, packet.count)
        guard OpenRideCrypto.constantTimeEqual(OpenRideCrypto.hmacSHA256(data: data, key: k.bikeMac), receivedMac) else {
            throw OpenRideError.authenticationFailed("Invalid reply authentication")
        }
        let result = try OpenRideCrypto.aesCBC(
            data: packet.slice(26, packet.count - 32),
            key: k.bikeWrite,
            iv: packet.slice(10, 26),
            encrypt: false
        )
        guard result.count >= 6, result.u8(0) == 0x40, result.u8(1) == 0x40, result.u16(4) + 6 == result.count else {
            throw OpenRideError.invalidArgument("Invalid application length")
        }
        return result
    }
}

final class AimaFrames {
    private let vehicleProtocol: VehicleProtocol
    private let v2: AimaV2Codec
    private var pending = Data()

    init(protocol vehicleProtocol: VehicleProtocol, v2: AimaV2Codec) {
        self.vehicleProtocol = vehicleProtocol
        self.v2 = v2
    }

    func append(_ fragment: Data) throws -> [Data] {
        guard !fragment.isEmpty, pending.count + fragment.count <= 8192 else {
            throw OpenRideError.invalidArgument("Invalid indication length")
        }
        pending.append(fragment)
        var frames: [Data] = []
        while !pending.isEmpty {
            let size: Int
            if vehicleProtocol == .v1 {
                if pending.count < 9 { break }
                guard pending.u8(0) == 0x25, pending.u8(1) == 0x25 else {
                    throw OpenRideError.invalidArgument("Unexpected V1 frame header")
                }
                let length = 9 + pending.u16(7)
                guard (10...4096).contains(length) else {
                    throw OpenRideError.invalidArgument("Invalid V1 frame length")
                }
                if pending.count < length { break }
                size = length
            } else {
                if pending.count < 50 { break }
                guard pending.u8(0) == 0x26, pending.u8(1) == 0x26 else {
                    throw OpenRideError.invalidArgument("Unexpected V2 frame header")
                }
                let upper = min(pending.count, 4098)
                var matchedLength: Int?
                var candidate = 50
                while candidate <= upper {
                    if (try? v2.decode(pending.slice(0, candidate))) != nil {
                        matchedLength = candidate
                        break
                    }
                    candidate += 16
                }
                guard let found = matchedLength else { break }
                size = found
            }
            frames.append(pending.slice(0, size))
            pending = pending.slice(size, pending.count)
        }
        return frames
    }
}

public final class AimaVehicleDriver: ConfigurableVehicleDriver {
    private let credentials: VehicleCredentials
    private let transport: VehicleTransport
    private let timeoutMs: Int64
    private let v2 = AimaV2Codec()
    private let v1: AimaV1Codec
    private var frames: AimaFrames
    private var inbox: [Data] = []
    private var serial = 0
    private let lockObj = NSRecursiveLock()

    public let supportsUnlock = true
    public private(set) var isAuthorized = false
    public private(set) var isLocked: Bool?
    public private(set) var isPowered: Bool?

    public init(credentials: VehicleCredentials, transport: VehicleTransport, timeoutMs: Int64 = 8_000) throws {
        guard [.v1, .v2, .v3Bind].contains(credentials.vehicleProtocol) else {
            throw OpenRideError.invalidArgument("AimaVehicleDriver only supports V1, V2, V3_BIND")
        }
        self.credentials = credentials
        self.transport = transport
        self.timeoutMs = timeoutMs
        self.v1 = AimaV1Codec(credentials: credentials)
        self.frames = AimaFrames(protocol: credentials.vehicleProtocol, v2: v2)
    }

    private func nextSerial() -> Int {
        serial = serial >= 32767 ? 1 : serial + 1
        return serial
    }

    public func authenticate() throws {
        lockObj.lock()
        defer { lockObj.unlock() }
        isAuthorized = false
        isLocked = nil
        isPowered = nil
        serial = 0
        frames = AimaFrames(protocol: credentials.vehicleProtocol, v2: v2)
        inbox.removeAll()

        do {
            try transport.connect()
            if credentials.vehicleProtocol == .v1 {
                try transport.write(try v1.hello())
                let challenge = try receive { $0.count > 9 && $0.u8(4) == 1 }
                try transport.write(try v1.answerChallenge(challenge))
            } else {
                let isBind = credentials.vehicleProtocol == .v3Bind
                try transport.write(try v2.handshake(credentials: credentials, serial: 1, bind: isBind))
                let operation = isBind ? 1 : 2
                let frame = try receive { candidate in
                    guard let decoded = try? self.v2.decode(candidate) else { return false }
                    return decoded.count >= 2 && decoded.u8(0) == operation
                }
                let reply = try v2.decode(frame)
                guard reply.u8(1) == 1 else {
                    throw OpenRideError.authenticationFailed("车辆拒绝了车主钥匙认证")
                }
            }
            try queryState()
            isAuthorized = true
        } catch {
            close()
            throw error
        }
    }

    public func queryState() throws {
        lockObj.lock()
        defer { lockObj.unlock() }
        let requestSerial = nextSerial()
        discardResponses()
        if credentials.vehicleProtocol == .v1 {
            try transport.write(try v1.query(serial: requestSerial))
        } else {
            try transport.write(try v2.query(serial: requestSerial))
        }
        let expectedOp = credentials.vehicleProtocol == .v1 ? 0x86 : 3
        let frame = try receive { candidate in
            guard self.isApplication(candidate), let decoded = try? self.decodePacket(candidate) else { return false }
            return decoded.count >= 20 && decoded.u16(12) == requestSerial && decoded.u8(2) == expectedOp
        }
        let reply = try decodePacket(frame)
        guard reply.u8(3) == 1 else {
            throw OpenRideError.invalidState("车辆状态读取失败")
        }

        if credentials.vehicleProtocol == .v1 {
            guard reply.count >= 23 else { throw OpenRideError.invalidArgument("V1 状态数据不完整") }
            let count = reply.u8(22)
            guard count <= 32, count * 2 <= reply.count - 23 else {
                throw OpenRideError.invalidArgument("V1 状态条目长度无效")
            }
            var values: [Int: Int] = [:]
            var idx = reply.count - count * 2
            while idx + 1 < reply.count {
                values[reply.u8(idx)] = reply.u8(idx + 1)
                idx += 2
            }
            if let lockByte = values[1], (0...1).contains(lockByte) {
                isLocked = lockByte == 1
            } else {
                isLocked = nil
            }
            if let powerByte = values[2], (0...1).contains(powerByte) {
                isPowered = powerByte == 1
            } else {
                isPowered = nil
            }
        } else {
            guard reply.count >= 25 else { throw OpenRideError.invalidArgument("V2 状态数据不完整") }
            let lockByte = reply.u8(22)
            let powerByte = reply.u8(23)
            isLocked = (0...1).contains(lockByte) ? (lockByte == 1) : nil
            isPowered = (0...1).contains(powerByte) ? (powerByte == 1) : nil
        }

        guard isLocked != nil else {
            throw OpenRideError.invalidState("车辆返回了未知的锁车状态")
        }
    }

    public func unlock() -> VehicleDriverResult { control(command: 2, enabled: false) }
    public func lock() -> VehicleDriverResult { control(command: 2, enabled: true) }
    public func power(_ enabled: Bool) -> VehicleDriverResult { control(command: 3, enabled: enabled) }
    public func find() -> VehicleDriverResult { control(command: 1, enabled: true) }

    public func setFeature(_ feature: VehicleFeature, value: Int) throws -> FeatureValue {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard feature.supports(credentials.vehicleProtocol), feature.values.contains(value) else {
            throw OpenRideError.invalidArgument("当前协议不支持该设置或参数无效")
        }
        guard isAuthorized else {
            throw OpenRideError.invalidState("请先完成车辆认证")
        }
        switch feature {
        case .seatLock, .bootLock:
            guard value == 1 else { throw OpenRideError.invalidArgument("开锁参数必须为 1") }
            let result = control(command: feature == .seatLock ? 4 : 16, enabled: true)
            guard result == .confirmed else {
                throw OpenRideError.invalidState("车辆未确认开锁指令")
            }
        case .nativeSensing:
            let requestSerial = nextSerial()
            discardResponses()
            try transport.write(try v2.sensing(serial: requestSerial, direction: 5, enabled: value == 1))
            let frame = try receive { candidate in
                guard self.isApplication(candidate), let decoded = try? self.decodePacket(candidate) else { return false }
                return decoded.count >= 22 && decoded.u16(12) == requestSerial && decoded.u8(2) == 4 && decoded.u8(20) == 5
            }
            let reply = try decodePacket(frame)
            guard reply.u8(3) == 1, reply.u8(21) == value else {
                throw OpenRideError.invalidState("车辆未确认感应设置")
            }
        case .autoPowerOff:
            let requestSerial = nextSerial()
            discardResponses()
            try transport.write(try v2.setting(serial: requestSerial, command: 1, value: value))
            let frame = try receive { candidate in
                guard self.isApplication(candidate), let decoded = try? self.decodePacket(candidate) else { return false }
                return decoded.count >= 21 && decoded.u16(12) == requestSerial && decoded.u8(2) == 2 && decoded.u8(20) == 1
            }
            let reply = try decodePacket(frame)
            guard reply.u8(3) == 1 else {
                throw OpenRideError.invalidState("车辆未确认自动关机时间")
            }
        default:
            throw OpenRideError.unsupported("当前协议不支持此功能")
        }
        return FeatureValue(value: value, readBack: false)
    }

    public func readFeature(_ feature: VehicleFeature) throws -> FeatureValue {
        throw OpenRideError.unsupported("当前协议不支持单项设置查询")
    }

    private func control(command: Int, enabled: Bool) -> VehicleDriverResult {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard isAuthorized else { return .notAuthorized }
        do {
            let requestSerial = nextSerial()
            discardResponses()
            let packet: Data
            if credentials.vehicleProtocol == .v1 {
                packet = try v1.command(serial: requestSerial, command: command, enabled: enabled)
            } else {
                packet = try v2.command(serial: requestSerial, command: command, enabled: enabled)
            }
            try transport.write(packet)
            let minLen = credentials.vehicleProtocol == .v1 ? 23 : 22
            let expectedOp = credentials.vehicleProtocol == .v1 ? 0x85 : 1
            let frame = try receive { candidate in
                guard self.isApplication(candidate), let decoded = try? self.decodePacket(candidate) else { return false }
                return decoded.count >= minLen && decoded.u16(12) == requestSerial && decoded.u8(2) == expectedOp && decoded.u8(20) == command
            }
            let reply = try decodePacket(frame)
            let paramOffset = credentials.vehicleProtocol == .v1 ? 22 : 21
            guard reply.u8(3) == 1, reply.u8(paramOffset) == (enabled ? 1 : 0) else {
                throw OpenRideError.invalidState("车辆拒绝了控制指令")
            }
            try queryState()
            let confirmed: Bool
            switch command {
            case 2: confirmed = isLocked == enabled
            case 3: confirmed = isPowered == enabled
            default: confirmed = true
            }
            return confirmed ? .confirmed : .failed
        } catch {
            close()
            return .failed
        }
    }

    private func decodePacket(_ packet: Data) throws -> Data {
        credentials.vehicleProtocol == .v1 ? try v1.decode(packet) : try v2.decode(packet)
    }

    private func isApplication(_ packet: Data) -> Bool {
        if credentials.vehicleProtocol == .v1 {
            return packet.count >= 9 && packet.u8(4) == 3
        }
        guard let decoded = try? v2.decode(packet) else { return false }
        return decoded.count >= 2 && decoded.u16(0) == 0x4040
    }

    private func discardResponses() {
        inbox.removeAll()
        frames = AimaFrames(protocol: credentials.vehicleProtocol, v2: v2)
        transport.discardResponses()
    }

    private func receive(accept: (Data) -> Bool) throws -> Data {
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
        while true {
            while !inbox.isEmpty {
                let frame = inbox.removeFirst()
                if accept(frame) { return frame }
            }
            let now = DispatchTime.now().uptimeNanoseconds
            guard deadline > now else {
                throw OpenRideError.timeout("车辆应答超时")
            }
            let remainingMs = Int64((deadline - now) / 1_000_000)
            guard remainingMs > 0 else {
                throw OpenRideError.timeout("车辆应答超时")
            }
            let fragment = try transport.read(timeoutMs: remainingMs)
            inbox.append(contentsOf: try frames.append(fragment))
        }
    }

    public func close() {
        lockObj.lock()
        defer { lockObj.unlock() }
        isAuthorized = false
        isLocked = nil
        isPowered = nil
        inbox.removeAll()
        transport.close()
    }
}
