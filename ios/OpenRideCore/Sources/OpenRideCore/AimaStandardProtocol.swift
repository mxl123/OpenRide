import Foundation

public struct StandardReply: Equatable, Sendable {
    public let command: Int
    public let data: Data

    public init(command: Int, data: Data) {
        self.command = command
        self.data = data
    }
}

/// Shared 7800/7801/7802 envelope used by AIMA Standard & Standard 2.1 protocols.
public final class AimaStandardCodec {
    public init() {}

    public func crc16(_ data: Data) -> Int {
        var crc = 0
        for byte in data {
            crc ^= Int(byte) << 8
            for _ in 0..<8 {
                if (crc & 0x8000) != 0 {
                    crc = ((crc << 1) & 0xFFFF) ^ 0xA8B3
                } else {
                    crc = (crc << 1) & 0xFFFF
                }
            }
        }
        return crc
    }

    public func encode(command: Int, data: Data = Data(), key: Data? = nil) throws -> Data {
        guard (0...255).contains(command), data.count <= 222 else {
            throw OpenRideError.invalidArgument("Invalid standard command or payload length")
        }
        var plain = Data([UInt8(data.count + 2), UInt8(command), 0])
        plain.append(data)
        plain[2] = UInt8(crc16(plain) & 0xFF)
        let body = plain.slice(1, plain.count)
        let encoded: Data
        let padding: Int
        if let key {
            encoded = try OpenRideCrypto.aesECB(data: body, key: key, encrypt: true)
            padding = encoded.count - body.count
        } else {
            encoded = body
            padding = 0
        }
        let flags = UInt8((padding & 0x8F) | (key == nil ? 0 : 0x80))
        var out = Data([flags, UInt8(encoded.count & 0xFF)])
        out.append(encoded)
        return out
    }

    public func decode(_ packet: Data, key: Data? = nil, requireEncryption: Bool? = nil) throws -> StandardReply {
        let mustEncrypt = requireEncryption ?? (key != nil)
        guard packet.count >= 4, packet.u8(1) + 2 == packet.count else {
            throw OpenRideError.invalidArgument("Invalid standard reply length")
        }
        let encrypted = (packet.u8(0) & 0x80) != 0
        guard encrypted || !mustEncrypt else {
            throw OpenRideError.authenticationFailed("Vehicle reply is not encrypted")
        }
        guard (packet.u8(0) & 0x70) == 0 else {
            throw OpenRideError.invalidArgument("Invalid standard reply flags")
        }
        let body: Data
        if encrypted {
            guard let key else {
                throw OpenRideError.invalidState("Missing decryption key for standard reply")
            }
            body = try OpenRideCrypto.aesECB(data: packet.slice(2, packet.count), key: key, encrypt: false)
        } else {
            body = packet.slice(2, packet.count)
        }
        guard body.count >= 2 else {
            throw OpenRideError.invalidArgument("Incomplete standard reply body")
        }
        let padding = packet.u8(0) & 0x7F
        let expectedPadding = packet.count - 2 - body.count
        if encrypted {
            guard padding == expectedPadding || (padding == 0 && expectedPadding == 16) else {
                throw OpenRideError.invalidArgument("Invalid standard padding")
            }
        } else {
            guard padding == 0 else {
                throw OpenRideError.invalidArgument("Invalid unencrypted standard padding")
            }
        }

        var check = Data([UInt8(body.count & 0xFF)])
        check.append(body)
        check[2] = 0
        guard (crc16(check) & 0xFF) == body.u8(1) else {
            throw OpenRideError.invalidArgument("Invalid standard reply checksum")
        }
        return StandardReply(command: body.u8(0), data: body.slice(2, body.count))
    }
}

final class StandardFrames {
    private var pending = Data()

    func append(_ fragment: Data) throws -> [Data] {
        guard !fragment.isEmpty, pending.count + fragment.count <= 2048 else {
            throw OpenRideError.invalidArgument("Invalid standard frame fragment")
        }
        pending.append(fragment)
        var result: [Data] = []
        while pending.count >= 2 {
            let size = pending.u8(1) + 2
            guard (4...258).contains(size) else {
                throw OpenRideError.invalidArgument("Invalid standard frame size: \(size)")
            }
            if pending.count < size { break }
            result.append(pending.slice(0, size))
            pending = pending.slice(size, pending.count)
        }
        return result
    }
}

