import Foundation

public struct YadeaTtpState: Equatable, Sendable {
    public let locked: Bool?
    public let powered: Bool?

    public init(locked: Bool?, powered: Bool?) {
        self.locked = locked
        self.powered = powered
    }
}

/// Token authentication and 5944/3E command framing used by the Yadea bicycle SDK.
public final class YadeaTtpCodec {
    public init() {}

    public func authentication(token: Data, now: LocalTimestamp = .now()) throws -> Data {
        guard token.count == 16, (2000...2099).contains(now.year) else {
            throw OpenRideError.invalidArgument("Invalid Yadea TTP token or timestamp")
        }
        var data = token
        data.append(contentsOf: [
            bcdByte(now.year - 2000),
            bcdByte(now.month),
            bcdByte(now.day),
            bcdByte(now.hour),
            bcdByte(now.minute),
            bcdByte(now.second),
            0x7F,
            0x10
        ])
        data.append(contentsOf: [UInt8](repeating: 0xFF, count: 7))
        data.append(xorByte(data))
        return data
    }

    public func command(_ command: Int, bindingType: Int = 1) throws -> Data {
        guard [1, 2, 3, 4, 5, 6, 9, 13].contains(command), (0...7).contains(bindingType) else {
            throw OpenRideError.invalidArgument("Invalid Yadea TTP command or binding type")
        }
        var body = [UInt8](repeating: 0xFF, count: 30)
        body[0] = 1
        body[1] = 0
        body[2] = 8
        body[3] = 8
        body[4] = UInt8(((command == 13 ? 1 : 3) << 6) | (bindingType << 3))
        if command == 5 {
            body[6] = 0xFD
        } else if command != 13 {
            let code: UInt8
            switch command {
            case 1: code = 2
            case 2: code = 3
            case 3: code = 0
            case 4: code = 1
            case 6: code = 4
            default: code = 7
            }
            body[7] = code
        }
        var checked = Data([0x3E, UInt8(body.count)])
        checked.append(contentsOf: body)
        let checksum = UInt8(checked.reduce(0) { ($0 + Int($1)) & 0xFF })
        var frame = Data([0x59, 0x44])
        frame.append(checked)
        frame.append(contentsOf: [checksum, 0x4B, 0x4A])
        return frame
    }

    public func decodeState(_ frame: Data) throws -> YadeaTtpState {
        guard frame.count >= 12, frame.u16(0) == 0x5944, frame.u8(3) + 7 == frame.count else {
            throw OpenRideError.invalidArgument("Invalid Yadea state length")
        }
        guard frame.u16(frame.count - 2) == 0x4B4A else {
            throw OpenRideError.invalidArgument("Invalid Yadea state trailer")
        }
        let end = frame.count - 3
        let sum = frame.slice(2, end).reduce(0) { ($0 + Int($1)) & 0xFF }
        guard sum == frame.u8(end) else {
            throw OpenRideError.invalidArgument("Invalid Yadea state checksum")
        }
        let locked: Bool?
        if end > 77 {
            switch frame.u8(77) & 3 {
            case 0: locked = false
            case 1: locked = true
            default: locked = nil
            }
        } else {
            locked = nil
        }
        let powered: Bool?
        if end > 78 {
            switch frame.u8(78) & 31 {
            case 0...7: powered = true
            case 8...16: powered = false
            default: powered = nil
            }
        } else {
            powered = nil
        }
        return YadeaTtpState(locked: locked, powered: powered)
    }
}

final class YadeaTtpFrames {
    private var pending = Data()

    func append(_ fragment: Data) throws -> [Data] {
        guard !fragment.isEmpty, pending.count + fragment.count <= 4096 else {
            throw OpenRideError.invalidArgument("Invalid Yadea fragment")
        }
        pending.append(fragment)
        var result: [Data] = []
        while pending.count >= 4 {
            guard pending.u16(0) == 0x5944 else {
                throw OpenRideError.invalidArgument("Unexpected Yadea notification")
            }
            let size = pending.u8(3) + 7
            if pending.count < size { break }
            result.append(pending.slice(0, size))
            pending = pending.slice(size, pending.count)
        }
        return result
    }
}

