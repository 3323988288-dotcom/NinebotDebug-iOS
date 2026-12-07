import Foundation
import CoreBluetooth
import NinebotDebugCore

/// 1:1 port of `com.reawork.tftpatcher.VehicleBleClient`.
///
/// Same responsibilities as the Android class: GATT connection, Encryption2
/// handshake, pairing, authentication, DIS/TFT IAP flashing and the handle-light
/// command. `CompletableFuture` became completion handlers; everything else
/// (frame layout, counters, timeouts, retry rules) is copied verbatim.
public final class VehicleBleClient: NSObject {
    // MARK: - Listener contracts (Android inner interfaces)

    public protocol Listener: AnyObject {
        func onStatus(_ message: String)
        func onLog(_ message: String)
        func onIdentity(_ identity: Identity)
        func onAuthenticated()
        func onDisconnected(_ reason: String)
    }

    public protocol DisOtaListener: AnyObject {
        func onStage(_ message: String)
        func onProgress(percent: Int, packetIndex: Int, packetCount: Int)
    }

    public protocol TftOtaListener: AnyObject {
        func onStage(_ message: String)
        func onProgress(percent: Int, packetIndex: Int, packetCount: Int)
    }

    public struct Identity {
        public let savedKey: Bool
        public let authParameter: [UInt8]
        public let serialBytes: [UInt8]
        public let serial: String
    }

    public enum Failure: Error, LocalizedError {
        case message(String)
        case timeout
        case bluetoothUnavailable

        public var errorDescription: String? {
            switch self {
            case .message(let text): return text
            case .timeout: return "车辆响应超时"
            case .bluetoothUnavailable: return "蓝牙不可用"
            }
        }
    }

    // MARK: - Constants (Android fields)

    private static let serviceNordic = CBUUID(string: "6e400001-b5a3-f393-e0a9-e50e24dcca9e")
    private static let txNordic = CBUUID(string: "6e400002-b5a3-f393-e0a9-e50e24dcca9e")
    private static let rxNordic = CBUUID(string: "6e400003-b5a3-f393-e0a9-e50e24dcca9e")
    private static let serviceNinebot = CBUUID(string: "6e400001-0000-0000-006e-696e65626f74")
    private static let txNinebot = CBUUID(string: "6e400002-0000-0000-006e-696e65626f74")
    private static let rxNinebot = CBUUID(string: "6e400003-0000-0000-006e-696e65626f74")
    private static let cccd = CBUUID(string: "00002902-0000-1000-8000-00805f9b34fb")

    private weak var listener: Listener?

    private let stateQueue = DispatchQueue(label: "vehicle-ble.state")
    private let workQueue = DispatchQueue(label: "vehicle-ble.work", qos: .userInitiated)
    private let cbQueue = DispatchQueue(label: "vehicle-ble.cb")
    /// Completions are delivered here, never on `stateQueue`. Delivering them on
    /// the state queue made the receiver's `stateQueue.sync` a re-entrant
    /// dispatch_sync, which aborts with SIGTRAP (EXC_BREAKPOINT) on iOS 17.
    private let callbackQueue = DispatchQueue(label: "vehicle-ble.callback")
    private let writeQueue = DispatchQueue(label: "vehicle-ble.write")

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var tx: CBCharacteristic?
    private var rx: CBCharacteristic?
    /// Every notify/indicate characteristic we found (Nordic and vendor layouts
    /// both exist on this vehicle); all are subscribed so a reply cannot be lost
    /// because it arrived on the other service.
    private var receiveChars: [CBCharacteristic] = []
    /// How many services still owe a characteristics callback before the link
    /// can be considered "all characteristics known".
    private var pendingServiceDiscoveries = 0
    private var primaryServiceUUID: CBUUID?
    /// The service not in use; tried once if the preferred one never answers.
    private var alternateService: CBService?
    private var expectedTxUUID = CBUUID(string: "6e400002-b5a3-f393-e0a9-e50e24dcca9e")
    private var expectedRxUUID = CBUUID(string: "6e400003-b5a3-f393-e0a9-e50e24dcca9e")
    private var writeType: CBCharacteristicWriteType = .withResponse

    private var encryption: NinebotEncryption2?
    private var counter = 2
    private var highestReceived = -1
    private var pending: Pending?
    private var nextPendingID = 1
    private var parser = NinebotFrameBuffer()
    private var authenticated = false
    private var otaInProgress = false
    private let writeLock = NSLock()
    private var writeCompletion: (() -> Void)?
    private var poweredOn = false
    /// Set while the user intends to stay connected; a disconnect that arrives
    /// during the handshake must not be reported as a normal teardown.
    private var wantsConnection = false
    /// Prevents the previous link's late callbacks from starting a second
    /// handshake on the new connection.
    private var handshakeToken = 0
    private var handshakeStartedToken = -1
    /// Peripherals we cancelled on purpose; their late disconnect callbacks are
    /// ignored so they cannot tear down the connection that replaced them.
    private var superseded: Set<UUID> = []
    private var connectingName: String?
    private var connectCompletion: ((Error?) -> Void)?

    private var savedKey = false
    private var authParameter: [UInt8]?
    private var serialBytes: [UInt8]?
    private var serial: String?
    private var deviceName: String = ""

    public init(listener: Listener) {
        self.listener = listener
        super.init()
        central = CBCentralManager(delegate: self, queue: cbQueue)
    }

    // MARK: - Public state (Android getters)

    public var isAuthenticated: Bool { stateQueue.sync { authenticated } }
    public var isOtaInProgress: Bool { stateQueue.sync { otaInProgress } }
    public var hasSavedKey: Bool { stateQueue.sync { savedKey } }
    public var maskedSerial: String {
        stateQueue.sync {
            guard let serial, serial.count >= 4 else { return "****" }
            return "****" + serial.suffix(4)
        }
    }