public enum NfcLearningResult: String, Equatable, Sendable {
    case loading
    case succeeded
    case failed
    case notFound
    case duplicatePrimary
    case duplicateSecondary
    case needPower
    case cancelled
    case timeout
    case unknown

    public var displayTitle: String {
        switch self {
        case .loading: return "请将 NFC 卡片贴近感应区…"
        case .succeeded: return "NFC 钥匙学习成功"
        case .failed: return "NFC 钥匙学习失败"
        case .notFound: return "未检测到 NFC 卡片"
        case .duplicatePrimary: return "此卡片已是主钥匙"
        case .duplicateSecondary: return "此卡片已是副钥匙"
        case .needPower: return "请先开启车辆电源"
        case .cancelled: return "已取消 NFC 学习"
        case .timeout: return "NFC 学习超时"
        case .unknown: return "未知学习状态"
        }
    }
}

public struct AimaNfcSettings: Equatable, Sendable {
    public let ids: [String]
    public let availability: Int

    public init(ids: [String], availability: Int) {
        self.ids = ids
        self.availability = availability
    }

    public var isEnabled: Bool { availability == 0 }
}

public struct AimaSoundSettings: Equatable, Sendable {
    public let effectId: Int
    public let volume: Int?
    public let eggEnabled: Bool
    public let supportedEvents: Int
    public let enabledEvents: Int

    public init(effectId: Int, volume: Int?, eggEnabled: Bool, supportedEvents: Int = 0, enabledEvents: Int = 0) throws {
        guard (0...255).contains(effectId),
              volume == nil || (0...255).contains(volume!),
              (0...15).contains(supportedEvents),
              (0...15).contains(enabledEvents) else {
            throw OpenRideError.invalidArgument("Invalid AIMA sound settings")
        }
        self.effectId = effectId
        self.volume = volume
        self.eggEnabled = eggEnabled
        self.supportedEvents = supportedEvents
        self.enabledEvents = enabledEvents
    }

    public func payload() throws -> Data {
        guard let volume else {
            throw OpenRideError.invalidState("请先读取车辆音效设置")
        }
        return Data([UInt8(effectId), UInt8(volume), eggEnabled ? 1 : 0, UInt8(enabledEvents)])
    }
}

public enum AimaSettingsCodec {
    public static func nfcIds(_ data: Data) throws -> [String] {
        guard data.count >= 12 else {
            throw OpenRideError.invalidArgument("Incomplete NFC key list")
        }
        var results: [String] = []
        for slot in 0..<3 {
            let reversed = Data(data.slice(slot * 4, slot * 4 + 4).reversed())
            let allZero = reversed.allSatisfy { $0 == 0 }
            let allFF = reversed.allSatisfy { $0 == 0xFF }
            if !allZero && !allFF {
                results.append(OpenRideCrypto.hex(reversed))
            }
        }
        return results
    }

    public static func nfcLearning(_ data: Data) -> NfcLearningResult {
        guard let first = data.first else { return .unknown }
        switch first {
        case 0: return .loading
        case 1: return .succeeded
        case 2: return .failed
        case 3: return .notFound
        case 4: return .duplicatePrimary
        case 5: return .duplicateSecondary
        case 6: return .needPower
        default: return .unknown
        }
    }

    public static func sound(_ data: Data) throws -> AimaSoundSettings {
        guard !data.isEmpty else {
            throw OpenRideError.invalidArgument("Empty vehicle sound settings")
        }
        if data.count < 5 {
            return try AimaSoundSettings(effectId: data.u8(0), volume: nil, eggEnabled: false)
        }
        return try AimaSoundSettings(
            effectId: data.u8(0),
            volume: data.u8(1),
            eggEnabled: data.u8(2) == 1,
            supportedEvents: data.u8(3) & 15,
            enabledEvents: data.u8(4) & 15
        )
    }
}

