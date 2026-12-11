import Foundation

public enum FeatureGroup: String, CaseIterable, Identifiable, Sendable {
    case security
    case lights
    case riding
    case convenience

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .security: return "防盗与电源"
        case .lights: return "灯光"
        case .riding: return "骑行辅助"
        case .convenience: return "便捷功能"
        }
    }

    public var symbolName: String {
        switch self {
        case .security: return "shield.lefthalf.filled"
        case .lights: return "lightbulb.fill"
        case .riding: return "gauge.with.dots.needle.67percent"
        case .convenience: return "sparkles"
        }
    }
}

public enum VehicleFeature: String, CaseIterable, Identifiable, Codable, Sendable {
    case seatLock = "SEAT_LOCK"
    case bootLock = "BOOT_LOCK"
    case nativeSensing = "NATIVE_SENSING"
    case mute = "MUTE"
    case alarm = "ALARM"
    case alarmSensitivity = "ALARM_SENSITIVITY"
    case autoDefense = "AUTO_DEFENSE"
    case autoPowerOff = "AUTO_POWER_OFF"
    case dedicatedMode = "DEDICATED_MODE"
    case parkingPowerOff = "PARKING_POWER_OFF"
    case guideHome = "GUIDE_HOME"
    case projectionLight = "PROJECTION_LIGHT"
    case autoHeadlight = "AUTO_HEADLIGHT"
    case seatPowerOn = "SEAT_POWER_ON"
    case seatSensor = "SEAT_SENSOR"
    case sideStandPowerOn = "SIDE_STAND_POWER_ON"
    case sideStandSensor = "SIDE_STAND_SENSOR"
    case pushAssist = "PUSH_ASSIST"
    case energyRecovery = "ENERGY_RECOVERY"
    case hillAssist = "HILL_ASSIST"
    case tractionControl = "TRACTION_CONTROL"
    case descentAssist = "DESCENT_ASSIST"
    case preciseBattery = "PRECISE_BATTERY"
    case driverHabit = "DRIVER_HABIT"
    case headBack = "HEAD_BACK"
    case electronicParking = "ELECTRONIC_PARKING"
    case bluetoothAudio = "BLUETOOTH_AUDIO"
    case loudspeaker = "LOUDSPEAKER"
    case batteryCapacity = "BATTERY_CAPACITY"
    case scooterGear = "SCOOTER_GEAR"
    case scooterDistanceUnit = "SCOOTER_DISTANCE_UNIT"
    case scooterHeadlight = "SCOOTER_HEADLIGHT"
    case cruiseControl = "CRUISE_CONTROL"
    case factoryReset = "FACTORY_RESET"

    public var id: String { rawValue }

    public var group: FeatureGroup {
        switch self {
        case .nativeSensing, .mute, .alarm, .alarmSensitivity, .autoDefense,
             .autoPowerOff, .dedicatedMode, .parkingPowerOff:
            return .security
        case .guideHome, .projectionLight, .autoHeadlight, .scooterHeadlight:
            return .lights
        case .pushAssist, .energyRecovery, .hillAssist, .tractionControl,
             .descentAssist, .preciseBattery, .driverHabit, .headBack,
             .electronicParking, .scooterGear, .cruiseControl:
            return .riding
        case .seatLock, .bootLock, .seatPowerOn, .seatSensor,
             .sideStandPowerOn, .sideStandSensor, .bluetoothAudio,
             .loudspeaker, .batteryCapacity, .scooterDistanceUnit, .factoryReset:
            return .convenience
        }
    }

    public var standardCommand: Int {
        switch self {
        case .seatLock: return 11
        case .mute: return 3
        case .alarm: return 17
        case .alarmSensitivity: return 29
        case .autoDefense: return 9
        case .autoPowerOff: return 10
        case .dedicatedMode: return 8
        case .parkingPowerOff: return 26
        case .guideHome: return 12
        case .projectionLight: return 28
        case .autoHeadlight: return 27
        case .seatPowerOn: return 19
        case .seatSensor: return 41
        case .sideStandPowerOn: return 52
        case .sideStandSensor: return 21
        case .pushAssist: return 23
        case .energyRecovery: return 22
        case .hillAssist: return 20
        case .tractionControl: return 18
        case .descentAssist: return 30
        case .preciseBattery: return 35
        case .driverHabit: return 34
        case .headBack: return 32
        case .electronicParking: return 31
        case .bluetoothAudio: return 48
        case .loudspeaker: return 71
        case .batteryCapacity: return 50
        default: return 0
        }
    }

    public var trailingZero: Bool {
        switch self {
        case .dedicatedMode, .parkingPowerOff, .seatSensor, .sideStandSensor,
             .pushAssist, .energyRecovery, .hillAssist, .tractionControl,
             .descentAssist, .preciseBattery, .driverHabit, .headBack, .electronicParking:
            return true
        default:
            return false
        }
    }

    public var queryCommand: Int? {
        switch self {
        case .alarmSensitivity: return 29
        case .autoDefense: return 14
        case .autoPowerOff: return 15
        case .dedicatedMode: return 9
        case .parkingPowerOff: return 26
        case .guideHome: return 20
        case .projectionLight: return 28
        case .energyRecovery: return 41
        case .batteryCapacity: return 50
        default: return nil
        }
    }