    public var currentIdentity: Identity? {
        stateQueue.sync {
            guard let authParameter, let serialBytes, let serial else { return nil }
            return Identity(savedKey: savedKey, authParameter: authParameter, serialBytes: serialBytes, serial: serial)
        }
    }

    // MARK: - Connect / disconnect

    public func connect(identifier: UUID, advertisedName: String?) {
        stateQueue.sync {
            parser.reset()
            counter = 2
            highestReceived = -1
            authenticated = false
            pending = nil
            wantsConnection = true
            handshakeToken += 1
            receiveChars = []
            pendingServiceDiscoveries = 0
            primaryServiceUUID = nil
            alternateService = nil
            rx = nil
            tx = nil
            deviceName = advertisedName ?? ""
        }

        guard !deviceName.isEmpty else {
            dispatchFailure("蓝牙广播名称不可用，无法派生 Encryption2 初始密钥")
            return
        }
        listener?.onLog("selected_device_name=\(deviceName)")
        listener?.onStatus("正在建立 GATT 连接…")

        cbQueue.async {
            // A previous session may still be tearing down; drop it first so the
            // new connect is not cancelled by the old peripheral's disconnect.
            if let previous = self.peripheral {
                self.superseded.insert(previous.identifier)
                self.central.cancelPeripheralConnection(previous)
                self.peripheral = nil
            }
            guard self.poweredOn else {
                self.dispatchFailure("请先开启系统蓝牙")
                return
            }
            guard let target = self.central.retrievePeripherals(withIdentifiers: [identifier]).first else {
                self.dispatchFailure("找不到该 BLE 设备，请重新扫描")
                return
            }
            self.peripheral = target
            target.delegate = self
            self.central.connect(target, options: nil)
        }
    }

    public func disconnect() {
        stateQueue.async {
            self.wantsConnection = false
            self.handshakeToken += 1
            self.authenticated = false
            self.failPendingLocked(Failure.message("Bluetooth disconnected"))
            self.parser.reset()
            self.receiveChars = []
            self.pendingServiceDiscoveries = 0
        }
        cbQueue.async {
            if let peripheral = self.peripheral {
                self.central.cancelPeripheralConnection(peripheral)
            }
            self.tx = nil
            self.rx = nil
        }
        listener?.onDisconnected("已断开车辆连接")
    }

    public func close() {
        disconnect()
    }

    // MARK: - Pre-communication (0x5B)