/// K1 resumes an owner session; K0 establishes a new K1 through the vehicle's binding exchange.
public final class AimaStandardVehicleDriver: ConfigurableVehicleDriver {
    private let credentials: VehicleCredentials
    private let transport: VehicleTransport
    private let allowEnrollment: Bool
    private let onKeyEstablished: (VehicleCredentials) -> Void
    private let timeoutMs: Int64
    private let codec = AimaStandardCodec()
    private var sessionKey: Data?
    private var ownerKey: Data?
    private let lockObj = NSRecursiveLock()

    public let supportsUnlock = true
    public private(set) var isAuthorized = false
    public private(set) var isLocked: Bool?
    public private(set) var isPowered: Bool?
    public private(set) var powerOnAlreadyPowered = false

    public init(
        credentials: VehicleCredentials,
        transport: VehicleTransport,
        allowEnrollment: Bool = false,
        onKeyEstablished: @escaping (VehicleCredentials) -> Void = { _ in },
        timeoutMs: Int64 = 4_000
    ) throws {
        guard credentials.vehicleProtocol == .standard || credentials.vehicleProtocol == .standard21 else {
            throw OpenRideError.invalidArgument("AimaStandardVehicleDriver only supports STANDARD protocols")
        }
        self.credentials = credentials
        self.transport = transport
        self.allowEnrollment = allowEnrollment
        self.onKeyEstablished = onKeyEstablished
        self.timeoutMs = timeoutMs
        if let k1 = credentials.k1 {
            self.ownerKey = try OpenRideCrypto.fromHex(k1)
        }
    }

    public func prepareInitialOwner(
        productKey: String? = nil,
        deviceName: String? = nil,
        deviceSecret: String? = nil,
        verifyPhysicalOwner: Bool = true,
        onStage: (Int) -> Void = { _ in }
    ) throws {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard allowEnrollment else { throw OpenRideError.invalidState("未启用车主配对") }
        if ownerKey != nil { return }
        try transport.connect()

        if productKey != nil || deviceName != nil || deviceSecret != nil {
            guard let pk = productKey, let dn = deviceName, let ds = deviceSecret else {
                throw OpenRideError.invalidArgument("IoT 参数不完整")
            }
            let product = Data(pk.utf8)
            let name = Data(dn.utf8)
            let secret = try OpenRideCrypto.fromHex(ds)
            guard (1...255).contains(product.count), (1...255).contains(name.count), (1...255).contains(secret.count) else {
                throw OpenRideError.invalidArgument("IoT 参数长度无效")
            }
            onStage(0)
            var payload = Data([UInt8(product.count)])
            payload.append(product)
            payload.append(UInt8(name.count))
            payload.append(name)
            payload.append(UInt8(secret.count))
            payload.append(secret)
            let reply = try exchange(channel: 4, command: 13, data: payload, key: nil, responseTimeoutMs: 10_000).data
            guard !reply.isEmpty, reply.u8(0) == 0 else {
                throw OpenRideError.invalidState("车辆未接受 IoT 配置")
            }
        }

        if verifyPhysicalOwner {
            onStage(1)
            let modern = credentials.vehicleProtocol == .standard21
            let reply = try exchange(
                channel: 0,
                command: modern ? 22 : 6,
                data: modern ? Data([0]) : Data(),
                key: nil,
                responseTimeoutMs: 20_000
            ).data
            guard !reply.isEmpty, reply.u8(0) == 0 else {
                throw OpenRideError.invalidState("车辆未确认现场车主验证")
            }
        }
        onStage(2)
    }

    public func authenticate() throws {
        lockObj.lock()
        defer { lockObj.unlock() }
        isAuthorized = false
        isLocked = nil
        isPowered = nil
        sessionKey = nil
        powerOnAlreadyPowered = false

        do {
            try transport.connect()
            if ownerKey == nil {
                guard allowEnrollment else {
                    throw OpenRideError.invalidState("请手动连接以建立车主钥匙 K1")
                }
                try enroll()
            } else {
                guard let key = ownerKey else {
                    throw OpenRideError.invalidState("缺少车主钥匙 K1")
                }
                let random = OpenRideCrypto.randomBytes(count: 16)
                try transport.selectChannel(0)
                transport.discardResponses()
                var payload = random
                var hashInput = random
                hashInput.append(key)
                payload.append(OpenRideCrypto.sha256(hashInput))
                try transport.write(try codec.encode(command: 5, data: payload))
                Thread.sleep(forTimeInterval: 0.2)
                let reply = try exchange(channel: 0, command: 3, data: Data([0]), key: key)
                guard reply.data.count >= 16 else {
                    throw OpenRideError.authenticationFailed("车辆认证挑战无效")
                }
                var sessionInput = key
                sessionInput.append(reply.data.slice(0, 16))
                sessionKey = OpenRideCrypto.sha256(sessionInput).slice(0, 16)
            }
            isAuthorized = true
            try? queryState()
        } catch {
            close()
            throw error
        }
    }

