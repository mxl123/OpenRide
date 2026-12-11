import AppIntents
import Foundation

public struct PowerOnVehicleIntent: AppIntent {
    public static var title: LocalizedStringResource = "车辆一键上电"
    public static var description = IntentDescription("通过蓝牙连接当前车辆并上电；若已开启寻车选项且车辆已上电，则鸣笛寻车。")
    public static var openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await AppStore.shared.executeIntentAction(.powerOn)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

public struct UnlockVehicleIntent: AppIntent {
    public static var title: LocalizedStringResource = "解锁车辆"
    public static var description = IntentDescription("通过蓝牙连接当前车辆并解锁。")
    public static var openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await AppStore.shared.executeIntentAction(.unlock)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

public struct LockVehicleIntent: AppIntent {
    public static var title: LocalizedStringResource = "锁定车辆"
    public static var description = IntentDescription("通过蓝牙连接当前车辆并锁车设防。")
    public static var openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await AppStore.shared.executeIntentAction(.lock)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

public struct FindVehicleIntent: AppIntent {
    public static var title: LocalizedStringResource = "鸣笛寻车"
    public static var description = IntentDescription("通过蓝牙让当前车辆鸣笛提示位置。")
    public static var openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await AppStore.shared.executeIntentAction(.find)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

public struct OpenRideShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PowerOnVehicleIntent(),
            phrases: [
                "用 \(.applicationName) 上电",
                "用 \(.applicationName) 启动电动车"
            ],
            shortTitle: "一键上电",
            systemImageName: "bolt.fill"
        )
        AppShortcut(
            intent: UnlockVehicleIntent(),
            phrases: [
                "用 \(.applicationName) 解锁",
                "用 \(.applicationName) 解锁电动车"
            ],
            shortTitle: "解锁车辆",
            systemImageName: "lock.open.fill"
        )
        AppShortcut(
            intent: LockVehicleIntent(),
            phrases: [
                "用 \(.applicationName) 锁车"
            ],
            shortTitle: "锁定车辆",
            systemImageName: "lock.fill"
        )
        AppShortcut(
            intent: FindVehicleIntent(),
            phrases: [
                "用 \(.applicationName) 寻车"
            ],
            shortTitle: "鸣笛寻车",
            systemImageName: "speaker.wave.2.fill"
        )
    }
}