    public func precomm(completion: @escaping (Result<Identity, Error>) -> Void) {
        let plain: [UInt8] = [0x5A, 0xA5, 0x00, 0x3E, 0x04, 0x5B, 0x00]
        performRequest(
            plain: plain,
            initial: true,
            predicate: { $0.count >= 37 && $0[3] == 0x04 && $0[5] == 0x5B },
            timeout: 6
        ) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let frame):
                guard frame.count >= 37 else {
                    completion(.failure(Failure.message("车辆未返回有效的 14 字节序列号")))
                    return
                }
                let saved = frame[6] != 0
                let auth = Array(frame[7..<23])
                let serialBytes = Array(frame[23..<37])
                let serial = String(bytes: serialBytes, encoding: .ascii)?
                    .replacingOccurrences(of: "\0", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .uppercased() ?? ""
                guard VehicleModelCatalog.isValidVehicleSerial(serial) else {
                    completion(.failure(Failure.message("车辆未返回有效的 14 字节序列号")))
                    return
                }
                self.stateQueue.sync {
                    self.savedKey = saved
                    self.authParameter = auth
                    self.serialBytes = serialBytes
                    self.serial = serial
                }
                let identity = Identity(savedKey: saved, authParameter: auth, serialBytes: serialBytes, serial: serial)
                self.listener?.onIdentity(identity)
                completion(.success(identity))
            }
        }
    }

    // MARK: - Login / pair

    public func login(key16: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) {
        if let identity = currentIdentity {
            login(identity: identity, key16: key16, completion: completion)
            return
        }
        precomm { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let identity):
                self.login(identity: identity, key16: key16, completion: completion)
            }
        }
    }

    /// Android `login(Identity, key16)`.
    public func login(
        identity: Identity,
        key16: [UInt8],
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard identity.savedKey else {
            completion(.failure(Failure.message("车辆没有已保存的 BLE 密码，请先临时配对")))
            return
        }
        listener?.onStatus("正在使用本机保存的密钥认证…")
        do {
            try stateQueue.sync {
                try self.encryption?.establish(password16: key16, auth16: identity.authParameter)
                self.counter = 2
                self.highestReceived = -1
            }
        } catch {
            completion(.failure(error))
            return
        }
        authenticate(serialBytes: identity.serialBytes, completion: completion)
    }

    public func pair(completion: @escaping (Result<[UInt8], Error>) -> Void) {
        // Android's UI passes the identity it already got from the automatic
        // 0x5B handshake (`client.pair(currentIdentity)`). Re-sending 0x5B would
        // consume another counter value and reset the vehicle's state machine.
        if let identity = currentIdentity {
            pair(identity: identity, completion: completion)
            return
        }
        precomm { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let identity):
                self.pair(identity: identity, completion: completion)
            }
        }
    }

    private func pair(identity: Identity, completion: @escaping (Result<[UInt8], Error>) -> Void) {
        workQueue.async {
            var secret = NinebotEncryption2.randomBytes(32)
            do {
                try self.stateQueue.sync {
                    try self.encryption?.establish(password16: Array(secret[0..<16]), auth16: identity.authParameter)
                    self.counter = 2
                    self.highestReceived = -1
                }
            } catch {
                completion(.failure(error))
                return
            }

            self.listener?.onStatus("正在准备临时配对…")
            for _ in 0..<3 {
                do {
                    try self.sendEncryptedNoWait(
                        NinebotFrames.boardPlainFrame(
                            board: 0x04,
                            command: 0x5D,
                            index: 0,
                            data: identity.serialBytes
                        ),
                        wait: NinebotFrames.iapGattCallbackWait
                    )
                } catch {
                    completion(.failure(error))
                    return
                }
                Thread.sleep(forTimeInterval: 0.510)
            }

            do {
                try self.stateQueue.sync {
                    try self.encryption?.establishPairing(auth16: identity.authParameter)
                    self.highestReceived = -1
                }
            } catch {
                completion(.failure(error))
                return
            }

            var request = StateRequest(
                plain: NinebotFrames.boardPlainFrame(
                    board: 0x04,
                    command: 0x5C,
                    index: 0,
                    data: secret
                ),
                initial: false,
                predicate: { $0.count >= 7 && $0[3] == 0x04 && $0[5] == 0x5C && $0[6] != 0 },
                timeout: 60
            )
            request.interim = { [weak self] frame in
                if frame.count >= 7, frame[6] == 0 {
                    self?.listener?.onStatus("请在车辆按键上确认配对，最多等待 60 秒…")
                }
            }
            self.listener?.onStatus("配对请求已发送，请在车辆按键上确认…")

            do {
                let reply = try self.perform(request)
                guard reply.count >= 7, reply[6] == 1 else {
                    completion(.failure(Failure.message("车辆拒绝临时配对")))
                    return
                }
                try self.stateQueue.sync {
                    try self.encryption?.establish(password16: Array(secret[0..<16]), auth16: identity.authParameter)
                }
                self.authenticate(serialBytes: identity.serialBytes) { result in
                    switch result {
                    case .success:
                        let key = Array(secret[0..<16])
                        for index in 0..<secret.count { secret[index] = 0 }
                        completion(.success(key))
                    case .failure(let error):
                        completion(.failure(error))
                    }
                }
            } catch {
                completion(.failure(error))
            }
        }
    }

    private func authenticate(serialBytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) {
        performRequest(
            plain: NinebotFrames.boardPlainFrame(board: 0x04, command: 0x5D, index: 0, data: serialBytes),
            initial: false,
            predicate: { $0.count >= 7 && $0[3] == 0x04 && $0[5] == 0x5D },
            timeout: 6
        ) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let frame):
                guard frame.count >= 7, frame[6] == 1 else {
                    completion(.failure(Failure.message("车辆拒绝认证")))
                    return
                }
                self.stateQueue.sync { self.authenticated = true }
                self.listener?.onAuthenticated()
                completion(.success(()))
            }
        }
    }

    // MARK: - Handle light

    public func setHandleRgbColors(
        rgb1: [UInt8],
        rgb2: [UInt8],
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard isAuthenticated else {
            completion(.failure(Failure.message("车辆尚未完成 Encryption2 认证")))
            return
        }
        guard !isOtaInProgress else {
            completion(.failure(Failure.message("已有 OTA 或诊断操作正在执行")))
            return
        }
        guard rgb1.count == 4, rgb2.count == 4 else {
            completion(.failure(Failure.message("灯条颜色必须为 4 字节 RGBA/RGBW 数据")))
            return
        }
        stateQueue.async {
            self.otaInProgress = true
        }
        workQueue.async {
            do {
                try self.sendEncryptedNoWait(
                    NinebotFrames.boardPlainFrame(
                        board: NinebotFrames.boardDIS,
                        command: NinebotFrames.cmdWriteNR,
                        index: NinebotFrames.disHandleRGB1Index,
                        data: rgb1
                    ),
                    wait: NinebotFrames.iapGattCallbackWait
                )
                Thread.sleep(forTimeInterval: NinebotFrames.handleRGBWriteInterval)
                try self.sendEncryptedNoWait(
                    NinebotFrames.boardPlainFrame(
                        board: NinebotFrames.boardDIS,
                        command: NinebotFrames.cmdWriteNR,
                        index: NinebotFrames.disHandleRGB2Index,
                        data: rgb2
                    ),
                    wait: NinebotFrames.iapGattCallbackWait
                )
                self.stateQueue.async { self.otaInProgress = false }
                completion(.success(()))
            } catch {
                self.stateQueue.async { self.otaInProgress = false }
                completion(.failure(error))
            }
        }
    }

    // MARK: - OTA

    public func startDisOta(
        firmware: [UInt8],
        listener otaListener: DisOtaListener,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard isAuthenticated else {
            completion(.failure(Failure.message("车辆尚未完成 Encryption2 认证")))
            return
        }
        guard !isOtaInProgress else {
            completion(.failure(Failure.message("已有 OTA 或诊断操作正在执行")))
            return
        }
        guard !firmware.isEmpty else {
            completion(.failure(Failure.message("DIS 固件为空")))
            return
        }
        stateQueue.async { self.otaInProgress = true }
        workQueue.async {
            do {
                try self.runDisOta(firmware: firmware, listener: otaListener)
                self.stateQueue.async { self.otaInProgress = false }
                completion(.success(()))
            } catch {
                self.stateQueue.async { self.otaInProgress = false }
                completion(.failure(error))
            }
        }
    }

    public func startTftOta(
        firmware: [UInt8],
        listener otaListener: TftOtaListener,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard isAuthenticated else {
            completion(.failure(Failure.message("车辆尚未完成 Encryption2 认证")))
            return
        }
        guard !isOtaInProgress else {
            completion(.failure(Failure.message("已有固件操作正在执行")))
            return
        }
        guard !firmware.isEmpty else {
            completion(.failure(Failure.message("TFT 固件为空")))
            return
        }
        stateQueue.async { self.otaInProgress = true }
        workQueue.async {
            do {
                try self.runTftOta(firmware: firmware, listener: otaListener)
                self.stateQueue.async { self.otaInProgress = false }
                completion(.success(()))
            } catch {
                self.stateQueue.async { self.otaInProgress = false }
                completion(.failure(error))
            }
        }
    }

    private func runDisOta(firmware: [UInt8], listener: DisOtaListener) throws {
        let crc = NinebotFrames.iapCRC(firmware)
        let packetCount = (firmware.count + NinebotFrames.disIAPLength - 1) / NinebotFrames.disIAPLength
        listener.onStage("DIS OTA：trans_mode=1，IAP BEGIN，size=\(firmware.count)，packets=\(packetCount)")

        let begin = try iapRequest(
            board: NinebotFrames.boardDIS,
            command: NinebotFrames.cmdIAPBegin,
            index: 0,
            data: NinebotFrames.intLE(firmware.count),
            timeout: NinebotFrames.disBeginTimeout,
            stage: "DIS IAP BEGIN",
            minimumAckIndex: -1
        )
        try requireIapSuccess(begin, stage: "DIS IAP BEGIN")

        var packetIndex = 0
        var retryCount = 0
        while packetIndex < packetCount {
            let offset = packetIndex * NinebotFrames.disIAPLength
            let length = min(NinebotFrames.disIAPLength, firmware.count - offset)
            var chunk = Array(firmware[offset..<(offset + length)])
            if chunk.count < NinebotFrames.disIAPLength {
                chunk.append(contentsOf: [UInt8](
                    repeating: 0,
                    count: NinebotFrames.disIAPLength - chunk.count
                ))
            }

            let response = try iapRequest(
                board: NinebotFrames.boardDIS,
                command: NinebotFrames.cmdIAPWrite,
                index: UInt8(packetIndex & 0xFF),
                data: chunk,
                timeout: NinebotFrames.disWriteTimeout,
                stage: "DIS IAP WRITE \(packetIndex)",
                minimumAckIndex: -1
            )
            let status = response[6]
            if status == 5, retryCount < 3 {
                retryCount += 1
                listener.onStage("DIS 请求重传，第 \(packetIndex + 1) 包，重试 \(retryCount)/3")
                continue
            }
            if status != 0 {
                throw Failure.message("DIS IAP WRITE 失败，status=\(status)，packet=\(packetIndex)")
            }
            retryCount = 0
            let completed = packetIndex + 1
            let percent = min(99, completed * 100 / packetCount)
            listener.onProgress(percent: percent, packetIndex: completed, packetCount: packetCount)
            packetIndex += 1
        }

        listener.onStage(String(format: "DIS 分包完成，发送 IAP CRC 0x%08X", crc))
        let crcResponse = try iapRequest(
            board: NinebotFrames.boardDIS,
            command: NinebotFrames.cmdIAPCRC,
            index: 0,
            data: NinebotFrames.crcBytes(crc),
            timeout: NinebotFrames.disCRCTimeout,
            stage: "DIS IAP CRC",
            minimumAckIndex: -1
        )
        try requireIapSuccess(crcResponse, stage: "DIS IAP CRC")

        listener.onStage("DIS IAP CRC 成功，发送 IAP RESET")
        try sendNoWait(NinebotFrames.boardPlainFrame(
            board: NinebotFrames.boardDIS,
            command: NinebotFrames.cmdIAPReset,
            index: 0,
            data: []
        ))
        Thread.sleep(forTimeInterval: NinebotFrames.iapResetSettle)
        listener.onProgress(percent: 100, packetIndex: packetCount, packetCount: packetCount)
        listener.onStage("DIS OTA 完成；若蓝牙断开，等待仪表重启")
    }

    private func runTftOta(firmware: [UInt8], listener: TftOtaListener) throws {
        let crc = NinebotFrames.iapCRC(firmware)
        let beginPayload = NinebotFrames.intLE(firmware.count) + MD5Bridge.hash(firmware)
        let packetCount = (firmware.count + NinebotFrames.tftIAPLength - 1) / NinebotFrames.tftIAPLength

        listener.onStage("TFT OTA：trans_mode=5，IAP BEGIN，size=\(firmware.count)，md5=\(MD5Bridge.hex(firmware))")
        let beginResponse = try iapRequest(
            board: NinebotFrames.boardTFT,
            command: NinebotFrames.cmdIAPBegin,
            index: 0,
            data: beginPayload,
            timeout: NinebotFrames.tftBeginTimeout,
            stage: "TFT IAP BEGIN",
            minimumAckIndex: -1
        )
        try requireIapSuccess(beginResponse, stage: "TFT IAP BEGIN")

        let beginData = NinebotFrames.iapPayload(beginResponse)
        let newProtocol = beginData.count >= 3
        let responsePacketCount = newProtocol ? NinebotFrames.readUnsignedShortLE(beginData, 1) : 0
        var resumeIndex = 0
        if newProtocol, beginData.count >= 7, (beginData[6] & 0x80) == 0 {
            resumeIndex = NinebotFrames.readIntLE(beginData, 3)
        }

        var packetIndex = resumeIndex > 0 ? resumeIndex + 1 : 0
        guard packetIndex >= 0, packetIndex <= packetCount else {
            throw Failure.message("TFT 断点索引非法：\(resumeIndex)/\(packetCount)")
        }
        listener.onStage("TFT IAP BEGIN 成功；responsePackCount=\(responsePacketCount)，resumeIndex=\(resumeIndex)，共 \(packetCount) 包")

        var retryCount = 0
        var lastPercent = -1
        while packetIndex < packetCount {
            let offset = packetIndex * NinebotFrames.tftIAPLength
            let length = min(NinebotFrames.tftIAPLength, firmware.count - offset)
            let chunk = Array(firmware[offset..<(offset + length)])

            let needResponse = !newProtocol
                || responsePacketCount == 0
                || (packetIndex + 1) % responsePacketCount == 0
                || packetIndex == packetCount - 1
            let indexField: UInt8 = !newProtocol
                ? UInt8(packetIndex & 0xFF)
                : (responsePacketCount > 0 ? UInt8(packetIndex % responsePacketCount) : 0)

            var ackStatus: UInt8 = 0
            var acknowledgedIndex = packetIndex

            if needResponse {
                let minimumAckIndex = newProtocol && responsePacketCount > 0
                    ? max(0, packetIndex - responsePacketCount + 1)
                    : packetIndex
                let response = try iapRequest(
                    board: NinebotFrames.boardTFT,
                    command: NinebotFrames.cmdIAPWrite,
                    index: indexField,
                    data: chunk,
                    timeout: NinebotFrames.tftWriteTimeout,
                    stage: "TFT IAP WRITE \(packetIndex)",
                    minimumAckIndex: minimumAckIndex
                )
                ackStatus = response[6]
                let responseData = NinebotFrames.iapPayload(response)
                if responseData.count >= 4 {
                    acknowledgedIndex = NinebotFrames.readIntLE(responseData, 0)
                }
            } else {
                try sendNoWait(NinebotFrames.boardPlainFrame(
                    board: NinebotFrames.boardTFT,
                    command: NinebotFrames.cmdIAPWrite,
                    index: indexField,
                    data: chunk
                ))
            }

            if ackStatus == 5, retryCount < 3 {
                retryCount += 1
                packetIndex = (acknowledgedIndex >= 0 && acknowledgedIndex < packetCount)
                    ? acknowledgedIndex + 1
                    : packetIndex + 1
                listener.onStage("TFT 请求重传；已重试 \(retryCount)/3，从包 \(packetIndex) 继续")
                continue
            }
            if ackStatus != 0 {
                throw Failure.message("TFT IAP WRITE 失败，status=\(ackStatus)，packet=\(packetIndex)")
            }
            retryCount = 0
            packetIndex += 1
            let percent = min(99, packetIndex * 100 / packetCount)
            if percent != lastPercent || packetIndex == packetCount {
                listener.onProgress(percent: percent, packetIndex: packetIndex, packetCount: packetCount)
                lastPercent = percent
            }
            if packetIndex < packetCount {
                Thread.sleep(forTimeInterval: NinebotFrames.tftSmallPacketInterval)
            }
        }

        listener.onStage(String(format: "TFT 分包完成，发送 IAP CRC 0x%08X", crc))
        let crcResponse = try iapRequest(
            board: NinebotFrames.boardTFT,
            command: NinebotFrames.cmdIAPCRC,
            index: 0,
            data: NinebotFrames.crcBytes(crc),
            timeout: NinebotFrames.tftCRCTimeout,
            stage: "TFT IAP CRC",
            minimumAckIndex: -1
        )
        try requireIapSuccess(crcResponse, stage: "TFT IAP CRC")

        listener.onStage("TFT IAP CRC 成功，发送 IAP RESET")
        try sendNoWait(NinebotFrames.boardPlainFrame(
            board: NinebotFrames.boardTFT,
            command: NinebotFrames.cmdIAPReset,
            index: 0,
            data: []
        ))
        Thread.sleep(forTimeInterval: NinebotFrames.iapResetSettle)
        listener.onProgress(percent: 100, packetIndex: packetCount, packetCount: packetCount)
        listener.onStage("TFT OTA 完成；若蓝牙断开，等待仪表重启")
    }

    // MARK: - Request machinery

    private struct StateRequest {
        let plain: [UInt8]
        let initial: Bool
        let predicate: ([UInt8]) -> Bool
        let timeout: TimeInterval
        var interim: (([UInt8]) -> Void)?
    }

    private final class PendingBox {
        let completion: (Result<[UInt8], Error>) -> Void
        let predicate: ([UInt8]) -> Bool
        var interim: (([UInt8]) -> Void)?

        init(completion: @escaping (Result<[UInt8], Error>) -> Void, predicate: @escaping ([UInt8]) -> Bool) {
            self.completion = completion
            self.predicate = predicate
        }
    }

    private func performRequest(
        plain: [UInt8],
        initial: Bool,
        predicate: @escaping ([UInt8]) -> Bool,
        timeout: TimeInterval,
        interim: (([UInt8]) -> Void)? = nil,
        completion: @escaping (Result<[UInt8], Error>) -> Void
    ) {
        stateQueue.async {
            guard self.pending == nil else {
                self.deliver(.failure(Failure.message("上一条 BLE 请求尚未完成")), to: completion)
                return
            }
            let id = self.nextPendingID
            self.nextPendingID += 1
            let box = PendingBox(completion: completion, predicate: predicate)
            box.interim = interim
            self.pending = Pending(id: id, initial: initial, box: box)

            do {
                if initial {
                    try self.sendInitialLocked(plain)
                } else {
                    try self.sendEncryptedLocked(plain)
                }
            } catch {
                self.pending = nil
                self.deliver(.failure(error), to: completion)
                return
            }

            self.stateQueue.asyncAfter(deadline: .now() + timeout) {
                guard let pending = self.pending, pending.id == id else { return }
                self.pending = nil
                self.deliver(.failure(Failure.timeout), to: pending.box.completion)
                self.authenticated = false
                self.dispatchFailure("车辆响应超时，已断开连接")
            }
        }
    }

    private func perform(_ request: StateRequest) throws -> [UInt8] {
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox()
        performRequest(
            plain: request.plain,
            initial: request.initial,
            predicate: request.predicate,
            timeout: request.timeout,
            interim: request.interim
        ) { result in
            box.set(result)
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + request.timeout + 2) == .timedOut {
            throw Failure.timeout
        }
        guard let result = box.get() else { throw Failure.timeout }
        return try result.get()
    }

    private struct Pending {
        let id: Int
        let initial: Bool
        let box: PendingBox
    }

    private func dispatchLocked(_ wire: [UInt8]) {
        guard let pending, let encryption else { return }
        do {
            let plain: [UInt8]
            if pending.initial {
                plain = try encryption.decryptInitial(wire)
            } else {
                let decoded = try encryption.decryptFrame(wire)
                guard decoded.valid else {
                    throw Failure.message("车辆响应 MAC 校验失败")
                }
                guard decoded.counter > highestReceived else { return }
                highestReceived = decoded.counter
                counter = max(counter, decoded.counter + 1)
                plain = decoded.plain
            }
            guard plain.count >= 7, plain.count == Int(plain[2]) + 7 else {
                throw Failure.message("车辆响应长度字段不一致")
            }
            if pending.box.predicate(plain) {
                self.pending = nil
                self.deliver(.success(plain), to: pending.box.completion)
            } else if let interim = pending.box.interim {
                interim(plain)
            }
        } catch {
            // Java lets the throw escape `handleNotification`, which calls
            // fail(): log, disconnect, notify. Same here — a frame we cannot
            // decrypt means the link state is unknown, not just this request.
            self.pending = nil
            let message = (error as? Failure)?.errorDescription ?? error.localizedDescription
            self.deliver(.failure(error), to: pending.box.completion)
            self.dispatchFailure("处理车辆通知失败：\(message)")
        }
    }

    /// Runs a completion off `stateQueue`.
    private func deliver<T>(_ value: T, to completion: @escaping (T) -> Void) {
        callbackQueue.async { completion(value) }
    }

    private func failPendingLocked(_ error: Error) {
        guard let pending else { return }
        self.pending = nil
        deliver(.failure(error), to: pending.box.completion)
    }

    // MARK: - Sending

    private func sendInitialLocked(_ plain: [UInt8]) throws {
        guard let encryption else { throw Failure.message("Encryption2 未初始化") }
        let wire = try encryption.encryptInitial(plain)
        try writeWire(wire, wait: 1.5)
    }

    private func sendEncryptedLocked(_ plain: [UInt8]) throws {
        guard let encryption else { throw Failure.message("Encryption2 未初始化") }
        let value = counter
        guard value <= 0xFFFF else { throw Failure.message("Encryption2 计数器已用尽") }
        counter += 1
        let wire = try encryption.encryptFrame(counter: value, plainFrame: plain)
        try writeWire(wire, wait: 1.5)
    }

    private func sendEncryptedNoWait(_ plain: [UInt8], wait: TimeInterval) throws {
        // Encrypt on the state queue, write outside it: the write blocks on a
        // GATT callback and must never hold the crypto lock.
        let wire = try stateQueue.sync { () throws -> [UInt8] in
            guard let encryption else { throw Failure.message("Encryption2 未初始化") }
            let value = counter
            guard value <= 0xFFFF else { throw Failure.message("Encryption2 计数器已用尽") }
            counter += 1
            return try encryption.encryptFrame(counter: value, plainFrame: plain)
        }
        try writeWire(wire, wait: wait)
    }

    private func sendNoWait(_ plain: [UInt8]) throws {
        try sendEncryptedNoWait(plain, wait: NinebotFrames.iapGattCallbackWait)
    }

    /// Chunked write on `writeQueue`; the CoreBluetooth callbacks arrive on
    /// `cbQueue`, so the semaphores below cannot deadlock.
    /// Writes one complete wire frame.
    ///
    /// The Ninebot UART write characteristic is write-without-response (the real
    /// traffic log shows `tx properties=12`). `writeValue` on a without-response
    /// characteristic is asynchronous and can be silently dropped by the
    /// controller, so — like the dashboard client — this honours
    /// `canSendWriteWithoutResponse` and waits for `peripheralIsReady(toSend…)`
    /// instead of assuming the buffer is free.
    private func writeWire(_ wire: [UInt8], wait: TimeInterval) throws {
        try writeQueue.sync {
            guard let peripheral, let tx else {
                throw Failure.message("蓝牙写入通道不可用")
            }
            let type = writeType
            let maxLength = max(1, peripheral.maximumWriteValueLength(for: type))
            var offset = 0

            while offset < wire.count {
                let count = min(maxLength, wire.count - offset)
                let chunk = Data(wire[offset..<(offset + count)])
                offset += count

                if type == .withoutResponse {
                    if !peripheral.canSendWriteWithoutResponse {
                        listener?.onLog("写缓冲已满，等待 peripheralIsReady")
                        let ready = DispatchSemaphore(value: 0)
                        writeLock.lock()
                        writeCompletion = { ready.signal() }
                        writeLock.unlock()
                        _ = ready.wait(timeout: .now() + 2)
                        writeLock.lock(); writeCompletion = nil; writeLock.unlock()
                    }
                    let ready = peripheral.canSendWriteWithoutResponse
                    peripheral.writeValue(chunk, for: tx, type: .withoutResponse)
                    listener?.onLog("TX \(chunk.count)B withoutResponse ready=\(ready)")
                    continue
                }

                let semaphore = DispatchSemaphore(value: 0)
                writeLock.lock()
                writeCompletion = { semaphore.signal() }
                writeLock.unlock()
                peripheral.writeValue(chunk, for: tx, type: type)
                if semaphore.wait(timeout: .now() + max(wait, 3)) == .timedOut {
                    writeLock.lock(); writeCompletion = nil; writeLock.unlock()
                    listener?.onLog("GATT write 无回调（\(Int(max(wait, 3)))s）")
                    throw Failure.timeout
                }
                writeLock.lock(); writeCompletion = nil; writeLock.unlock()
            }
        }
    }

    // MARK: - Helpers

    private func iapRequest(
        board: UInt8,
        command: UInt8,
        index: UInt8,
        data: [UInt8],
        timeout: TimeInterval,
        stage: String,
        minimumAckIndex: Int
    ) throws -> [UInt8] {
        let plain = NinebotFrames.boardPlainFrame(board: board, command: command, index: index, data: data)
        do {
            return try perform(StateRequest(
                plain: plain,
                initial: false,
                predicate: { frame in
                    guard frame.count >= 7 else { return false }
                    return frame[3] == board
                        && frame[4] == NinebotFrames.protocol2BTID
                        && NinebotFrames.isIAPAckCommand(frame[5])
                        && NinebotFrames.isMatchingIAPAck(frame, minimumAckIndex: minimumAckIndex)
                },
                timeout: timeout
            ))
        } catch {
            throw Failure.message("\(stage) 失败：\(error.localizedDescription)")
        }
    }

    private func requireIapSuccess(_ response: [UInt8], stage: String) throws {
        guard response.count >= 7 else { throw Failure.message("\(stage) 应答过短") }
        let status = response[6]
        guard status == 0 else {
            throw Failure.message("\(stage) 被设备拒绝，status=\(status)")
        }
    }

    private func dispatchFailure(_ message: String) {
        listener?.onLog(message)
        disconnect()
        listener?.onDisconnected(message)
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Result<[UInt8], Error>?

        func set(_ result: Result<[UInt8], Error>) {
            lock.lock(); value = result; lock.unlock()
        }

        func get() -> Result<[UInt8], Error>? {
            lock.lock(); defer { lock.unlock() }; return value
        }
    }
}