    private func enroll() throws {
        guard let k0Hex = credentials.k0 else {
            throw OpenRideError.invalidState("缺少出厂密钥 K0")
        }
        let factory = try OpenRideCrypto.fromHex(k0Hex)
        let phoneRandom = OpenRideCrypto.randomBytes(count: 16)
        var reqPayload = phoneRandom
        var reqProofInput = phoneRandom
        reqProofInput.append(factory)
        reqPayload.append(OpenRideCrypto.sha256(reqProofInput))

        let response = try exchange(channel: 0, command: 1, data: reqPayload, key: nil)
        guard response.data.count >= 48 else {
            throw OpenRideError.authenticationFailed("车辆拒绝绑定请求")
        }
        let bikeRandom = response.data.slice(0, 16)
        let proof = response.data.slice(16, 48)
        var bikeProofInput = bikeRandom
        bikeProofInput.append(factory)
        guard OpenRideCrypto.constantTimeEqual(OpenRideCrypto.sha256(bikeProofInput), proof) else {
            throw OpenRideError.authenticationFailed("车辆拒绝了出厂密钥 K0")
        }

        var k1Input = phoneRandom
        k1Input.append(bikeRandom)
        k1Input.append(factory)
        let establishedKey = OpenRideCrypto.sha256(k1Input).slice(0, 16)

        let confirmed = try exchange(channel: 0, command: 2, data: Data([0]), key: establishedKey)
        guard confirmed.data.count >= 16 else {
            throw OpenRideError.authenticationFailed("车辆未确认车主钥匙绑定")
        }
        ownerKey = establishedKey
        var sessionInput = establishedKey
        sessionInput.append(confirmed.data.slice(0, 16))
        sessionKey = OpenRideCrypto.sha256(sessionInput).slice(0, 16)

        let saved = try VehicleCredentials(
            protocol: credentials.vehicleProtocol,
            k0: credentials.k0,
            k1: OpenRideCrypto.hex(establishedKey)
        )
        onKeyEstablished(saved)
    }

    public func queryState() throws {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard let key = sessionKey else {
            throw OpenRideError.invalidState("请先完成车辆认证")
        }
        isLocked = nil
        isPowered = nil
        var firstError: Error?

        do {
            let guardData = try exchange(channel: 2, command: 8, data: Data(), key: key).data
            guard !guardData.isEmpty, (0...3).contains(guardData.u8(0)) else {
                throw OpenRideError.invalidState("未知的车辆设防状态")
            }
            isLocked = guardData.u8(0) != 0
        } catch {
            if firstError == nil { firstError = error }
        }

        do {
            let powerData = try exchange(channel: 2, command: 2, data: Data(), key: key).data
            guard !powerData.isEmpty else {
                throw OpenRideError.invalidState("车辆电源状态为空")
            }
            isPowered = powerData.u8(0) > 0
        } catch {
            if firstError == nil { firstError = error }
        }

        if isPowered == true {
            isLocked = false
        }
        if let firstError { throw firstError }
    }

    public func unlock() -> VehicleDriverResult { control(command: 1, value: 0) }
    public func lock() -> VehicleDriverResult { control(command: 1, value: 1) }

    public func power(_ enabled: Bool) -> VehicleDriverResult {
        powerOnAlreadyPowered = false
        return control(command: 2, value: enabled ? 1 : 0)
    }

    public func find() -> VehicleDriverResult { control(command: 4, value: 1) }

