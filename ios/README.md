# OpenRide for iOS

OpenRide iOS 版使用原生 **SwiftUI + CoreBluetooth + CryptoKit/CommonCrypto + Keychain + AppIntents** 开发，遵循 Apple Human Interface Guidelines（iOS 17+），与 Android 版核心协议和 JSON 钥匙格式完全互通。

## 主要特性

- **原生 Apple 界面设计**：简洁直观的三标签结构（车辆 / 活动 / 设置）、SF Symbols、Inset Grouped 表单、触感反馈（Sensory Feedback）、浅色/深色主题自适应及原生空状态引导。
- **全协议支持（9 种）**：
  - **爱玛**：V1、V2、V3Bind、Standard、Standard 2.1（支持 K0 首次绑定派生 K1、NFC 管理、车辆音效与扩展设置）
  - **雅迪**：TTP、Classic、Nordic UART 踏板车、TTP 踏板车（支持快捷设置）
- **官方账号与钥匙互通**：
  - 支持爱玛出行、雅迪智行短信登录与注册（内置 WKWebView 阿里云滑动验证）、车辆与蓝牙钥匙同步
  - 与 Android 版 OpenRide 的 JSON 钥匙文件格式完全兼容，支持通过系统「文件」App 导入导出
  - 车辆钥匙与账号令牌加密保存在 iOS 系统钥匙串（Keychain）中
- **蓝牙感应与距离校准**：
  - 支持 CoreBluetooth 后台中心模式（`bluetooth-central`）与状态恢复
  - 支持 1 米单点 RSSI 距离校准（0.5–5 米调节）、接近驻留确认与单次接近限制
- **Siri 与快捷指令（AppIntents）**：
  - 支持“嘿 Siri，用 OpenRide 上电 / 解锁 / 锁车 / 寻车”，可绑定至 iPhone 操作按钮、锁屏或主屏幕快捷指令
- **独立演示模式**：无需实车即可体验蓝牙信号接近与自动感应解锁流程。

## 环境与编译

- macOS 14+ / Xcode 16+
- iOS 17.0+（实车蓝牙控车需真机运行）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）

### 生成并打开 Xcode 工程

```bash
cd ios
xcodegen generate
open OpenRide.xcodeproj
```

在 Xcode 中选择您的 Apple Developer Signing Team，连接 iPhone 即可编译运行。

### 运行核心协议单元测试

```bash
cd ios/OpenRideCore
swift test
```

## 目录结构

```text
ios/
├── project.yml                  # XcodeGen 工程配置
├── OpenRideCore/                # 纯 Swift 核心协议与算法包（无 UI 依赖，支持 swift test）
│   ├── Package.swift
│   ├── Sources/OpenRideCore/    # 加密工具、9 种车辆协议驱动、距离感应、云端签名与钥匙编解码
│   └── Tests/OpenRideCoreTests/ # 协议、感应引擎、网关加密与钥匙互通单元测试
└── OpenRide/                    # iOS SwiftUI 应用
    ├── OpenRideApp.swift
    ├── Services/                # Keychain、CoreBluetooth 传输、云端客户端、AppStore、AppIntents
    ├── Views/                   # 遵循 Apple HIG 的 SwiftUI 界面
    └── Resources/               # Info.plist、Assets.xcassets、雅迪滑块验证页面
```

## 关于 iOS 蓝牙的说明

1. iOS 出于隐私保护不直接公开外设的蓝牙 MAC 地址。通过官方账号同步或导入 JSON 钥匙后，首次控车前请在车辆旁点击「扫描并关联蓝牙设备」完成一次蓝牙标识绑定。
2. 应用不请求 GPS 定位权限；所有车辆钥匙与活动历史均保存在本机。
