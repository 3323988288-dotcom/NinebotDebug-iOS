# Android → iOS 逐文件对照

目标：**业务代码 1:1**。类名、方法名、字节布局、超时与重试规则全部照搬；只有
平台强制的部分（CoreBluetooth、钥匙串、文件选择器、SwiftUI）改写。

## 1. 文件映射

| Android | 行数 | Swift | 说明 |
|---|---:|---|---|
| `NinebotTea.java` | 134 | `Sources/NinebotDebugCore/NinebotTea.swift` | TEA + 4 字节校验 + 1024 字节换键；Java `int` 溢出用 `&+`/`&-`/`&*` |
| `NinebotEncryption2.java` | 274 | `Sources/NinebotDebugCore/NinebotEncryption2.swift` | 方法名 `establish` / `establishPairing` / `encryptInitial` / `decryptInitial` / `encryptFrame` / `decryptFrame` 原样保留 |
| `VehicleModelCatalog.java` | 118 | `Sources/NinebotDebugCore/VehicleModelCatalog.swift` | 表、合并规则、候选判断一致 |
| `VehicleBleClient.java` | 1272 | `ios/NinebotDebug/VehicleBleClient.swift` | 见 §2 |
| `VehicleHandshakeActivity.java` | 2894 | `VehicleHandshakeModel.swift` + `UI/*.swift` | 逻辑进 Model，UI 重做 |
| `PairingKeyStore.java` | 106 | `ios/NinebotDebug/PairingKeyStore.swift` | Keychain 代替 Keystore |
| `SplashActivity.java` | 148 | `UI/Sheets.swift` 的 `DisclaimerView` | 启动免责声明 |
| `ColorWheelView.java` | 182 | `UI/Sheets.swift` 的 `ColorSheet` | 系统取色器 + 预设 |
| 固件常量（Activity 内） | — | `Sources/NinebotDebugCore/FirmwareLibrary.swift` | 13 个资源名、SHA-256、大小、方案映射 |
| 静态帧工具（Client 内） | — | `Sources/NinebotDebugCore/NinebotFrames.swift` | `buildBoardPlainFrame` / CRC / ACK / 拼帧 |

## 2. `VehicleBleClient` 的对应关系

| Android | Swift |
|---|---|
| `connect(BluetoothDevice, advertisedName)` | `connect(identifier:advertisedName:)`（iOS 无 MAC） |
| `precomm()` / `login()` / `pair()` / `authenticate()` | 同名方法 + completion |
| `newPending()` + 超时 | `PendingBox` + `stateQueue.asyncAfter` |
| `sendInitial` / `sendEncryptedRequest` / `sendEncryptedNoWait` | `sendInitialLocked` / `sendEncryptedLocked` / `sendEncryptedNoWait` |
| `counter` / `highestReceived` | 同名同规则（从 2 起，取 `max(counter, 收到的 counter+1)`） |
| `writeWire()`（GATT 写入 + 回调等待） | 同名（`writeQueue` 分片，`cbQueue` 回调） |
| `runDisOta()` / `runTftOta()` | 同名方法，逐行对应 |
| `setHandleRgbColors()` | `setHandleRgbColors(rgb1:rgb2:completion:)` |
| `DisOtaListener` / `TftOtaListener` | 同名协议 |
| `fail()` | `dispatchFailure()`（log + disconnect + onDisconnected） |

线程模型：`stateQueue` 管 pending / 密钥 / 计数器；`workQueue` 跑 OTA；`cbQueue` 收
CoreBluetooth 回调；`writeQueue` 串行写。与 Android 的「GATT 回调和加密状态在不同线程」等价。

## 3. 平台差异（不是逻辑差异）

| Android | iOS |
|---|---|
| `BluetoothDevice.getAddress()`（MAC） | `CBPeripheral.identifier`；日志里只写车架号后缀 |
| `requestMtu(517)` | 无 MTU API，按 `maximumWriteValueLength(for:)` 切片 |
| 无过滤扫描读 `ScanRecord` 原始字节 | 只能读 `advertisementData`；过滤改按广播名 |
| `BluetoothGattDescriptor` 写 CCCD | `setNotifyValue(true:)` 内部完成 |
| Android Keystore AES-GCM 加密后存 SharedPreferences | Keychain 通用密码条目，按车架号 |
| `ACTION_OPEN_DOCUMENT` | `UIDocumentPickerViewController` |
| `finishAndRemoveTask()` | 系统不允许自杀；停留在启动页 |

## 4. 测试向量

`Tests/NinebotDebugCoreTests/CoreTests.swift` 里的期望值由 JVM 运行 Android 原类生成：

```
tea_cipher=8194f301cb69d73235611d31bedb8bfa98330a07877d499b
tea_big_sha1=197a92f29d4be06d3cc242763a5781129cd6bdab
enc2_initial=5aa500b5720f56000062ff0000
enc2_frame2=5aa5081a1d70eff5a85af0fea82cd62d2ea80f9c0002
enc2_frame1234=5aa508c9ba44e4b929073e1cb92102fcb1d0b2311234
iap_crc=fffffedc
```

覆盖：TEA 换键、Encryption2 预通信/会话帧、MD5/SHA-1 已知答案、帧布局、ACK 索引比较、
通知分片重组、车型表、固件库映射。

## 5. 两处有意为之的行为变化

见 README「行为差异」：自动使用已存密钥；免责声明页不杀进程。
