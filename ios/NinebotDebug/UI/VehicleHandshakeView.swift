import SwiftUI
import UniformTypeIdentifiers
import NinebotDebugCore

struct VehicleHandshakeView: View {
    @EnvironmentObject private var model: VehicleHandshakeModel

    @State private var acceptedDisclaimer = false
    @State private var importDIS = false
    @State private var importTFT = false
    @State private var showColorSheet = false
    @State private var showLog = false
    @State private var prompt: FlashPrompt?
    @State private var showProfilePicker = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    connectionCard
                    if !model.hits.isEmpty { resultsCard }
                    if let ota = model.ota { progressCard(ota) }
                    firmwareCard
                    writeCard
                    customCard
                    lightCard
                    logCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("九号调试")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showLog = true
                    } label: {
                        Image(systemName: "text.alignleft")
                    }
                }
            }
            .sheet(isPresented: $showLog) { LogSheet() }
            .sheet(isPresented: $showColorSheet) { ColorSheet() }
            .sheet(isPresented: $importDIS) {
                FirmwareImporter(tft: false) { url in
                    model.importFirmware(from: url, tft: false)
                }
            }
            .sheet(isPresented: $importTFT) {
                FirmwareImporter(tft: true) { url in
                    model.importFirmware(from: url, tft: true)
                }
            }
            .confirmationDialog("固件型号", isPresented: $showProfilePicker, titleVisibility: .visible) {
                ForEach(FirmwareLibrary.profiles, id: \.self) { profile in
                    Button(profile) { model.selectedFirmware = profile }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("切换后，写入项会按该型号的固件库执行")
            }
            .alert(item: $prompt) { prompt in
                Alert(
                    title: Text(prompt.title),
                    message: Text(prompt.message),
                    primaryButton: .destructive(Text(prompt.confirmLabel)) {
                        if prompt.stage == .first {
                            let next = FlashPrompt(kind: prompt.kind, stage: .second)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                self.prompt = next
                            }
                        } else {
                            model.flash(prompt.kind)
                        }
                    },
                    secondaryButton: .cancel(Text("取消"))
                )
            }
            .alert("提示", isPresented: Binding(
                get: { model.alertMessage != nil },
                set: { if !$0 { model.alertMessage = nil } }
            )) {
                Button("知道了", role: .cancel) { model.alertMessage = nil }
            } message: {
                Text(model.alertMessage ?? "")
            }
            .fullScreenCover(isPresented: Binding(
                get: { !acceptedDisclaimer },
                set: { acceptedDisclaimer = !$0 }
            )) {
                DisclaimerView(onAccept: { acceptedDisclaimer = true })
            }
        }
    }

    // MARK: - Connection

    private var phaseColor: Color {
        switch model.phase {
        case .authenticated: return Theme.success
        case .connecting, .scanning, .ready: return Theme.warning
        case .failed: return Theme.accent
        case .idle: return .secondary
        }
    }

    private var phaseLabel: String {
        switch model.phase {
        case .idle: return "未连接"
        case .scanning: return "扫描中"
        case .connecting: return "连接中"
        case .ready: return "已连接 · 未认证"
        case .authenticated: return "已认证"
        case .failed: return "已断开"
        }
    }

    private var connectionCard: some View {
        Card(title: "车辆", subtitle: model.statusText) {
            HStack(spacing: 8) {
                StatusDot(color: phaseColor)
                Text(phaseLabel)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(phaseColor)
                Spacer()
                Text(model.deviceLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button {
                    model.scan(unfiltered: false)
                } label: {
                    Label("扫描车辆", systemImage: "dot.radiowaves.left.and.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(model.isBusy)

                Button {
                    model.scan(unfiltered: true)
                } label: {
                    Label("无过滤", systemImage: "antenna.radiowaves.left.and.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(model.isBusy)
            }

            if model.identity != nil {
                HStack(spacing: 10) {
                    Button {
                        model.pair()
                    } label: {
                        Label(model.isPairing ? "配对中…" : "临时配对认证", systemImage: "key.horizontal")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(model.isAuthenticated ? Color.secondary : Theme.accent)
                    .disabled(model.isAuthenticated || model.isPairing || model.ota?.running == true)

                    Button(role: .destructive) {
                        model.disconnect()
                    } label: {
                        Text("断开")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }

                if let identity = model.identity {
                    Text(identity.savedKey
                         ? "车端已保存 BLE 密码；本机钥匙串中的密钥会自动尝试认证。"
                         : "车端没有保存 BLE 密码，需要一次临时配对（通电后短按 P 键确认）。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var resultsCard: some View {
        Card(title: "发现的设备", subtitle: "\(model.hits.count) 个 · 点按连接") {
            ForEach(model.hits) { hit in
                Button {
                    model.connect(hit)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "bicycle")
                            .foregroundStyle(Theme.accent)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hit.modelLabel ?? hit.name)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.primary)
                            Text("\(hit.name) · \(hit.rssi) dBm")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .disabled(model.isBusy)
                Divider()
            }
        }
    }

    // MARK: - Firmware

    private var firmwareCard: some View {
        Card(title: "固件型号", subtitle: "扫描到 0WDA / 4LDA / 2PDE / 1RDA 会自动切换") {
            Button {
                guard model.ota?.running != true else { return }
                showProfilePicker = true
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.selectedFirmware)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(model.hasTFT ? "含 TFT 内置固件" : "无 TFT 内置固件")
                            .font(.caption)
                            .foregroundStyle(model.hasTFT ? .secondary : Theme.warning)
                    }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(Color(uiColor: .tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)

            HStack {
                Text("基线 \(model.firmwareProfileLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    private var writeCard: some View {
        Card(
            title: "固件写入",
            subtitle: model.isAuthenticated
                ? "两次确认；写入期间保持车辆上电"
                : "未认证：点击写入会提示先连接车辆"
        ) {
            operation(.stock, icon: "arrow.counterclockwise", title: "DIS · 原厂基线",
                      detail: "\(model.firmwareProfileLabel) · 恢复出厂显示固件")
            Divider()
            operation(.speed, icon: "speedometer", title: "DIS · 速度解锁",
                      detail: "只解除速度显示上限 · \(model.selectedFirmware)",
                      destructive: true, badge: model.speedThirdPartyNote)
            if model.hasVoltageVariants {
                Divider()
                operation(.voltageUnlock, icon: "textformat.123", title: "DIS · 显示解锁 + 时间电压",
                          detail: "解锁显示内容并启用时间电压源", destructive: true)
                Divider()
                operation(.voltageStock, icon: "clock.arrow.circlepath", title: "DIS · 原厂 + 时间电压",
                          detail: "原厂显示内容，使用时间电压源")
            }
            if model.hasTFT {
                Divider()
                operation(.tftStock, icon: "display", title: "TFT · 原厂 v341",
                          detail: "恢复内置 TFT 固件")
            } else {
                Text("当前方案没有内置 TFT 固件；TFT 写入已禁用")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }
        }
    }

    private func operation(
        _ kind: VehicleHandshakeModel.FirmwareKind,
        icon: String,
        title: String,
        detail: String,
        destructive: Bool = false,
        badge: String? = nil
    ) -> some View {
        Button {
            guard model.ota?.running != true else { return }
            guard model.isAuthenticated else {
                model.alertMessage = "车辆尚未完成 Encryption2 认证，请先在上方连接并配对"
                return
            }
            prompt = FlashPrompt(kind: kind, stage: .first)
        } label: {
            OperationRow(icon: icon, title: title, detail: detail, badge: badge, destructive: destructive)
        }
        .buttonStyle(.plain)
        .disabled(model.ota?.running == true)
    }

    // MARK: - Custom firmware

    private var customCard: some View {
        Card(title: "自定义固件", subtitle: "从文件导入，导入后同样走两次确认") {
            customRow(title: "DIS 固件", firmware: model.customDIS,
                      onPick: { importDIS = true },
                      onWrite: { prompt = FlashPrompt(kind: .customDIS, stage: .first) },
                      enabled: model.ota?.running != true && model.customDIS != nil)
            Divider()
            customRow(title: "TFT 固件", firmware: model.customTFT,
                      onPick: { importTFT = true },
                      onWrite: { prompt = FlashPrompt(kind: .customTFT, stage: .first) },
                      enabled: model.ota?.running != true && model.customTFT != nil)
        }
    }

    private func customRow(
        title: String,
        firmware: VehicleHandshakeModel.LocalFirmware?,
        onPick: @escaping () -> Void,
        onWrite: @escaping () -> Void,
        enabled: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            if let firmware {
                Text("\(firmware.name) · \(firmware.sizeLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("SHA-256 \(firmware.sha256.prefix(20))…")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            } else {
                Text("未选择文件").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button("选择文件", action: onPick)
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                Button("写入", action: onWrite)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .frame(maxWidth: .infinity)
                    .disabled(!enabled)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Light

    private var lightCard: some View {
        Card(title: "灯条颜色", subtitle: "两侧 RGB 同时设置") {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(hex: model.lightColor))
                    .frame(width: 46, height: 32)
                Text(model.lightHex)
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                Spacer()
                Button("调整") { showColorSheet = true }
                    .buttonStyle(.bordered)
                Button("发送") { model.sendHandleColor() }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .disabled(model.ota?.running == true)
            }
        }
    }

    // MARK: - Logs

    private var logCard: some View {
        Card(title: "报告", subtitle: "最近 \(min(model.logLines.count, 5)) 条") {
            if model.logLines.isEmpty {
                Text("暂无记录").font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.logLines.suffix(5)) { LogRow(line: $0) }
                }
            }
            Button("查看完整报告") { showLog = true }
                .buttonStyle(.bordered)
        }
    }

    private func progressCard(_ ota: VehicleHandshakeModel.OTAState) -> some View {
        Card(title: ota.outcome ?? "写入中", subtitle: ota.title) {
            if ota.running {
                ProgressView(value: Double(max(0, min(100, ota.percent))), total: 100)
                    .tint(Theme.accent)
            }
            Text(ota.stage)
                .font(.caption)
                .foregroundStyle(ota.outcome == nil ? .secondary : (ota.outcome?.contains("失败") == true ? Theme.accent : Theme.success))
            if ota.packetCount > 0 {
                Text("\(ota.percent)%  (\(ota.packetIndex)/\(ota.packetCount))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if !ota.running {
                Button("关闭") { model.dismissOTA() }
                    .buttonStyle(.bordered)
            }
        }
    }
}

// MARK: - Confirmation

private struct FlashPrompt: Identifiable {
    enum Stage { case first, second }
    let id = UUID()
    let kind: VehicleHandshakeModel.FirmwareKind
    let stage: Stage

    var title: String { stage == .first ? "确认写入固件" : "二次确认" }
    var confirmLabel: String { stage == .first ? "继续" : "确认写入" }

    var message: String {
        let target = targetLabel
        switch stage {
        case .first:
            var text = "目标：\(target)\n\n写入期间保持车辆上电，不要锁车或断开蓝牙。"
            if kind == .speed {
                text += "\n\n此固件只解除仪表速度显示上限，不包含时间电压、灯条或其他显示修改。"
            }
            return text
        case .second:
            return "即将向 \(target) 写入固件。\n\n再次确认继续写入。"
        }
    }

    private var targetLabel: String {
        switch kind {
        case .tftStock, .customTFT: return "TFT 板 0x23"
        default: return "DIS 板 0x01"
        }
    }
}

// MARK: - Colour helpers

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }

    var hexWord: UInt32? {
        let ui = UIColor(self)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard ui.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        return (UInt32(red * 255) << 16) | (UInt32(green * 255) << 8) | UInt32(blue * 255)
    }
}