    public func setFeature(_ feature: VehicleFeature, value: Int) throws -> FeatureValue {
        lockObj.lock()
        defer { lockObj.unlock() }
        var payload = try feature.standardPayload(value: value)
        guard isAuthorized, let key = sessionKey else {
            throw OpenRideError.invalidState("请先完成车辆认证")
        }
        if feature == .batteryCapacity {
            let current = try exchange(channel: 2, command: 50, data: Data(), key: key).data
            guard current.count >= 2, current.u8(0) != 255 else {
                throw OpenRideError.invalidState("无法读取电池电压配置")
            }
            payload = Data([UInt8(current.u8(0)), UInt8(value & 0xFF)])
        }
        let reply = try exchange(channel: 1, command: feature.standardCommand, data: payload, key: key).data
        guard !reply.isEmpty else {
            throw OpenRideError.invalidState("车辆设置应答为空")
        }
        if reply.u8(0) != 0 {
            throw OpenRideError.commandRejected(status: reply.u8(0))
        }
        if feature == .batteryCapacity {
            let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
            repeat {
                let confirmed = try readFeature(feature)
                if confirmed.value == value { return confirmed }
                Thread.sleep(forTimeInterval: 0.25)
            } while DispatchTime.now().uptimeNanoseconds < deadline
            throw OpenRideError.timeout("车辆未确认电池容量校准结果")
        }
        return FeatureValue(value: value, readBack: false)
    }

    public func readFeature(_ feature: VehicleFeature) throws -> FeatureValue {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard isAuthorized, let key = sessionKey else {
            throw OpenRideError.invalidState("请先完成车辆认证")
        }
        guard let queryCmd = feature.queryCommand else {
            throw OpenRideError.unsupported("该功能不支持单独读取")
        }
        let data = try exchange(channel: 2, command: queryCmd, data: Data(), key: key).data
        guard !data.isEmpty else {
            throw OpenRideError.invalidState("车辆设置应答为空")
        }
        let value: Int
        if feature == .autoPowerOff {
            guard data.count >= 2 else { throw OpenRideError.invalidArgument("自动关机时间应答不完整") }
            value = data.le16(0)
        } else if feature == .batteryCapacity {
            guard data.count >= 2 else { throw OpenRideError.invalidArgument("电池容量应答不完整") }
            value = data.u8(1)
        } else {
            value = data.u8(0)
        }
        guard feature.values.contains(value) else {
            throw OpenRideError.invalidArgument("车辆返回了未知的设置值")
        }
        return FeatureValue(value: value, readBack: true)
    }

    public func readNfc() throws -> AimaNfcSettings {
        lockObj.lock()
        defer { lockObj.unlock() }
        let ids = try AimaSettingsCodec.nfcIds(try execute(channel: 2, command: 36, data: Data()).data)
        let avail = try execute(channel: 2, command: 37, data: Data()).data
        guard !avail.isEmpty else { throw OpenRideError.invalidState("NFC 状态应答为空") }
        return AimaNfcSettings(ids: ids, availability: avail.u8(0))
    }

    public func setNfcEnabled(_ enabled: Bool) throws -> AimaNfcSettings {
        lockObj.lock()
        defer { lockObj.unlock() }
        let reply = try execute(channel: 1, command: 39, data: Data([enabled ? 0 : 1])).data
        guard !reply.isEmpty else { throw OpenRideError.invalidState("NFC 设置应答为空") }
        if reply.u8(0) != 0 { throw OpenRideError.commandRejected(status: reply.u8(0)) }
        return try readNfc()
    }

    public func deleteNfc(id: String) throws -> AimaNfcSettings {
        lockObj.lock()
        defer { lockObj.unlock() }
        let bytes = try OpenRideCrypto.fromHex(id)
        guard bytes.count == 4 else { throw OpenRideError.invalidArgument("NFC ID 格式无效") }
        let reply = try execute(channel: 1, command: 37, data: bytes).data
        guard !reply.isEmpty else { throw OpenRideError.invalidState("NFC 删除应答为空") }
        if reply.u8(0) != 0 { throw OpenRideError.commandRejected(status: reply.u8(0)) }
        return try readNfc()
    }

