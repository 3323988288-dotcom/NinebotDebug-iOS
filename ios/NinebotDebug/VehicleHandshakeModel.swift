import Foundation
import SwiftUI
import CoreBluetooth
import CryptoKit
import NinebotDebugCore

/// State machine behind the single screen. Mirrors the fields and methods of
/// `VehicleHandshakeActivity` (selectedFirmware, otaInProgress, light command,
/// custom firmware, report text) with SwiftUI-friendly published state.
@MainActor
final class VehicleHandshakeModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case scanning
        case connecting
        case ready
        case authenticated
        case failed
    }

    struct LogLine: Identifiable, Equatable {
        let id = UUID()
        let time: String
        let text: String
    }

    struct OTAState: Equatable {
        var title: String
        var stage: String
        var percent: Int
        var packetIndex: Int
        var packetCount: Int
        var running: Bool
        var outcome: String?
    }

    struct LocalFirmware: Equatable {
        var name: String
        var sha256: String
        var bytes: Data

        var sizeLabel: String {
            ByteCountFormatter.string(fromByteCount: Int64(bytes.count), countStyle: .file)
        }

        var recommendedLabel: String? { nil }
    }

    enum FirmwareKind {
        case stock
        case speed
        case voltageUnlock
        case voltageStock
        case tftStock
        case customDIS
        case customTFT
    }

    // MARK: - Published state

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var hits: [VehicleScanner.Hit] = []
    @Published private(set) var statusText = "等待扫描车辆"
    @Published private(set) var logLines: [LogLine] = []
    @Published private(set) var identity: VehicleBleClient.Identity?
    @Published private(set) var isAuthenticated = false
    @Published private(set) var isPairing = false
    @Published private(set) var ota: OTAState?
    @Published private(set) var bluetoothState: CBManagerState = .unknown

    @Published var selectedFirmware: String = FirmwareLibrary.mzMixV2
    @Published var customDIS: LocalFirmware?
    @Published var customTFT: LocalFirmware?
    @Published var lightColor: UInt32 = 0xFFFF40A0
    @Published var alertMessage: String?

    private let scanner = VehicleScanner()
    private let keyStore = PairingKeyStore()
    private lazy var client = VehicleBleClient(listener: self)
    private var otaTitle = ""
    private var otaIsTFT = false

    init() {
        scanner.onHits = { [weak self] hits in
            Task { @MainActor in self?.hits = hits }
        }
        scanner.onState = { [weak self] state in
            Task { @MainActor in
                self?.bluetoothState = state
                if state == .poweredOff { self?.status("请先开启系统蓝牙") }
            }
        }
        scanner.onFinished = { [weak self] unfiltered in
            Task { @MainActor in
                guard let self else { return }
                if self.phase == .scanning {
                    self.phase = self.hits.isEmpty ? .idle : .ready
                }
                if self.hits.isEmpty {
                    self.status(unfiltered
                        ? "无过滤扫描未发现任何 BLE 广播，请确认距离、蓝牙状态"
                        : "没有扫描到具名 BLE 车辆。请缩短距离后重试")
                } else {
                    self.status(unfiltered
                        ? "无过滤扫描完成，请人工选择 BLE 设备（不会自动连接）"
                        : "扫描完成，请选择车辆")
                }
            }
        }
    }

    // MARK: - Derived

    var isBusy: Bool { phase == .scanning || phase == .connecting || isPairing || ota?.running == true }
    var canFlash: Bool { isAuthenticated && ota?.running != true }

    var deviceLabel: String {
        guard let identity else { return "未连接" }
        let model = VehicleModelCatalog.displayName(identity.serial) ?? "Ninebot"
        return "\(model) · \(maskedSerial(identity.serial))"
    }

    var firmwareProfileLabel: String { FirmwareLibrary.operationProfileLabel(selectedFirmware) }
    var hasTFT: Bool { FirmwareLibrary.hasTftFirmware(selectedFirmware) }
    var hasVoltageVariants: Bool { FirmwareLibrary.isMzMixProfile(selectedFirmware) }
    var isThirdPartySpeed: Bool { FirmwareLibrary.isThirdPartySpeedProfile(selectedFirmware) }
    var speedThirdPartyNote: String? {
        isThirdPartySpeed ? "第三方用户上传固件" : nil
    }

    var lightHex: String { String(format: "#%06X", lightColor & 0xFFFFFF) }

    var logText: String { logLines.map { "\($0.time)  \($0.text)" }.joined(separator: "\n") }

    // MARK: - Scanning / connection

    func scan(unfiltered: Bool) {
        guard !isBusy else { return }
        hits = []
        phase = .scanning
        status(unfiltered ? "无过滤扫描中：正在收集全部 BLE 广播…" : "扫描中，请让车辆仪表保持通电…")
        log(unfiltered ? "startUnfilteredScan" : "startScan")
        scanner.start(unfiltered: unfiltered)
    }

    func stopScan() {
        scanner.stop()
        if phase == .scanning { phase = .idle }
    }

    func connect(_ hit: VehicleScanner.Hit) {
        guard !isBusy else { return }
        phase = .connecting
        applyFirmwareForVehicle(hit.name)
        status("正在连接 \(VehicleModelCatalog.displayName(hit.name) ?? hit.name)…")
        client.connect(identifier: hit.id, advertisedName: hit.name)
    }

    func pair() {
        guard identity != nil, !isAuthenticated, !isPairing else { return }
        isPairing = true
        status("正在准备配对…")
        client.pair { result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPairing = false
                switch result {
                case .success(let key):
                    if let serial = self.identity?.serial {
                        try? self.keyStore.save(key, for: serial)
                        self.log("配对密钥已保存到钥匙串（\(self.maskedSerial(serial))）")
                    }
                    self.isAuthenticated = true
                    self.phase = .authenticated
                    self.status("配对及车辆认证成功")
                case .failure(let error):
                    self.status("配对失败：\(error.localizedDescription)")
                }
            }
        }
    }

    func disconnect() {
        client.disconnect()
        resetConnection("已断开车辆连接")
    }

    private func resetConnection(_ message: String) {
        isAuthenticated = false
        identity = nil
        phase = .failed
        status(message)
    }

    private func applyFirmwareForVehicle(_ serial: String) {
        if let profile = FirmwareLibrary.profile(forSerial: serial), profile != selectedFirmware {
            selectedFirmware = profile
            log("自动切换固件方案：\(profile)")
        }
    }

    private func attemptStoredLogin() {
        guard let identity, identity.savedKey,
              let key = keyStore.load(identity.serial) else { return }
        status("正在使用本机保存的密钥认证…")
        client.login(key16: key) { result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch result {
                case .success:
                    self.isAuthenticated = true
                    self.phase = .authenticated
                    self.status("本机密钥认证成功")
                case .failure(let error):
                    self.status("本机密钥失效，请临时配对：\(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Firmware import

    func importFirmware(from url: URL, tft: Bool) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard !data.isEmpty else {
                status("固件文件为空")
                return
            }
            let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            if tft, FirmwareLibrary.isRemovedTftFirmware(sha256: sha) {
                status("该开机动画固件已被禁用")
                return
            }
            let firmware = LocalFirmware(name: url.lastPathComponent, sha256: sha, bytes: data)
            if tft { customTFT = firmware } else { customDIS = firmware }
            let label = FirmwareLibrary.recommendedFirmwareLabel(sha256: sha, tft: tft)
            log("[CUSTOM FW] target=\(tft ? "TFT 0x23" : "DIS 0x01") name=\(firmware.name) size=\(data.count) sha256=\(sha) match=\(label ?? "custom")")
            status("已选择 \(firmware.name)（\(label ?? "自定义固件")）")
        } catch {
            status("固件文件读取失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Flashing

    func flash(_ kind: FirmwareKind) {
        guard canFlash else {
            alertMessage = isAuthenticated
                ? "已有操作正在执行"
                : "车辆尚未完成 Encryption2 认证，请先连接并配对"
            return
        }
        do {
            let job = try firmwareJob(kind)
            otaTitle = job.title
            otaIsTFT = job.tft
            ota = OTAState(
                title: job.title,
                stage: "正在校验固件…",
                percent: 0,
                packetIndex: 0,
                packetCount: 0,
                running: true,
                outcome: nil
            )
            log("[\(job.tft ? "TFT" : "DIS")] start \(job.title) size=\(job.bytes.count)")
            status("\(job.tft ? "TFT" : "DIS") OTA：准备中…")

            let bytes = [UInt8](job.bytes)
            if job.tft {
                client.startTftOta(firmware: bytes, listener: self) { result in
                    Task { @MainActor [weak self] in self?.finishOTA(result) }
                }
            } else {
                client.startDisOta(firmware: bytes, listener: self) { result in
                    Task { @MainActor [weak self] in self?.finishOTA(result) }
                }
            }
        } catch {
            status("无法开始写入：\(error.localizedDescription)")
        }
    }

    private func finishOTA(_ result: Result<Void, Error>) {
        ota?.running = false
        switch result {
        case .success:
            ota?.percent = 100
            ota?.outcome = "完成 · IAP CRC 已通过"
            status("\(otaTitle) 完成：IAP CRC 已通过")
            log("[OTA] completed \(otaTitle)")
        case .failure(let error):
            ota?.outcome = "失败 · \(error.localizedDescription)"
            status("\(otaTitle) 失败：\(error.localizedDescription)")
            log("[OTA] failed \(otaTitle): \(error.localizedDescription)")
        }
    }

    func dismissOTA() {
        guard ota?.running != true else { return }
        ota = nil
    }

    private struct FirmwareJob {
        let title: String
        let tft: Bool
        let bytes: Data
    }

    private func firmwareJob(_ kind: FirmwareKind) throws -> FirmwareJob {
        switch kind {
        case .stock:
            return try assetJob(FirmwareLibrary.stockAsset(for: selectedFirmware),
                                sha: FirmwareLibrary.stockSha256(for: selectedFirmware),
                                size: FirmwareLibrary.disEncryptedSize(for: selectedFirmware),
                                title: "\(selectedFirmware) 原厂固件")
        case .speed:
            return try assetJob(FirmwareLibrary.speedAsset(for: selectedFirmware),
                                sha: FirmwareLibrary.speedSha256(for: selectedFirmware),
                                size: FirmwareLibrary.disEncryptedSize(for: selectedFirmware),
                                title: "\(selectedFirmware) 速度解锁固件")
        case .voltageUnlock:
            guard let name = FirmwareLibrary.voltageAsset(for: selectedFirmware, stock: false),
                  let sha = FirmwareLibrary.voltageSha256(for: selectedFirmware, stock: false) else {
                throw FlashError.unsupported("当前方案没有时间电压版本")
            }
            return try assetJob(name, sha: sha, size: FirmwareLibrary.disEncryptedSize, title: "\(selectedFirmware) 显示解锁 + 时间电压")
        case .voltageStock:
            guard let name = FirmwareLibrary.voltageAsset(for: selectedFirmware, stock: true),
                  let sha = FirmwareLibrary.voltageSha256(for: selectedFirmware, stock: true) else {
                throw FlashError.unsupported("当前方案没有时间电压版本")
            }
            return try assetJob(name, sha: sha, size: FirmwareLibrary.disEncryptedSize, title: "\(selectedFirmware) 原厂 + 时间电压")
        case .tftStock:
            guard hasTFT else { throw FlashError.unsupported("当前方案没有内置 TFT 固件") }
            return try assetJob(FirmwareLibrary.tftStockAsset, sha: FirmwareLibrary.tftStockSha256,
                                size: FirmwareLibrary.tftEncryptedSize, title: "TFT 原厂 v341", tft: true)
        case .customDIS:
            guard let firmware = customDIS else { throw FlashError.unsupported("尚未选择自定义 DIS 固件") }
            return FirmwareJob(title: firmware.name, tft: false, bytes: firmware.bytes)
        case .customTFT:
            guard let firmware = customTFT else { throw FlashError.unsupported("尚未选择自定义 TFT 固件") }
            guard !FirmwareLibrary.isRemovedTftFirmware(sha256: firmware.sha256) else {
                throw FlashError.unsupported("该开机动画固件已被禁用")
            }
            return FirmwareJob(title: firmware.name, tft: true, bytes: firmware.bytes)
        }
    }

    private func assetJob(
        _ name: String?,
        sha: String?,
        size: Int?,
        title: String,
        tft: Bool = false
    ) throws -> FirmwareJob {
        guard let name, let sha, let size else {
            throw FlashError.unsupported("当前方案缺少固件资源")
        }
        guard let url = FirmwareLibrary.assetURL(name) else {
            throw FlashError.missingAsset(name)
        }
        let data = try Data(contentsOf: url)
        guard data.count == size else { throw FlashError.sizeMismatch(name) }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == sha.lowercased() else { throw FlashError.hashMismatch(name) }
        return FirmwareJob(title: title, tft: tft, bytes: data)
    }

    enum FlashError: LocalizedError {
        case unsupported(String)
        case missingAsset(String)
        case sizeMismatch(String)
        case hashMismatch(String)

        var errorDescription: String? {
            switch self {
            case .unsupported(let text): return text
            case .missingAsset(let name): return "内置固件缺失：\(name)"
            case .sizeMismatch(let name): return "内置固件大小不正确：\(name)"
            case .hashMismatch(let name): return "内置固件 SHA-256 不匹配：\(name)"
            }
        }
    }

    // MARK: - Handle light

    func sendHandleColor() {
        guard canFlash else {
            alertMessage = isAuthenticated ? "已有操作正在执行" : "车辆尚未完成 Encryption2 认证"
            return
        }
        let red = UInt8((lightColor >> 16) & 0xFF)
        let green = UInt8((lightColor >> 8) & 0xFF)
        let blue = UInt8(lightColor & 0xFF)
        let white: UInt8 = (lightColor & 0xFFFFFF) == 0xFFFFFF ? 255 : 0
        let rgba: [UInt8] = [red, green, blue, white]
        status("正在将两侧 RGB 灯条设为 \(lightHex)…")
        log("[RGB] \(lightHex) \(rgba.map { String(format: "%02x", $0) }.joined())")
        client.setHandleRgbColors(rgb1: rgba, rgb2: rgba) { result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch result {
                case .success:
                    self.status("\(self.lightHex) 灯条指令已发送")
                case .failure(let error):
                    self.status("RGB 灯条写入失败：\(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Helpers

    func status(_ text: String) {
        statusText = text
    }

    func log(_ text: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let line = LogLine(time: formatter.string(from: Date()), text: text)
        logLines.append(line)
        if logLines.count > 500 { logLines.removeFirst(logLines.count - 500) }
    }

    private func maskedSerial(_ serial: String) -> String {
        serial.count >= 4 ? "****" + serial.suffix(4) : "****"
    }
}

// MARK: - VehicleBleClient.Listener

extension VehicleHandshakeModel: VehicleBleClient.Listener {
    nonisolated func onStatus(_ message: String) {
        Task { @MainActor in self.status(message) }
    }

    nonisolated func onLog(_ message: String) {
        Task { @MainActor in self.log(message) }
    }

    nonisolated func onIdentity(_ identity: VehicleBleClient.Identity) {
        Task { @MainActor in
            self.identity = identity
            self.applyFirmwareForVehicle(identity.serial)
            self.phase = .ready
            self.status("已识别 \(self.maskedSerial(identity.serial))；\(identity.savedKey ? "车端存有密码" : "车端无保存密码")")
            self.attemptStoredLogin()
        }
    }

    nonisolated func onAuthenticated() {
        Task { @MainActor in
            self.isAuthenticated = true
            self.phase = .authenticated
        }
    }

    nonisolated func onDisconnected(_ reason: String) {
        Task { @MainActor in
            self.resetConnection(reason)
        }
    }
}

// MARK: - OTA listeners

extension VehicleHandshakeModel: VehicleBleClient.DisOtaListener, VehicleBleClient.TftOtaListener {
    nonisolated func onStage(_ message: String) {
        Task { @MainActor in
            self.ota?.stage = message
            self.status(message)
            self.log("[OTA] \(message)")
        }
    }

    nonisolated func onProgress(percent: Int, packetIndex: Int, packetCount: Int) {
        Task { @MainActor in
            self.ota?.percent = percent
            self.ota?.packetIndex = packetIndex
            self.ota?.packetCount = packetCount
            self.ota?.stage = "\(percent)%  (\(packetIndex)/\(packetCount))"
        }
    }
}