/// Curated Yadea TTP & Classic vehicle settings matching the 8.8.14 SDK frame specification.
public enum YadeaQuickSetting: String, CaseIterable, Identifiable, Sendable {
    case openSeat
    case openBoot
    case sideStandOn
    case sideStandOff
    case pushAssistOn
    case pushAssistOff
    case energyRecoveryOn
    case energyRecoveryOff
    case autoHeadlightOn
    case autoHeadlightOff
    case turnSignalResetOn
    case turnSignalResetOff
    case autoLockOn
    case autoLockOff
    case alarmSoundOn
    case alarmSoundOff
    case guideHomeOn
    case guideHomeOff
    case cruiseOn
    case cruiseOff
    case hillAssistOn
    case hillAssistOff
    case descentAssistOn
    case descentAssistOff
    case unitKm
    case unitMiles
    case classicDiagnosis
    case classicTripReset

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .openSeat: return "打开座桶"
        case .openBoot: return "打开尾箱"
        case .sideStandOn: return "开启侧撑感应"
        case .sideStandOff: return "关闭侧撑感应"
        case .pushAssistOn: return "开启推行模式"
        case .pushAssistOff: return "关闭推行模式"
        case .energyRecoveryOn: return "开启能量回收"
        case .energyRecoveryOff: return "关闭能量回收"
        case .autoHeadlightOn: return "开启自动大灯"
        case .autoHeadlightOff: return "关闭自动大灯"
        case .turnSignalResetOn: return "开启转向灯自动复位"
        case .turnSignalResetOff: return "关闭转向灯自动复位"
        case .autoLockOn: return "开启离车自动锁定"
        case .autoLockOff: return "关闭离车自动锁定"
        case .alarmSoundOn: return "开启报警声音"
        case .alarmSoundOff: return "关闭报警声音"
        case .guideHomeOn: return "开启伴我回家"
        case .guideHomeOff: return "关闭伴我回家"
        case .cruiseOn: return "开启定速巡航"
        case .cruiseOff: return "关闭定速巡航"
        case .hillAssistOn: return "开启坡道辅助"
        case .hillAssistOff: return "关闭坡道辅助"
        case .descentAssistOn: return "开启陡坡缓降"
        case .descentAssistOff: return "关闭陡坡缓降"
        case .unitKm: return "使用公里"
        case .unitMiles: return "使用英里"
        case .classicDiagnosis: return "车辆自检"
        case .classicTripReset: return "清除本次里程"
        }
    }

    public var isClassicOnly: Bool {
        self == .classicDiagnosis || self == .classicTripReset
    }

    var ttpSuffixHex: String? {
        switch self {
        case .openBoot: return "FFFF05FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF"
        case .openSeat: return "FFFF07FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF"
        case .sideStandOn: return "FFFFFFFFFFDFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF"
        case .sideStandOff: return "FFFFFFFFFFCFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF"
        case .pushAssistOn: return "FFFFFFFFFF7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF"
        case .pushAssistOff: return "FFFFFFFFFF3FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF"
        case .energyRecoveryOn: return "FFFFFFFFFFFFFDFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF"
        case .energyRecoveryOff: return "FFFFFFFFFFFFFCFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF"
        case .turnSignalResetOn: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFDFFFFFFFFFFFFFFFFFFFF"
        case .turnSignalResetOff: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFCFFFFFFFFFFFFFFFFFFFF"
        case .autoHeadlightOn: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFF7FFFFFFFFFFFFFFFFFFFF"
        case .autoHeadlightOff: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFF3FFFFFFFFFFFFFFFFFFFF"
        case .autoLockOn: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFDFFFFFFFFFFFFFFF"
        case .autoLockOff: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFCFFFFFFFFFFFFFFF"
        case .alarmSoundOn: return "FFFFFFFFFFFFFFFF7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF"
        case .alarmSoundOff: return "FFFFFFFFFFFFFFFF3FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF"
        case .guideHomeOn: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFD"
        case .guideHomeOff: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFC"
        case .unitKm: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF7"
        case .unitMiles: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF3"
        case .cruiseOn: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFD"
        case .cruiseOff: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFC"
        case .descentAssistOn: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF7"
        case .descentAssistOff: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF3"
        case .hillAssistOn: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFDF"
        case .hillAssistOff: return "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFCF"
        case .classicDiagnosis, .classicTripReset: return nil
        }
    }

    public func ttpFrame(bindingType: Int = 1) throws -> Data {
        guard (0...7).contains(bindingType), let hex = ttpSuffixHex else {
            throw OpenRideError.unsupported("当前设置不适用于雅迪 TTP 协议")
        }
        let suffix = try OpenRideCrypto.fromHex(hex)
        var body = Data([1, 0, 8, 8, UInt8((3 << 6) | (bindingType << 3))])
        body.append(suffix)
        guard body.count <= 255 else {
            throw OpenRideError.invalidArgument("Setting payload too large")
        }
        var checked = Data([0x3E, UInt8(body.count)])
        checked.append(body)
        let sum = UInt8(checked.reduce(0) { ($0 + Int($1)) & 0xFF })
        var frame = Data([0x59, 0x44])
        frame.append(checked)
        frame.append(contentsOf: [sum, 0x4B, 0x4A])
        return frame
    }
}