    public func learnNfc(slot: Int, cancelled: () -> Bool = { false }) throws -> NfcLearningResult {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard isAuthorized, let key = sessionKey else {
            throw OpenRideError.invalidState("请先完成车辆认证")
        }
        guard (1...3).contains(slot) else {
            throw OpenRideError.invalidArgument("NFC 槽位必须为 1–3")
        }
        try transport.selectChannel(1)
        transport.discardResponses()
        let frames = StandardFrames()
        try transport.write(try codec.encode(command: 36, data: Data([UInt8(slot)]), key: key))
        let deadline = DispatchTime.now().uptimeNanoseconds + 20_000_000_000
        var stopping = false

        while true {
            if cancelled() && !stopping {
                try transport.write(try codec.encode(command: 38, data: Data(), key: key))
                stopping = true
            }
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= deadline {
                let stopReply = try exchange(channel: 1, command: 38, data: Data(), key: key).data
                guard !stopReply.isEmpty, stopReply.u8(0) == 0 else {
                    throw OpenRideError.invalidState("无法停止 NFC 学习")
                }
                return stopping ? .cancelled : .timeout
            }
            let remainingMs = Int64((deadline - now) / 1_000_000)
            let fragment: Data
            do {
                fragment = try transport.read(timeoutMs: min(remainingMs, 250))
            } catch OpenRideError.timeout {
                continue
            }
            for frame in try frames.append(fragment) {
                let response = try codec.decode(frame, key: key)
                if response.command == 0xA6 && stopping {
                    guard !response.data.isEmpty else { throw OpenRideError.invalidState("NFC 取消应答为空") }
                    if response.data.u8(0) != 0 { throw OpenRideError.commandRejected(status: response.data.u8(0)) }
                    return .cancelled
                }
                if response.command == 0xA4 {
                    let result = AimaSettingsCodec.nfcLearning(response.data)
                    if result != .loading { return result }
                }
            }
        }
    }

    public func readSound() throws -> AimaSoundSettings {
        lockObj.lock()
        defer { lockObj.unlock() }
        return try AimaSettingsCodec.sound(try execute(channel: 2, command: 25, data: Data()).data)
    }

    public func writeSound(_ settings: AimaSoundSettings) throws -> AimaSoundSettings {
        lockObj.lock()
        defer { lockObj.unlock() }
        let reply = try execute(channel: 1, command: 25, data: try settings.payload()).data
        guard !reply.isEmpty else { throw OpenRideError.invalidState("音效设置应答为空") }
        if reply.u8(0) != 0 { throw OpenRideError.commandRejected(status: reply.u8(0)) }
        return try readSound()
    }

    public func playSound(effectId: Int) throws {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard (0...255).contains(effectId) else { throw OpenRideError.invalidArgument("音效编号无效") }
        let reply = try execute(channel: 1, command: 16, data: Data([0, UInt8(effectId)])).data
        guard !reply.isEmpty else { throw OpenRideError.invalidState("音效试听应答为空") }
        if reply.u8(0) != 0 { throw OpenRideError.commandRejected(status: reply.u8(0)) }
    }

    public func execute(
        channel: Int,
        command: Int,
        data: Data,
        responseTimeoutMs: Int64? = nil,
        cancelled: () -> Bool = { false }
    ) throws -> StandardReply {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard isAuthorized, let key = sessionKey else {
            throw OpenRideError.invalidState("请先完成车辆认证")
        }
        guard (1...2).contains(channel), (1...127).contains(command) else {
            throw OpenRideError.invalidArgument("无效的通道或指令编号")
        }
        let waitMs = responseTimeoutMs ?? timeoutMs
        guard (1...60_000).contains(waitMs) else {
            throw OpenRideError.invalidArgument("无效的超时时间")
        }
        return try exchange(channel: channel, command: command, data: data, key: key, responseTimeoutMs: waitMs, cancelled: cancelled)
    }