    public var momentary: Bool {
        self == .seatLock || self == .bootLock || self == .factoryReset
    }

    public var values: ClosedRange<Int> {
        switch self {
        case .alarmSensitivity: return 0...4
        case .autoPowerOff: return 0...65535
        case .energyRecovery: return 0...3
        case .batteryCapacity: return 11...49
        case .scooterGear: return 1...3
        default: return 0...1
        }
    }

    public var requiresPower: Bool {
        (trailingZero && self != .parkingPowerOff) || self == .batteryCapacity
    }

    public var defaultChoices: [Int] {
        if self == .autoPowerOff { return [0, 180, 300, 600] }
        return Array(values)
    }

    public func choices(for vehicleProtocol: VehicleProtocol) -> [Int] {
        if self == .energyRecovery && vehicleProtocol.brand == .yadea {
            return [1, 2, 3]
        }
        return defaultChoices
    }

    public func supports(_ vehicleProtocol: VehicleProtocol) -> Bool {
        switch vehicleProtocol {
        case .yadeaTtp, .yadeaClassic:
            return self == .seatLock
        case .yadeaScooter, .yadeaScooterTtp:
            let common: [VehicleFeature] = [
                .scooterGear, .scooterDistanceUnit, .scooterHeadlight,
                .energyRecovery, .cruiseControl, .tractionControl
            ]
            return common.contains(self) || (self == .factoryReset && vehicleProtocol == .yadeaScooter)
        case .standard, .standard21:
            return standardCommand > 0
        case .v1:
            return self == .seatLock || self == .bootLock
        case .v2, .v3Bind:
            return self == .seatLock || self == .bootLock || self == .nativeSensing || self == .autoPowerOff
        }
    }

    public func canRead(_ vehicleProtocol: VehicleProtocol) -> Bool {
        if vehicleProtocol == .yadeaScooter || vehicleProtocol == .yadeaScooterTtp {
            return [.scooterGear, .scooterDistanceUnit, .scooterHeadlight, .energyRecovery, .cruiseControl].contains(self)
        }
        return queryCommand != nil && (vehicleProtocol == .standard || vehicleProtocol == .standard21)
    }

    public func standardPayload(value: Int) throws -> Data {
        guard (1...127).contains(standardCommand) else {
            throw OpenRideError.unsupported("当前协议不支持该功能")
        }
        guard values.contains(value), (!momentary || value == 1) else {
            throw OpenRideError.invalidArgument("功能参数值无效")
        }
        if self == .autoPowerOff {
            return Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)])
        }
        return trailingZero ? Data([UInt8(value & 0xFF), 0]) : Data([UInt8(value & 0xFF)])
    }

    public var title: String {
        switch self {
        case .seatLock: return "座桶锁"
        case .bootLock: return "尾箱锁"
        case .nativeSensing: return "车辆感应开关"
        case .mute: return "静音模式"
        case .alarm: return "震动报警"
        case .alarmSensitivity: return "震动报警灵敏度"
        case .autoDefense: return "自动设防"
        case .autoPowerOff: return "自动关机时间"
        case .dedicatedMode: return "专属模式"
        case .parkingPowerOff: return "停车自动断电"
        case .guideHome: return "伴我回家"
        case .projectionLight: return "投影灯"
        case .autoHeadlight: return "自动大灯"
        case .seatPowerOn: return "落座上电"
        case .seatSensor: return "座垫感应"
        case .sideStandPowerOn: return "收起侧撑上电"
        case .sideStandSensor: return "侧撑感应"
        case .pushAssist: return "推行辅助"
        case .energyRecovery: return "能量回收"
        case .hillAssist: return "坡道辅助"
        case .tractionControl: return "牵引力控制"
        case .descentAssist: return "陡坡缓降"
        case .preciseBattery: return "精准电量"
        case .driverHabit: return "驾驶习惯学习"
        case .headBack: return "倒车辅助"
        case .electronicParking: return "电子驻车"
        case .bluetoothAudio: return "车载蓝牙"
        case .loudspeaker: return "扬声器"
        case .batteryCapacity: return "电池容量校准"
        case .scooterGear: return "挡位"
        case .scooterDistanceUnit: return "距离单位"
        case .scooterHeadlight: return "大灯"
        case .cruiseControl: return "定速巡航"
        case .factoryReset: return "恢复出厂设置"
        }
    }

    public func valueTitle(_ value: Int) -> String {
        switch self {
        case .alarmSensitivity: return "\(value + 1) 级"
        case .energyRecovery:
            switch value {
            case 0: return "关闭"
            case 1: return "弱"
            case 2: return "中"
            default: return "强"
            }
        case .autoPowerOff:
            if value == 0 { return "关闭" }
            if value % 60 == 0 { return "\(value / 60) 分钟" }
            return "\(value) 秒"
        case .scooterGear: return "\(value) 挡"
        case .scooterDistanceUnit: return value == 1 ? "英里" : "公里"
        case .batteryCapacity: return "\(value) Ah"
        default: return value == 1 ? "开启" : "关闭"
        }
    }
}

public struct FeatureValue: Equatable, Sendable {
    public let value: Int
    public let readBack: Bool

    public init(value: Int, readBack: Bool) {
        self.value = value
        self.readBack = readBack
    }
}
