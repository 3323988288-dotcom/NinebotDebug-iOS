import SwiftUI
import UniformTypeIdentifiers
import NinebotDebugCore

/// Apple-style single screen: hero status → device list → firmware profile →
/// write actions → custom firmware → handle light → report.
struct VehicleHandshakeView: View {
    @EnvironmentObject private var model: VehicleHandshakeModel

    @State private var acceptedDisclaimer = false
    @State private var importDIS = false
    @State private var importTFT = false
    @State private var showLog = false
    @State private var prompt: FlashPrompt?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    hero
                    connectionPanel
                    if !model.hits.isEmpty { devicePanel }
                    if let ota = model.ota { progressPanel(ota) }
                    firmwarePanel
                    writePanel
                    customPanel
                    lightPanel
                    reportPanel
                    footer
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
            .background(Theme.canvas.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("九号调试")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showLog = true
                    } label: {
                        Image(systemName: "list.bullet.rectangle")
                            .foregroundStyle(Theme.accent)
                    }
                }
            }
            .sheet(isPresented: $showLog) { LogSheet() }
            .sheet(isPresented: $importDIS) {
                FirmwareImporter(tft: false) { model.importFirmware(from: $0, tft: false) }
            }
            .sheet(isPresented: $importTFT) {
                FirmwareImporter(tft: true) { model.importFirmware(from: $0, tft: true) }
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

    // MARK: - Hero

    private var phaseTint: Color {
        switch model.phase {
        case .authenticated: return Theme.green
        case .connecting, .scanning, .ready: return Theme.orange
        case .failed: return Theme.red
        case .idle: return Theme.inkTertiary
        }
    }

    private var phaseText: String {
        switch model.phase {
        case .idle: return "未连接"
        case .scanning: return "扫描中"
        case .connecting: return "连接中"
        case .ready: return "已连接"
        case .authenticated: return "已认证"
        case .failed: return "已断开"
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("仪表固件")
                .font(.headline1)
                .foregroundStyle(Theme.ink)
            Text(model.statusText)
                .font(.bodyText)
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Pill(text: phaseText, tint: phaseTint)
                if let identity = model.identity {
                    Pill(text: model.deviceLabel, tint: Theme.accent)
                    if identity.savedKey {
                        Pill(text: "车端存有密钥", tint: Theme.inkSecondary)
                    }
                }
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Connection

    private var connectionPanel: some View {
        Panel(title: "连接车辆", subtitle: "扫描 8 秒；无过滤模式会列出全部 BLE 广播") {
            HStack(spacing: 12) {
                Button {
                    model.scan(unfiltered: false)
                } label: {
                    Label("扫描车辆", systemImage: "dot.radiowaves.left.and.right")
                }
                .buttonStyle(FilledButtonStyle())
                .disabled(model.isBusy)

                Button {
                    model.scan(unfiltered: true)
                } label: {
                    Label("无过滤", systemImage: "antenna.radiowaves.left.and.right")
                }
                .buttonStyle(TintedButtonStyle())
                .disabled(model.isBusy)
            }

            if model.identity != nil {
                HStack(spacing: 12) {
                    Button {
                        model.pair()
                    } label: {
                        Label(model.isPairing ? "配对中…" : "临时配对认证", systemImage: "key.horizontal")
                    }
                    .modifier(PairButtonStyle(authenticated: model.isAuthenticated))
                    .disabled(model.isAuthenticated || model.isPairing || model.ota?.running == true)

                    Button(role: .destructive) {
                        model.disconnect()
                    } label: {
                        Text("断开")
                    }
                    .buttonStyle(TintedButtonStyle(tint: Theme.red))
                }

                if let identity = model.identity {
                    Text(identity.savedKey
                         ? "车端已保存 BLE 密码。本机钥匙串中的密钥会自动尝试认证。"
                         : "车端没有保存 BLE 密码，需要一次临时配对：通电后短按车上 P 键确认。")
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var devicePanel: some View {
        Panel(title: "发现 \(model.hits.count) 台设备", subtitle: "点按连接；信号越强越靠前") {
            VStack(spacing: 0) {
                ForEach(Array(model.hits.enumerated()), id: \.element.id) { index, hit in
                    Button {
                        model.connect(hit)
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "scooter")
                                .font(.system(size: 18))
                                .foregroundStyle(Theme.accent)
                                .frame(width: 26)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(hit.modelLabel ?? hit.name)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                Text("\(hit.name) · \(hit.rssi) dBm")
                                    .font(.footnote)
                                    .foregroundStyle(Theme.inkSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.inkTertiary)
                        }
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isBusy)
                    if index < model.hits.count - 1 {
                        Divider().overlay(Theme.hairline)
                    }
                }
            }
        }
    }

    // MARK: - Firmware profile

    private var firmwarePanel: some View {
        Panel(title: "固件型号", subtitle: "0WDA / 4LDA / 2PDE / 1RDA 连接后自动切换") {
            Menu {
                ForEach(FirmwareLibrary.profiles, id: \.self) { profile in
                    Button {
                        model.selectedFirmware = profile
                    } label: {
                        if profile == model.selectedFirmware {
                            Label(profile, systemImage: "checkmark")
                        } else {
                            Text(profile)
                        }
                    }
                }
            } label: {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.selectedFirmware)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Text(model.hasTFT ? "含 TFT 内置固件" : "无 TFT 内置固件")
                            .font(.footnote)
                            .foregroundStyle(model.hasTFT ? Theme.inkSecondary : Theme.orange)
                    }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.inkTertiary)
                }
                .padding(16)
                .background(Theme.elevated)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Theme.hairline, lineWidth: 1)
                )
            }
            .disabled(model.ota?.running == true)

            HStack(spacing: 8) {
                Text("基线")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkTertiary)
                Text(model.firmwareProfileLabel)
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSecondary)
                Spacer()
            }
        }
    }

    // MARK: - Writes

    private var writePanel: some View {
        Panel(
            title: "固件写入",
            subtitle: model.isAuthenticated
                ? "两次确认；写入期间保持车辆上电，不要锁车"
                : "未认证：点按写入会提示先连接车辆"
        ) {
            VStack(spacing: 0) {
                writeRow(.stock, icon: "arrow.counterclockwise", title: "DIS · 原厂基线",
                         detail: "\(model.firmwareProfileLabel) · 恢复出厂显示")
                Divider().overlay(Theme.hairline)
                writeRow(.speed, icon: "speedometer", title: "DIS · 速度解锁",
                         detail: "只解除速度显示上限 · \(model.selectedFirmware)",
                         destructive: true, note: model.speedThirdPartyNote)
                if model.hasVoltageVariants {
                    Divider().overlay(Theme.hairline)
                    writeRow(.voltageUnlock, icon: "textformat.123", title: "DIS · 显示解锁 + 时间电压",
                             detail: "解锁显示内容并启用时间电压源", destructive: true)
                    Divider().overlay(Theme.hairline)
                    writeRow(.voltageStock, icon: "clock.arrow.circlepath", title: "DIS · 原厂 + 时间电压",
                             detail: "原厂显示内容，使用时间电压源")
                }
                if model.hasTFT {
                    Divider().overlay(Theme.hairline)
                    writeRow(.tftStock, icon: "display", title: "TFT · 原厂 v341",
                             detail: "恢复内置 TFT 固件")
                } else {
                    Divider().overlay(Theme.hairline)
                    Text("当前方案没有内置 TFT 固件，TFT 写入不可用")
                        .font(.footnote)
                        .foregroundStyle(Theme.orange)
                        .padding(.top, 12)
                }
            }
        }
    }

    private func writeRow(
        _ kind: VehicleHandshakeModel.FirmwareKind,
        icon: String,
        title: String,
        detail: String,
        destructive: Bool = false,
        note: String? = nil
    ) -> some View {
        Button {
            guard model.ota?.running != true else { return }
            guard model.isAuthenticated else {
                model.alertMessage = "车辆尚未完成 Encryption2 认证，请先连接并完成配对"
                return
            }
            prompt = FlashPrompt(kind: kind, stage: .first)
        } label: {
            ActionRow(icon: icon, title: title, detail: detail, note: note, destructive: destructive)
        }
        .buttonStyle(.plain)
        .disabled(model.ota?.running == true)
    }

    // MARK: - Custom firmware

    private var customPanel: some View {
        Panel(title: "自定义固件", subtitle: "从文件导入；写入前校验大小与 SHA-256") {
            VStack(spacing: 16) {
                customRow(
                    title: "DIS 固件",
                    firmware: model.customDIS,
                    pick: { importDIS = true },
                    write: { prompt = FlashPrompt(kind: .customDIS, stage: .first) },
                    enabled: model.ota?.running != true && model.customDIS != nil
                )
                Divider().overlay(Theme.hairline)
                customRow(
                    title: "TFT 固件",
                    firmware: model.customTFT,
                    pick: { importTFT = true },
                    write: { prompt = FlashPrompt(kind: .customTFT, stage: .first) },
                    enabled: model.ota?.running != true && model.customTFT != nil
                )
            }
        }
    }

    private func customRow(
        title: String,
        firmware: VehicleHandshakeModel.LocalFirmware?,
        pick: @escaping () -> Void,
        write: @escaping () -> Void,
        enabled: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.ink)
            if let firmware {
                Text("\(firmware.name) · \(firmware.sizeLabel)")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSecondary)
                Text("SHA-256 \(firmware.sha256.prefix(24))…")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.inkTertiary)
            } else {
                Text("未选择文件")
                    .font(.footnote)
                    .foregroundStyle(Theme.inkTertiary)
            }
            HStack(spacing: 12) {
                Button("选择文件", action: pick)
                    .buttonStyle(TintedButtonStyle())
                Button("写入", action: write)
                    .buttonStyle(FilledButtonStyle(tint: Theme.accent))
                    .disabled(!enabled)
                    .opacity(enabled ? 1 : 0.4)
            }
        }
    }

    // MARK: - Handle light

    private var lightPanel: some View {
        Panel(title: "灯条颜色", subtitle: "两侧 RGB 灯条同时设为同一颜色") {
            // Preview + hex
            HStack(spacing: 16) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(hex: model.lightColor))
                    .frame(height: 64)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Theme.hairline, lineWidth: 1)
                    )
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.lightHex)
                        .font(.system(size: 17, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                    Text(model.lightColor == 0xFFFFFF ? "白光" : "自定义")
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                }
                Spacer()
            }

            // Hue
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("色相").font(.footnote).foregroundStyle(Theme.inkSecondary)
                    Spacer()
                    Text("\(Int(hue.wrappedValue * 360))°")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.inkTertiary)
                }
                Slider(value: hue, in: 0...1)
                    .tint(Color(hue: hue.wrappedValue, saturation: 1, brightness: 1))
            }

            // Brightness / saturation
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("亮度").font(.footnote).foregroundStyle(Theme.inkSecondary)
                    Spacer()
                    Text("\(Int(brightness.wrappedValue * 100))%")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.inkTertiary)
                }
                Slider(value: brightness, in: 0.15...1)
                    .tint(Color(hex: model.lightColor))
            }

            // Presets
            HStack(spacing: 12) {
                ForEach(Self.presets, id: \.self) { value in
                    Button {
                        model.lightColor = value
                    } label: {
                        Circle()
                            .fill(Color(hex: value))
                            .frame(width: 34, height: 34)
                            .overlay(
                                Circle().stroke(
                                    model.lightColor == value ? Theme.ink.opacity(0.35) : Theme.hairline,
                                    lineWidth: model.lightColor == value ? 2 : 1
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }

            Button {
                model.sendHandleColor()
            } label: {
                Label("发送到两侧灯条", systemImage: "light.beacon.max")
            }
            .buttonStyle(FilledButtonStyle())
            .disabled(model.ota?.running == true)
        }
    }

    private static let presets: [UInt32] = [
        0xFF40A0, 0x40E0FF, 0x7C4DFF,
        0x3DFF88, 0xFFF06A, 0xFFFFFF
    ]

    /// HSB accessors so the sliders and the stored word stay in sync.
    private var hue: Binding<Double> {
        Binding(
            get: { Double(hsb.wrappedValue.h) },
            set: { value in
                let current = hsb.wrappedValue
                model.lightColor = Self.word(h: value, s: max(current.s, 0.55), b: current.b)
            }
        )
    }

    private var brightness: Binding<Double> {
        Binding(
            get: { Double(hsb.wrappedValue.b) },
            set: { value in
                let current = hsb.wrappedValue
                model.lightColor = Self.word(h: current.h, s: current.s, b: value)
            }
        )
    }

    private var hsb: Binding<(h: Double, s: Double, b: Double)> {
        Binding(
            get: {
                let ui = UIColor(Color(hex: model.lightColor))
                var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                if ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a) {
                    return (Double(h), Double(s), Double(b))
                }
                return (0.9, 0.7, 1.0)
            },
            set: { value in
                model.lightColor = Self.word(h: value.h, s: value.s, b: value.b)
            }
        )
    }

    private static func word(h: Double, s: Double, b: Double) -> UInt32 {
        let color = UIColor(hue: CGFloat(h), saturation: CGFloat(s), brightness: CGFloat(b), alpha: 1)
        var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &bl, alpha: &a)
        return (UInt32(r * 255) << 16) | (UInt32(g * 255) << 8) | UInt32(bl * 255)
    }

    // MARK: - Report

    private var reportPanel: some View {
        Panel(title: "报告", subtitle: model.logLines.isEmpty ? "暂无记录" : "最近 \(min(model.logLines.count, 5)) 条") {
            if !model.logLines.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.logLines.suffix(5)) { LogRow(line: $0) }
                }
            }
            Button("查看完整报告") { showLog = true }
                .buttonStyle(TintedButtonStyle())
        }
    }

    private var footer: some View {
        VStack(spacing: 6) {
            Text("仅本机与车辆之间通信")
                .font(.system(size: 12))
                .foregroundStyle(Theme.inkTertiary)
            Text("固件写入有风险，选错型号可能导致仪表失效")
                .font(.system(size: 12))
                .foregroundStyle(Theme.inkTertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    private func progressPanel(_ ota: VehicleHandshakeModel.OTAState) -> some View {
        Panel(title: ota.outcome ?? "写入中", subtitle: ota.title) {
            if ota.running {
                ProgressView(value: Double(max(0, min(100, ota.percent))), total: 100)
                    .tint(Theme.accent)
            }
            Text(ota.stage)
                .font(.footnote)
                .foregroundStyle(ota.outcome == nil ? Theme.inkSecondary
                                 : (ota.outcome?.contains("失败") == true ? Theme.red : Theme.green))
            if ota.packetCount > 0 {
                Text("\(ota.percent)%  (\(ota.packetIndex)/\(ota.packetCount))")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.inkSecondary)
            }
            if !ota.running {
                Button("关闭") { model.dismissOTA() }
                    .buttonStyle(TintedButtonStyle())
            }
        }
    }
}

/// `buttonStyle` needs one concrete style type, so the pair button switches
/// between the two looks through a modifier instead of a ternary.
private struct PairButtonStyle: ViewModifier {
    let authenticated: Bool

    func body(content: Content) -> some View {
        if authenticated {
            content.buttonStyle(TintedButtonStyle())
        } else {
            content.buttonStyle(FilledButtonStyle())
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
        switch stage {
        case .first:
            var text = "目标：\(targetLabel)\n\n写入期间保持车辆上电，不要锁车或断开蓝牙。"
            if kind == .speed {
                text += "\n\n此固件只解除仪表速度显示上限，不包含时间电压、灯条或其他显示修改。"
            }
            return text
        case .second:
            return "即将向 \(targetLabel) 写入固件。\n\n再次确认继续写入。"
        }
    }

    private var targetLabel: String {
        switch kind {
        case .tftStock, .customTFT: return "TFT 板 0x23"
        default: return "DIS 板 0x01"
        }
    }
}

// MARK: - Colour bridge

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