    private func control(command: Int, value: Int) -> VehicleDriverResult {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard isAuthorized, let key = sessionKey else { return .notAuthorized }
        var written = false
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
        let attemptTimeout = max(1, timeoutMs / 3)

        do {
            let payload = command == 4 ? Data([1, 3]) : Data([UInt8(value & 0xFF)])
            var reply: StandardReply?
            do {
                reply = try exchange(
                    channel: 1,
                    command: command,
                    data: payload,
                    key: key,
                    responseTimeoutMs: attemptTimeout,
                    onWritten: { written = true }
                )
            } catch OpenRideError.timeout {
                reply = nil
            }

            if let reply {
                guard !reply.data.isEmpty else { throw OpenRideError.invalidArgument("空指令应答") }
                if command == 2 && value == 1 && (0...1).contains(reply.data.u8(0)) {
                    powerOnAlreadyPowered = reply.data.u8(0) == 1
                    isPowered = true
                    isLocked = false
                    return .confirmed
                }
                if reply.data.u8(0) != 0 {
                    return .failed
                }
            }
            if command == 4 {
                return reply != nil ? .confirmed : .sent
            }
            if command == 1 {
                isLocked = nil
                isPowered = nil
            } else {
                isPowered = nil
            }

            for attempt in 0..<3 {
                let now = DispatchTime.now().uptimeNanoseconds
                if now >= deadline { break }
                let remaining = Int64((deadline - now) / 1_000_000)
                if remaining <= 0 { break }
                do {
                    let queryCmd = command == 1 ? 8 : 2
                    let data = try exchange(channel: 2, command: queryCmd, data: Data(), key: key, responseTimeoutMs: min(remaining, attemptTimeout)).data
                    guard !data.isEmpty, (command != 1 || (0...3).contains(data.u8(0))) else {
                        throw OpenRideError.invalidArgument("未知车辆状态")
                    }
                    if command == 1 {
                        isLocked = data.u8(0) != 0
                    } else {
                        isPowered = data.u8(0) > 0
                        if isPowered == true { isLocked = false }
                    }
                    let matched = (command == 1) ? (isLocked == (value != 0)) : (isPowered == (value != 0))
                    if matched { return .confirmed }
                } catch OpenRideError.timeout {
                    // retry state read
                }
                let nowAfter = DispatchTime.now().uptimeNanoseconds
                let remainingAfter: Int64 = deadline > nowAfter ? Int64((deadline - nowAfter) / 1_000_000) : 0
                let pauseMs = min(500, max(1, timeoutMs / 4), remainingAfter)
                if attempt < 2 && pauseMs > 0 {
                    Thread.sleep(forTimeInterval: Double(pauseMs) / 1000.0)
                }
            }
            return .sent
        } catch OpenRideError.invalidArgument, OpenRideError.cryptoFailure, OpenRideError.authenticationFailed {
            close()
            return .failed
        } catch {
            if written {
                if command == 1 { isLocked = nil; isPowered = nil }
                else if command == 2 { isPowered = nil }
                return .sent
            }
            close()
            return .failed
        }
    }

    private func exchange(
        channel: Int,
        command: Int,
        data: Data,
        key: Data?,
        responseTimeoutMs: Int64? = nil,
        cancelled: () -> Bool = { false },
        accepts: (Data) -> Bool = { _ in true },
        onWritten: () -> Void = {}
    ) throws -> StandardReply {
        if cancelled() { throw OpenRideError.cancelled }
        try transport.selectChannel(channel)
        transport.discardResponses()
        let frames = StandardFrames()
        try transport.write(try codec.encode(command: command, data: data, key: key))
        onWritten()

        let waitMs = responseTimeoutMs ?? timeoutMs
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(waitMs) * 1_000_000
        while true {
            if cancelled() { throw OpenRideError.cancelled }
            let now = DispatchTime.now().uptimeNanoseconds
            guard deadline > now else {
                throw OpenRideError.timeout("车辆应答超时")
            }
            let remainingMs = Int64((deadline - now) / 1_000_000)
            guard remainingMs > 0 else {
                throw OpenRideError.timeout("车辆应答超时")
            }
            let fragment: Data
            do {
                fragment = try transport.read(timeoutMs: min(remainingMs, 250))
            } catch OpenRideError.timeout {
                continue
            }
            for frame in try frames.append(fragment) {
                let response = try codec.decode(frame, key: key)
                if response.command == (command | 0x80) && accepts(response.data) {
                    return response
                }
            }
        }
    }

    public func close() {
        lockObj.lock()
        defer { lockObj.unlock() }
        isAuthorized = false
        isLocked = nil
        isPowered = nil
        sessionKey = nil
        transport.close()
    }
}