func authenticateYadeaToken(
    credentials: VehicleCredentials,
    transport: VehicleTransport,
    timeoutMs: Int64,
    clock: () -> LocalTimestamp
) throws {
    try transport.selectChannel(0)
    let challenge = try transport.readValue()
    guard challenge.count > 10, challenge.u8(9) < 255, challenge.u8(10) < 255,
          !(challenge.count == 14 && challenge.u8(9) == 0x41 && challenge.u8(10) == 5) else {
        throw OpenRideError.authenticationFailed("该雅迪模块不使用令牌认证，请尝试切换为雅迪 Classic")
    }
    transport.discardResponses()
    let token = try OpenRideCrypto.fromHex(credentials.bluetoothKey)
    try transport.write(try YadeaTtpCodec().authentication(token: token, now: clock()))

    var response = Data()
    let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
    while response.count < 5 {
        let now = DispatchTime.now().uptimeNanoseconds
        guard deadline > now else { throw OpenRideError.timeout("雅迪认证超时") }
        let remainingMs = Int64((deadline - now) / 1_000_000)
        guard remainingMs > 0 else { throw OpenRideError.timeout("雅迪认证超时") }
        response.append(try transport.read(timeoutMs: remainingMs))
        guard response.count <= 64 else {
            throw OpenRideError.authenticationFailed("雅迪认证应答异常")
        }
    }
    guard response.u16(0) == 0x5A96, response.u8(4) == 0 else {
        throw OpenRideError.authenticationFailed("车辆拒绝了雅迪车主令牌")
    }
}

public final class YadeaTtpVehicleDriver: ConfigurableVehicleDriver {
    private let credentials: VehicleCredentials
    private let transport: VehicleTransport
    private let timeoutMs: Int64
    private let clock: () -> LocalTimestamp
    private let codec = YadeaTtpCodec()
    private let lockObj = NSRecursiveLock()

    public let supportsUnlock = true
    public private(set) var isAuthorized = false
    public private(set) var isLocked: Bool?
    public private(set) var isPowered: Bool?

    public init(
        credentials: VehicleCredentials,
        transport: VehicleTransport,
        timeoutMs: Int64 = 8_000,
        clock: @escaping () -> LocalTimestamp = { .now() }
    ) throws {
        guard credentials.vehicleProtocol == .yadeaTtp else {
            throw OpenRideError.invalidArgument("YadeaTtpVehicleDriver requires YADEA_TTP")
        }
        self.credentials = credentials
        self.transport = transport
        self.timeoutMs = timeoutMs
        self.clock = clock
    }

    public func authenticate() throws {
        lockObj.lock()
        defer { lockObj.unlock() }
        isAuthorized = false
        isLocked = nil
        isPowered = nil
        do {
            try transport.connect()
            try authenticateYadeaToken(credentials: credentials, transport: transport, timeoutMs: timeoutMs, clock: clock)
            isAuthorized = true
            try? queryState()
        } catch {
            close()
            throw error
        }
    }

    public func queryState() throws {
        try refreshState(waitMs: timeoutMs)
    }