// MARK: - CoreBluetooth

extension VehicleBleClient: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        poweredOn = central.state == .poweredOn
        switch central.state {
        case .poweredOn: listener?.onLog("蓝牙已就绪")
        case .unauthorized: listener?.onStatus("蓝牙权限被拒绝，请在系统设置中允许")
        case .poweredOff: listener?.onStatus("请先开启系统蓝牙")
        case .unsupported: listener?.onStatus("此设备不支持 BLE")
        default: listener?.onStatus("蓝牙状态异常")
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        listener?.onLog("GATT 已连接 \(peripheral.identifier.uuidString.prefix(8)) maxWrite=\(peripheral.maximumWriteValueLength(for: .withoutResponse))B")
        listener?.onStatus("GATT 已连接，正在发现服务…")
        peripheral.delegate = self
        // Android: requestMtu(517) than discoverServices(); iOS negotiates the
        // MTU itself, so discovery starts right away.
        peripheral.discoverServices([
            VehicleBleClient.serviceNordic,
            VehicleBleClient.serviceNinebot
        ])
    }

    public func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        dispatchFailure("GATT 连接失败：\(error?.localizedDescription ?? "未知错误")")
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        if superseded.remove(peripheral.identifier) != nil { return }
        // Only the current peripheral matters; a stale one (replaced by a new
        // connect) must not clear the live link.
        guard self.peripheral == nil || self.peripheral == peripheral else { return }
        tx = nil
        rx = nil
        self.peripheral = nil
        let wants = stateQueue.sync { wantsConnection }
        stateQueue.async { self.authenticated = false }
        if wants {
            listener?.onStatus("车辆断开：\(error?.localizedDescription ?? "链路中断")")
        }
        listener?.onDisconnected(error?.localizedDescription ?? "车辆蓝牙已断开")
    }
}

