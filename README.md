# NinebotDebug · iOS

`NinebotDebug`（Android / Java，5127 行）的 **iOS 移植版**：业务代码 1:1 对齐，界面用 SwiftUI 重做。

只包含 Android 工具本身的功能，不再合并投屏 / BFG 校准等其他项目。

## 功能（与 Android 版一一对应）

| 功能 | Android | iOS |
|---|---|---|
| 扫描九号 BLE 广播 / 无过滤扫描 | `BluetoothLeScanner` + 8 秒 `finishScanRunnable` | `VehicleScanner` + 同样的 8 秒窗口 |
| 按 SN 前四位显示车型 | `VehicleModelCatalog` | 同名同表（2PDA 双车型合并、NBNavi 过滤） |
| Encryption2 身份读取与认证 | `NinebotEncryption2` | 同名同算法（含预通信掩码、counter、MAC） |
| 临时配对（车辆按键确认） | `pair()`：3 次前导 + 32 字节 secret + 60 秒超时 | 同名方法、同样时序 |
| 配对密钥保存 | Android Keystore + SharedPreferences | iOS 钥匙串（按车架号） |
| 固件型号下拉 | `MaterialAutoCompleteTextView` + `PopupWindow` | 系统选择对话框 |
| DIS 原厂 / 速度解锁 / 时间电压 V1/V2 | `confirmDis*Ota()` | 同一个固件库、同样两次确认 |
| TFT 原厂固件 | `confirmTftOta()` | 同 |
| 自定义 DIS/TFT 固件导入 | `ACTION_OPEN_DOCUMENT` + SHA-256 | 文档选择器 + SHA-256 |
| DIS/TFT IAP 写入 | `runDisOta` / `runTftOta`（128 字节分包、CRC、status=5 重传、TFT 断点） | `VehicleBleClient` 中同名方法 |
| 灯条 RGB | `ColorWheelView` + 亮度条 | 系统取色器 + 预设色 |
| 操作报告 | `reportView` | 「报告」全屏日志 + 分享 |
| 启动免责声明 | `showStartupDisclaimer()` | 启动全屏页 |

## 目录

```
Sources/NinebotDebugCore/     协议层（Foundation，Linux 可测）
  NinebotTea.swift            TEA 固件容器
  NinebotEncryption2.swift    Encryption2（AES-128 + SHA-1）
  AES128.swift / SHA1.swift / MD5.swift
  VehicleModelCatalog.swift   车型表
  FirmwareLibrary.swift       固件资源 / SHA-256 / 型号映射
  NinebotFrames.swift         帧构造、CRC、ACK 判定、通知拼帧
ios/NinebotDebug/             应用层（CoreBluetooth + SwiftUI）
  VehicleBleClient.swift      Android VehicleBleClient 的 1:1 移植
  VehicleScanner.swift        Android BluetoothLeScanner 部分
  PairingKeyStore.swift       配对密钥（钥匙串）
  VehicleHandshakeModel.swift 界面状态机
  UI/                         新界面（SwiftUI）
  Resources/                  13 个内置 DIS/TFT 固件
Tests/NinebotDebugCoreTests/  Java 生成的逐字节向量 + 目录/帧测试
docs/PORTING.md               逐文件对照与平台差异
```

## 构建

```bash
swift test                                     # 协议层，Linux / macOS
brew install xcodegen
xcodegen generate --spec ios/project.yml
xcodebuild -project ios/NinebotDebug.xcodeproj -scheme NinebotDebug \
  -sdk iphoneos -configuration Release CODE_SIGNING_ALLOWED=NO build
```

CI：`.github/workflows/core.yml`（Linux 容器 `swift test`）、
`ios-build.yml`（手动，macOS runner 出未签名 IPA）。

## 连接闪退的根因（1.1.0 已修）

`NinebotDebug-2026-12-05-193741.ips`：`EXC_BREAKPOINT / SIGTRAP`，
`libdispatch: BUG IN CLIENT OF LIBDISPATCH: dispatch_sync called on queue already owned by current thread`。

栈：`peripheral(_:didUpdateValueFor:)` → `dispatchLocked` → `precomm` 的 completion →
`stateQueue.sync`，而这段正在 `stateQueue` 上跑，于是重入 `dispatch_sync` 直接 abort。

修法：completion 与 interim 一律由独立的 `callbackQueue` 投递；加密仍在 `stateQueue`，
阻塞式 GATT 写入移出该队列（`sendEncryptedNoWait` 先在队列内出帧，再在队列外写）。

## 行为差异（仅两处，均有注释）

1. **保存的密钥会真正使用**：Android 的 `login(key16:)` 存在但界面从未调用，每次都要按 P 键；
   iOS 在预通信后如果车端有密码且钥匙串里有密钥，会先自动 `login`，失败再提示配对。
2. **「退出」不强制杀进程**：免责声明页的「退出」在 iOS 上改为停留在启动页（系统不允许
   Android 那种 `finishAndRemoveTask()`），其余流程一致。

## 验证

| 项 | 结果 |
|---|---|
| `swift test` | **19/19 通过**（Java 向量 + 目录 + 帧 + ACK + MD5/SHA-1） |
| iOS 编译 | macOS 15.7.5 / Xcode 16.0 · **BUILD SUCCEEDED** |
| 固件资源 | 13 个 .bin 已进 bundle（6,947,329 B 的 IPA） |
| 连接闪退 | 已修复（ips: `dispatch_sync called on queue already owned`） |
| 1.1.0 IPA | 6,957,751 B · sha256 `52a0613e9c5e3793c357f5acc47a24d636773bd6885e276aa489f8d53e8af8cd` |

## 真机未验证

BLE 与固件写入需要真车 + 真仪表；本仓库只保证编译、协议向量与逻辑移植一致。
固件写入有风险：选错型号可能让仪表变砖，App 内保留两次确认与免责声明。