    private func refreshState(waitMs: Int64) throws {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard isAuthorized else { throw OpenRideError.invalidState("请先完成车辆认证") }
        try transport.selectChannel(1)
        transport.discardResponses()
        let frames = YadeaTtpFrames()
        try transport.write(try codec.command(13, bindingType: credentials.bindingType))
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(waitMs) * 1_000_000
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard deadline > now else { throw OpenRideError.timeout("雅迪状态查询超时") }
            let remainingMs = Int64((deadline - now) / 1_000_000)
            guard remainingMs > 0 else { throw OpenRideError.timeout("雅迪状态查询超时") }
            for frame in try frames.append(try transport.read(timeoutMs: remainingMs)) {
                let state = try codec.decodeState(frame)
                isLocked = state.locked
                isPowered = state.powered
                return
            }
        }
    }

    public func unlock() -> VehicleDriverResult { control(4) }
    public func lock() -> VehicleDriverResult { control(3) }
    public func power(_ enabled: Bool) -> VehicleDriverResult { control(enabled ? 1 : 2) }
    public func find() -> VehicleDriverResult { control(5) }

    private func control(_ command: Int) -> VehicleDriverResult {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard isAuthorized else { return .notAuthorized }
        var written = false
        do {
            let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
            try transport.selectChannel(1)
            try transport.write(try codec.command(command, bindingType: credentials.bindingType))
            written = true
            if command == 5 { return .sent }
            if (1...2).contains(command) { isPowered = nil }
            if (3...4).contains(command) { isLocked = nil }
            for attempt in 0..<3 {
                let now = DispatchTime.now().uptimeNanoseconds
                guard deadline > now else { break }
                let remainingMs = Int64((deadline - now) / 1_000_000)
                guard remainingMs > 0 else { break }
                try refreshState(waitMs: remainingMs)
                let confirmed: Bool
                switch command {
                case 1: confirmed = isPowered == true
                case 2: confirmed = isPowered == false
                case 3: confirmed = isLocked == true
                case 4: confirmed = isLocked == false
                default: confirmed = true
                }
                if confirmed { return .confirmed }
                if attempt < 2 {
                    Thread.sleep(forTimeInterval: 0.15)
                }
            }
            return .sent
        } catch {
            if written { return .sent }
            close()
            return .failed
        }
    }

    public func setFeature(_ feature: VehicleFeature, value: Int) throws -> FeatureValue {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard feature == .seatLock, value == 1 else {
            throw OpenRideError.unsupported("当前雅迪 TTP 协议不支持此功能")
        }
        guard isAuthorized else { throw OpenRideError.invalidState("请先完成车辆认证") }
        guard control(9) == .confirmed else {
            throw OpenRideError.invalidState("无法发送座桶锁指令")
        }
        return FeatureValue(value: 1, readBack: false)
    }

    public func readFeature(_ feature: VehicleFeature) throws -> FeatureValue {
        throw OpenRideError.unsupported("雅迪 TTP 不支持单项设置读取")
    }

    public func sendQuickSetting(_ setting: YadeaQuickSetting) throws {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard isAuthorized else { throw OpenRideError.invalidState("请先完成车辆认证") }
        let frame = try setting.ttpFrame(bindingType: credentials.bindingType)
        try transport.selectChannel(1)
        transport.discardResponses()
        try transport.write(frame)
    }

    public func close() {
        lockObj.lock()
        defer { lockObj.unlock() }
        isAuthorized = false
        isLocked = nil
        isPowered = nil
        transport.close()
    }
}

// MARK: - Yadea Classic

public struct YadeaClassicState: Equatable, Sendable {
    public let locked: Bool?
    public let powered: Bool?
}

public final class YadeaClassicCodec {
    public init() {}