extension VehicleBleClient: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let inventory = (peripheral.services ?? []).map { $0.uuid.uuidString }.joined(separator: ",")
        listener?.onLog("服务发现完成：[\(inventory)]")
        if let error {
            dispatchFailure("服务发现失败：\(error.localizedDescription)")
            return
        }
        let services = peripheral.services ?? []
        // Android picks the Nordic service by UUID and only falls back to the
        // vendor layout. Taking "the first characteristic that can write"
        // instead can land on the wrong service instance: this vehicle exposes
        // both 6E400001 layouts, and only the one Android uses actually has the
        // vehicle listening on its 6E400002.
        var chosen: CBService?
        var txUUID = VehicleBleClient.txNordic
        var rxUUID = VehicleBleClient.rxNordic
        if let nordic = services.first(where: { $0.uuid == VehicleBleClient.serviceNordic }) {
            chosen = nordic
        } else if let vendor = services.first(where: { $0.uuid == VehicleBleClient.serviceNinebot }) {
            chosen = vendor
            txUUID = VehicleBleClient.txNinebot
            rxUUID = VehicleBleClient.rxNinebot
        }
        guard let service = chosen else {
            logGattInventory(peripheral, services)
            dispatchFailure("该设备没有官方 Ninebot GATT 服务；可能是选错 BLE 设备，未发送握手")
            return
        }
        alternateService = services.first { $0.uuid != service.uuid }
        expectedTxUUID = txUUID
        expectedRxUUID = rxUUID
        primaryServiceUUID = service.uuid
        listener?.onLog("匹配 Ninebot service=\(service.uuid.uuidString)，查找 \(txUUID.uuidString) / \(rxUUID.uuidString)")
        peripheral.discoverCharacteristics([txUUID, rxUUID], for: service)
    }

    /// Android `logGattInventory`.
    private func logGattInventory(_ peripheral: CBPeripheral, _ services: [CBService]) {
        for (index, service) in services.enumerated() {
            listener?.onLog("GATT service[\(index + 1)] \(service.uuid.uuidString)")
            for characteristic in service.characteristics ?? [] {
                listener?.onLog("  char \(characteristic.uuid.uuidString) properties=0x\(String(characteristic.properties.rawValue, radix: 16))")
            }
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard service.uuid == primaryServiceUUID else {
            listener?.onLog("忽略其他服务 \(service.uuid.uuidString)")
            return
        }
        if let error {
            logGattInventory(peripheral, peripheral.services ?? [])
            dispatchFailure("特征发现失败：\(error.localizedDescription)")
            return
        }
        let characteristics = service.characteristics ?? []
        guard let write = characteristics.first(where: { $0.uuid == expectedTxUUID }),
              let notify = characteristics.first(where: { $0.uuid == expectedRxUUID }) else {
            logGattInventory(peripheral, peripheral.services ?? [])
            dispatchFailure("Ninebot GATT 服务存在，但没有预期的写入/通知特征")
            return
        }

        tx = write
        // Android: PROPERTY_WRITE_NO_RESPONSE present → WRITE_TYPE_NO_RESPONSE.
        writeType = write.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        listener?.onLog("tx properties=0x\(String(write.properties.rawValue, radix: 16)) rx properties=0x\(String(notify.properties.rawValue, radix: 16)) writeType=\(writeType == .withoutResponse ? "noResponse" : "response")")

        // Android subscribes only to RX, but on this vehicle the reply may also
        // surface on another notify characteristic of the same service (both
        // 6E400002 and 6E400003 report notify-capable properties on some
        // firmware). Subscribing to all of them costs nothing and removes a
        // silent-loss path.
        receiveChars = characteristics.filter {
            $0.properties.contains(.notify) || $0.properties.contains(.indicate)
        }
        if !receiveChars.contains(where: { $0 === notify }) { receiveChars.append(notify) }

        let pendingSubscription = receiveChars.filter { !$0.isNotifying }
        for characteristic in pendingSubscription {
            listener?.onLog("订阅通知 \(characteristic.uuid.uuidString)")
            peripheral.setNotifyValue(true, for: characteristic)
        }
        if pendingSubscription.isEmpty {
            listener?.onLog("通知已处于开启状态，直接开始握手")
            startHandshake()
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        let detail = error?.localizedDescription ?? "无"
        listener?.onLog("通知状态 \(characteristic.uuid.uuidString) notifying=\(characteristic.isNotifying) err=\(detail)")
        guard receiveChars.contains(where: { $0 === characteristic }) else { return }
        guard characteristic.isNotifying else {
            // Android fails here: without notifications the vehicle can never
            // answer, so failing fast beats waiting for the 0x5B timeout.
            if error != nil { dispatchFailure("启用车辆通知失败：\(detail)") }
            return
        }
        startHandshake()
    }

    /// Runs 0x5B once per connection, retrying like the dashboard client when the
    /// vehicle stays silent (a without-response write can still be dropped).
    private func startHandshake() {
        let token = stateQueue.sync { handshakeToken }
        let shouldStart = stateQueue.sync { () -> Bool in
            guard handshakeStartedToken != token else { return false }
            handshakeStartedToken = token
            return true
        }
        guard shouldStart else {
            listener?.onLog("握手已在本连接中启动，忽略重复回调")
            return
        }

        listener?.onStatus("蓝牙通道已连接，正在识别车辆…")
        do {
            encryption = try NinebotEncryption2(bluetoothName: deviceName)
        } catch {
            dispatchFailure("Encryption2 初始化失败")
            return
        }
        precomm(attempt: 1, token: token)
    }

    private func precomm(attempt: Int, token: Int) {
        let plain: [UInt8] = [0x5A, 0xA5, 0x00, 0x3E, 0x04, 0x5B, 0x00]
        var preview = "未初始化"
        if let encryption, let wire = try? encryption.encryptInitial(plain) {
            preview = wire.map { String(format: "%02x", $0) }.joined()
        }
        listener?.onLog("0x5B PRE_COMM 第 \(attempt) 次 wire=\(preview)")
        precomm { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                return
            case .failure(let error):
                let stillCurrent = self.stateQueue.sync { self.handshakeToken == token }
                var retryable = false
                if case Failure.timeout = error { retryable = true }
                guard retryable, stillCurrent else {
                    self.dispatchFailure(error.localizedDescription)
                    return
                }
                guard attempt < 3 else {
                    // Both services advertise 6E400001 on this vehicle; if the
                    // preferred one never answers, try the other once before
                    // giving up on the link.
                    if self.switchToAlternateService() { return }
                    self.dispatchFailure(error.localizedDescription)
                    return
                }
                self.listener?.onLog("0x5B 无应答，3 秒后重试（\(attempt)/3）")
                self.stateQueue.asyncAfter(deadline: .now() + 3) {
                    guard self.handshakeToken == token else { return }
                    self.precomm(attempt: attempt + 1, token: token)
                }
            }
        }
    }


    /// Re-points tx/rx at the other 6E400001 service and re-subscribes.
    private func switchToAlternateService() -> Bool {
        guard let peripheral, let alternate = alternateService else { return false }
        let toVendor = alternate.uuid == VehicleBleClient.serviceNinebot
        listener?.onLog("首选服务无应答，改用另一个 6E400001（\(alternate.uuid.uuidString)）重试")
        expectedTxUUID = toVendor ? VehicleBleClient.txNinebot : VehicleBleClient.txNordic
        expectedRxUUID = toVendor ? VehicleBleClient.rxNinebot : VehicleBleClient.rxNordic
        primaryServiceUUID = alternate.uuid
        alternateService = nil
        tx = nil
        receiveChars = []
        stateQueue.sync { handshakeStartedToken = -1 }
        peripheral.discoverCharacteristics([expectedTxUUID, expectedRxUUID], for: alternate)
        return true
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard error == nil, let value = characteristic.value else {
            listener?.onLog("RX 读取失败：\(error?.localizedDescription ?? "无值")")
            return
        }
        let bytes = [UInt8](value)
        listener?.onLog("RX \(bytes.count)B @\(characteristic.uuid.uuidString.prefix(8)) \(bytes.map { String(format: "%02x", $0) }.joined())")
        stateQueue.async {
            let frames = self.parser.append(bytes)
            for frame in frames {
                self.dispatchLocked(frame)
            }
        }
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        writeLock.lock()
        let completion = writeCompletion
        writeCompletion = nil
        writeLock.unlock()
        completion?()
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        writeLock.lock()
        let completion = writeCompletion
        writeCompletion = nil
        writeLock.unlock()
        completion?()
    }
}

/// Bridges the app's MD5 (see `MD5` below) into the TFT begin payload.
private enum MD5Bridge {
    static func hash(_ data: [UInt8]) -> [UInt8] {
        MD5.hash(data)
    }

    static func hex(_ data: [UInt8]) -> String {
        MD5.hash(data).map { String(format: "%02x", $0) }.joined()
    }
}