    public func authentication(address: String, challenge: Data, now: LocalTimestamp = .now()) throws -> Data {
        guard let normalized = CloudMacNormalizer.normalizeMac(address), challenge.count >= 3 else {
            throw OpenRideError.invalidArgument("Invalid Classic MAC address or challenge")
        }
        let mac = try OpenRideCrypto.fromHex(normalized.replacingOccurrences(of: ":", with: ""))
        let c0 = Int(Int8(bitPattern: challenge[challenge.startIndex]))
        let c1 = Int(Int8(bitPattern: challenge[challenge.startIndex + 1]))
        let c2 = challenge.u8(2)
        let random = (c0 << 16) + (c1 << 8) + c2
        let time = (now.hour << 16) | (now.minute << 8) | now.second
        let mixed = random | time

        func word(_ offset: Int) -> Int {
            (mac.u8(offset) << 16) | (mac.u8(offset + 1) << 8) | mac.u8(offset + 2)
        }
        func bytes3(_ value: Int) -> Data {
            Data([UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
        }

        var out = bytes3(mixed)
        out.append(bytes3(word(0) ^ mixed))
        out.append(bytes3(word(3) ^ mixed))
        return out
    }

    public func command(_ command: Int) throws -> Data {
        let code: UInt8
        switch command {
        case 1: code = 4
        case 2: code = 14
        case 3: code = 1
        case 4: code = 2
        case 5: code = 3
        case 6: code = 13
        case 9: code = 9
        case 49: code = 10
        default: throw OpenRideError.invalidArgument("Unsupported Classic command: \(command)")
        }
        return Data([7, 1, code])
    }

    public func state(_ packet: Data) throws -> YadeaClassicState? {
        if packet.count < 2 || packet.u8(0) != 4 || packet.u8(1) != 2 { return nil }
        guard packet.count >= 5 else {
            throw OpenRideError.invalidArgument("Incomplete Classic vehicle state")
        }
        switch packet.u8(3) {
        case 0xF0: return YadeaClassicState(locked: true, powered: true)
        case 0xF1: return YadeaClassicState(locked: false, powered: true)
        case 0xF2: return YadeaClassicState(locked: false, powered: false)
        default: return YadeaClassicState(locked: nil, powered: nil)
        }
    }
}

public final class YadeaClassicVehicleDriver: ConfigurableVehicleDriver {
    private let credentials: VehicleCredentials
    private let transport: VehicleTransport
    private let address: String
    private let timeoutMs: Int64
    private let clock: () -> LocalTimestamp
    private let codec = YadeaClassicCodec()
    private let lockObj = NSRecursiveLock()

    public let supportsUnlock = true
    public private(set) var isAuthorized = false
    public private(set) var isLocked: Bool?
    public private(set) var isPowered: Bool?

    public init(
        credentials: VehicleCredentials,
        transport: VehicleTransport,
        address: String,
        timeoutMs: Int64 = 8_000,
        clock: @escaping () -> LocalTimestamp = { .now() }
    ) throws {
        guard credentials.vehicleProtocol == .yadeaClassic else {
            throw OpenRideError.invalidArgument("YadeaClassicVehicleDriver requires YADEA_CLASSIC")
        }
        self.credentials = credentials
        self.transport = transport
        self.address = address
        self.timeoutMs = timeoutMs
        self.clock = clock
    }

    public func authenticate() throws {
        lockObj.lock()
        defer { lockObj.unlock() }
        isAuthorized = false
        isLocked = nil
        isPowered = nil
        do {
            try transport.connect()
            try transport.selectChannel(0)
            let challenge = try transport.readValue()
            guard challenge.count >= 3 && (challenge.count <= 10 ||
                (challenge.count == 14 && challenge.u8(9) == 65 && challenge.u8(10) == 5) ||
                challenge.u8(9) == 255 || challenge.u8(10) == 255) else {
                throw OpenRideError.authenticationFailed("该雅迪模块不使用 Classic 认证，请尝试切换为雅迪 TTP")
            }
            transport.discardResponses()
            try transport.write(try codec.authentication(address: address, challenge: challenge, now: clock()))

            var response = Data()
            let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
            while response.count < 3 {
                let now = DispatchTime.now().uptimeNanoseconds
                guard deadline > now else { throw OpenRideError.timeout("Classic 认证超时") }
                let remainingMs = Int64((deadline - now) / 1_000_000)
                guard remainingMs > 0 else { throw OpenRideError.timeout("Classic 认证超时") }
                response.append(try transport.read(timeoutMs: remainingMs))
                guard response.count <= 3 else { throw OpenRideError.authenticationFailed("Classic 认证应答无效") }
            }
            guard response == Data([0x5A, 0x96, 0]) else {
                throw OpenRideError.authenticationFailed("车辆拒绝了 Classic 认证")
            }
            isAuthorized = true
            try? queryState()
        } catch {
            close()
            throw error
        }
    }

    public func queryState() throws {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard isAuthorized else { throw OpenRideError.invalidState("请先完成车辆认证") }
        try transport.selectChannel(1)
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard deadline > now else { throw OpenRideError.timeout("Classic 状态读取超时") }
            let remainingMs = Int64((deadline - now) / 1_000_000)
            guard remainingMs > 0 else { throw OpenRideError.timeout("Classic 状态读取超时") }
            guard let state = try codec.state(try transport.read(timeoutMs: remainingMs)) else { continue }
            guard let locked = state.locked, let powered = state.powered else { continue }
            isLocked = locked
            isPowered = powered
            return
        }
    }

    public func unlock() -> VehicleDriverResult { control(4) }
    public func lock() -> VehicleDriverResult { control(3) }
    public func power(_ enabled: Bool) -> VehicleDriverResult { control(enabled ? 1 : 2) }
    public func find() -> VehicleDriverResult { control(5) }

    private func control(_ command: Int) -> VehicleDriverResult {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard isAuthorized else { return .notAuthorized }
        var written = false
        do {
            try transport.selectChannel(1)
            transport.discardResponses()
            try transport.write(try codec.command(command))
            written = true
            if (1...2).contains(command) { isPowered = nil }
            if (3...4).contains(command) { isLocked = nil }
            if [1, 2, 3, 4].contains(command) {
                for _ in 0..<3 {
                    try queryState()
                    let matched: Bool
                    switch command {
                    case 1: matched = isPowered == true
                    case 2: matched = isPowered == false
                    case 3: matched = isLocked == true
                    default: matched = isLocked == false
                    }
                    if matched { return .confirmed }
                }
                return .sent
            }
            return command == 5 ? .sent : .confirmed
        } catch {
            if written { return .sent }
            close()
            return .failed
        }
    }

    public func setFeature(_ feature: VehicleFeature, value: Int) throws -> FeatureValue {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard feature == .seatLock, value == 1 else {
            throw OpenRideError.unsupported("当前 Classic 协议不支持此功能")
        }
        guard control(9) == .confirmed else {
            throw OpenRideError.invalidState("无法发送座桶锁指令")
        }
        return FeatureValue(value: value, readBack: false)
    }

    public func readFeature(_ feature: VehicleFeature) throws -> FeatureValue {
        throw OpenRideError.unsupported("Classic 协议不支持单项设置查询")
    }

    public func sendQuickSetting(_ setting: YadeaQuickSetting) throws {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard isAuthorized else { throw OpenRideError.invalidState("请先完成车辆认证") }
        let payload: Data
        switch setting {
        case .classicDiagnosis: payload = try codec.command(6)
        case .classicTripReset: payload = try codec.command(49)
        default: throw OpenRideError.unsupported("此设置仅适用于雅迪 TTP")
        }
        try transport.selectChannel(1)
        transport.discardResponses()
        try transport.write(payload)
    }

    public func close() {
        lockObj.lock()
        defer { lockObj.unlock() }
        isAuthorized = false
        isLocked = nil
        isPowered = nil
        transport.close()
    }
}

// MARK: - Yadea Scooter (Nordic UART & TTP)

public struct YadeaScooterState: Equatable, Sendable {
    public let locked: Bool
    public let powered: Bool
    public let gear: Int
    public let miles: Bool
    public let cruise: Bool
    public let headlight: Bool
    public let batteryPercent: Int
    public let voltage: Int
}

public final class YadeaScooterCodec {
    public init() {}

    public func crc16(_ data: Data) -> Int {
        var crc = 0
        for byte in data {
            crc ^= Int(byte) << 8
            for _ in 0..<8 {
                if (crc & 0x8000) != 0 {
                    crc = ((crc << 1) ^ 0x1021) & 0xFFFF
                } else {
                    crc = (crc << 1) & 0xFFFF
                }
            }
        }
        return crc
    }

    public func command(_ command: Int, positionXor: Bool = true) throws -> Data {
        let values: [UInt8]
        switch command {
        case 1: values = [90, 35, 2, 2, 2, 1, 1]
        case 2: values = [90, 35, 2, 2, 2, 0, 1]
        case 3, 4, 5: values = [90, 35, 5, 5, 2, UInt8(command + 30), 1]
        case 6: values = [90, 35, 2, 2, 2, 0, 128]
        case 7: values = [90, 35, 2, 2, 2, 128, 128]
        case 8: values = [90, 35, 4, 4, 2, 32, 32]
        case 9: values = [90, 35, 4, 4, 2, 0, 32]
        case 10: values = [90, 35, 2, 2, 2, 64, 64]
        case 15, 16, 17: values = [90, 33, 26, 26, 1, UInt8(command - 14)]
        case 18: values = [90, 1, 26, 26, 1, 3]
        case 19: values = [90, 35, 2, 2, 2, 4, 4]
        case 20: values = [90, 35, 2, 2, 2, 0, 4]
        case 36: values = [90, 33, 6, 6, 2, 0, 255]
        case 37: values = [90, 33, 6, 6, 2, 1, 255]
        case 38:
            guard positionXor else { throw OpenRideError.unsupported("当前踏板车模块不支持恢复出厂设置") }
            values = [90, 35, 3, 3, 2, 1, 1]
        default:
            throw OpenRideError.invalidArgument("Unsupported scooter command: \(command)")
        }
        let body = Data(values)
        var frame = body
        frame.append(try be16(crc16(body)))
        if positionXor {
            return Data(frame.enumerated().map { idx, byte in byte ^ UInt8((10 + idx) & 0xFF) })
        }
        return frame
    }

    public func validate(_ frame: Data) throws -> Data {
        guard frame.count >= 7, frame.u8(0) == 0x5A, frame.u8(4) + 7 == frame.count else {
            throw OpenRideError.invalidArgument("Invalid scooter frame length")
        }
        guard crc16(frame.slice(0, frame.count - 2)) == frame.u16(frame.count - 2) else {
            throw OpenRideError.invalidArgument("Invalid scooter frame checksum")
        }
        return frame
    }

    public func state(_ frame: Data) throws -> YadeaScooterState? {
        _ = try validate(frame)
        if frame.u8(2) != 1 || frame.u8(4) != 10 { return nil }
        return YadeaScooterState(
            locked: (frame.u8(10) & 0x20) == 0,
            powered: (frame.u8(9) & 0x40) != 0,
            gear: frame.u8(8) & 7,
            miles: (frame.u8(8) & 0x20) != 0,
            cruise: (frame.u8(8) & 0x40) != 0,
            headlight: (frame.u8(10) & 8) != 0,
            batteryPercent: frame.u8(5),
            voltage: frame.le16(12)
        )
    }
}

final class YadeaScooterFrames {
    private var pending = Data()

    func append(_ fragment: Data) throws -> [Data] {
        guard !fragment.isEmpty, pending.count + fragment.count <= 4096 else {
            throw OpenRideError.invalidArgument("Invalid scooter fragment")
        }
        pending.append(fragment)
        var frames: [Data] = []
        while pending.count >= 5 {
            guard pending.u8(0) == 0x5A else {
                throw OpenRideError.invalidArgument("Unexpected scooter notification")
            }
            let length = pending.u8(4) + 7
            if pending.count < length { break }
            frames.append(pending.slice(0, length))
            pending = pending.slice(length, pending.count)
        }
        return frames
    }
}

public final class YadeaScooterVehicleDriver: ConfigurableVehicleDriver {
    private let credentials: VehicleCredentials
    private let transport: VehicleTransport
    private let timeoutMs: Int64
    private let clock: () -> LocalTimestamp
    private let codec = YadeaScooterCodec()
    private var frames = YadeaScooterFrames()
    private var inbox: [Data] = []
    private var state: YadeaScooterState?
    private let lockObj = NSRecursiveLock()

    private var positionXor: Bool { credentials.vehicleProtocol == .yadeaScooter }
    private var channel: Int { positionXor ? 0 : 1 }

    public let supportsUnlock = true
    public private(set) var isAuthorized = false
    public var isLocked: Bool? { state?.locked }
    public var isPowered: Bool? { state?.powered }
    public var batteryPercent: Int? { state?.batteryPercent }

    public init(
        credentials: VehicleCredentials,
        transport: VehicleTransport,
        timeoutMs: Int64 = 8_000,
        clock: @escaping () -> LocalTimestamp = { .now() }
    ) throws {
        guard credentials.vehicleProtocol == .yadeaScooter || credentials.vehicleProtocol == .yadeaScooterTtp else {
            throw OpenRideError.invalidArgument("YadeaScooterVehicleDriver requires scooter protocol")
        }
        self.credentials = credentials
        self.transport = transport
        self.timeoutMs = timeoutMs
        self.clock = clock
    }

    public func authenticate() throws {
        lockObj.lock()
        defer { lockObj.unlock() }
        isAuthorized = false
        state = nil
        do {
            try transport.connect()
            if !positionXor {
                try authenticateYadeaToken(credentials: credentials, transport: transport, timeoutMs: timeoutMs, clock: clock)
            }
            try transport.selectChannel(channel)
            discard()
            try transport.write(try codec.command(10, positionXor: positionXor))
            isAuthorized = true
            try queryState()
        } catch {
            close()
            throw error
        }
    }

    private func discard() {
        frames = YadeaScooterFrames()
        inbox.removeAll()
        transport.discardResponses()
    }

    @discardableResult
    private func receive(accept: (Data) -> Bool) throws -> Data {
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
        while true {
            while !inbox.isEmpty {
                let frame = try codec.validate(inbox.removeFirst())
                if let parsed = try codec.state(frame) {
                    state = parsed
                }
                if accept(frame) { return frame }
            }
            let now = DispatchTime.now().uptimeNanoseconds
            guard deadline > now else { throw OpenRideError.timeout("踏板车应答超时") }
            let remainingMs = Int64((deadline - now) / 1_000_000)
            guard remainingMs > 0 else { throw OpenRideError.timeout("踏板车应答超时") }
            inbox.append(contentsOf: try frames.append(try transport.read(timeoutMs: remainingMs)))
        }
    }

    public func queryState() throws {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard isAuthorized else { throw OpenRideError.invalidState("请先完成车辆认证") }
        try transport.selectChannel(channel)
        try receive { $0.u8(2) == 1 && $0.u8(4) == 10 }
    }

    public func unlock() -> VehicleDriverResult { control(command: 2, locked: false) }
    public func lock() -> VehicleDriverResult { control(command: 1, locked: true) }
    public func power(_ enabled: Bool) -> VehicleDriverResult { .unavailable }
    public func find() -> VehicleDriverResult { .unavailable }

    private func control(command: Int, locked: Bool) -> VehicleDriverResult {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard isAuthorized else { return .notAuthorized }
        var written = false
        do {
            try transport.selectChannel(channel)
            discard()
            try transport.write(try codec.command(command, positionXor: positionXor))
            written = true
            state = nil
            for _ in 0..<3 {
                try queryState()
                if isLocked == locked { return .confirmed }
            }
            return .sent
        } catch {
            if written { return .sent }
            close()
            return .failed
        }
    }

    public func readFeature(_ feature: VehicleFeature) throws -> FeatureValue {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard isAuthorized, feature.canRead(credentials.vehicleProtocol) else {
            throw OpenRideError.unsupported("当前踏板车不支持读取此项设置")
        }
        if feature == .energyRecovery {
            try transport.selectChannel(channel)
            discard()
            try transport.write(try codec.command(18, positionXor: positionXor))
            let reply = try receive { $0.u8(2) == 26 && $0.u8(4) == 1 }
            let level = reply.u8(5)
            guard (1...3).contains(level) else { throw OpenRideError.invalidArgument("未知能量回收级别") }
            return FeatureValue(value: level, readBack: true)
        }
        try queryState()
        guard let current = state else { throw OpenRideError.invalidState("未取得踏板车状态") }
        switch feature {
        case .scooterGear:
            guard (1...3).contains(current.gear) else { throw OpenRideError.invalidArgument("未知挡位") }
            return FeatureValue(value: current.gear, readBack: true)
        case .scooterDistanceUnit:
            return FeatureValue(value: current.miles ? 1 : 0, readBack: true)
        case .scooterHeadlight:
            return FeatureValue(value: current.headlight ? 1 : 0, readBack: true)
        case .cruiseControl:
            return FeatureValue(value: current.cruise ? 1 : 0, readBack: true)
        default:
            throw OpenRideError.unsupported("此设置无独立查询")
        }
    }

    public func setFeature(_ feature: VehicleFeature, value: Int) throws -> FeatureValue {
        lockObj.lock()
        defer { lockObj.unlock() }
        guard isAuthorized else { throw OpenRideError.invalidState("请先完成车辆认证") }
        guard feature.supports(credentials.vehicleProtocol), feature.choices(for: credentials.vehicleProtocol).contains(value) else {
            throw OpenRideError.invalidArgument("踏板车设置参数无效")
        }
        let cmd: Int
        switch feature {
        case .scooterGear: cmd = value + 2
        case .scooterDistanceUnit: cmd = value + 6
        case .scooterHeadlight: cmd = value == 1 ? 8 : 9
        case .cruiseControl: cmd = value == 1 ? 19 : 20
        case .energyRecovery: cmd = value + 14
        case .tractionControl: cmd = value == 1 ? 36 : 37
        case .factoryReset:
            guard value == 1 else { throw OpenRideError.invalidArgument("恢复出厂参数须为 1") }
            cmd = 38
        default:
            throw OpenRideError.unsupported("踏板车不支持此设置")
        }
        try transport.selectChannel(channel)
        discard()
        try transport.write(try codec.command(cmd, positionXor: positionXor))
        if feature.canRead(credentials.vehicleProtocol) {
            let actual = try readFeature(feature)
            guard actual.value == value else { throw OpenRideError.invalidState("踏板车未确认此项设置") }
            return actual
        }
        return FeatureValue(value: value, readBack: false)
    }

    public func close() {
        lockObj.lock()
        defer { lockObj.unlock() }
        isAuthorized = false
        state = nil
        inbox.removeAll()
        transport.close()
    }
}

// MARK: - Factory

public enum VehicleDriverFactory {
    public static func makeDriver(
        credentials: VehicleCredentials,
        transport: VehicleTransport,
        allowEnrollment: Bool = false,
        onKeyEstablished: @escaping (VehicleCredentials) -> Void = { _ in },
        vehicleAddress: String? = nil
    ) throws -> ConfigurableVehicleDriver {
        switch credentials.vehicleProtocol {
        case .standard, .standard21:
            return try AimaStandardVehicleDriver(
                credentials: credentials,
                transport: transport,
                allowEnrollment: allowEnrollment,
                onKeyEstablished: onKeyEstablished
            )
        case .yadeaTtp:
            return try YadeaTtpVehicleDriver(credentials: credentials, transport: transport)
        case .yadeaClassic:
            guard let address = vehicleAddress else {
                throw OpenRideError.invalidArgument("雅迪 Classic 协议需要车辆蓝牙 MAC 地址")
            }
            return try YadeaClassicVehicleDriver(credentials: credentials, transport: transport, address: address)
        case .yadeaScooter, .yadeaScooterTtp:
            return try YadeaScooterVehicleDriver(credentials: credentials, transport: transport)
        case .v1, .v2, .v3Bind:
            return try AimaVehicleDriver(credentials: credentials, transport: transport)
        }
    }
}
