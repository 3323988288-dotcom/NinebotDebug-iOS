import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Disclaimer (Android SplashActivity)

struct DisclaimerView: View {
    let onAccept: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 40)
            VStack(spacing: 10) {
                Image(systemName: "scooter")
                    .font(.system(size: 52, weight: .regular))
                    .foregroundStyle(Theme.accent)
                Text("九号调试")
                    .font(.system(size: 26, weight: .bold))
                Text("DIS / TFT 仪表固件工具")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("免责声明").font(.headline)
                    Text("本工具用于个人设备调试与固件维护。固件写入可能导致仪表失效、车辆不可用或失去保修。")
                    Text("写入前请确认车辆型号、仪表方案和固件版本完全匹配。标注为“第三方用户上传固件”的文件由使用者自行确认来源、完整性和适用性。")
                    Text("因选错型号或写入不匹配固件造成的后果，由使用者自行承担。")
                    Text("App 只在蓝牙范围内与车辆通信，不上传任何数据。")
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 15))
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 24)
            }

            Button {
                onAccept()
            } label: {
                Text("我已知晓并继续")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .padding(.horizontal, 24)
            .padding(.bottom, 28)
        }
        .background(Theme.background.ignoresSafeArea())
    }
}

// MARK: - Log

struct LogSheet: View {
    @EnvironmentObject private var model: VehicleHandshakeModel
    @Environment(\.dismiss) private var dismiss
    @State private var showShare = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    if model.logLines.isEmpty {
                        Text("暂无记录").font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(model.logLines) { LogRow(line: $0) }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("报告")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("分享") { showShare = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showShare) {
                ShareSheet(items: [model.logText])
            }
        }
    }
}

// MARK: - Colour

struct ColorSheet: View {
    @EnvironmentObject private var model: VehicleHandshakeModel
    @Environment(\.dismiss) private var dismiss

    private static let presets: [UInt32] = [
        0xFFFF40A0, 0xFF40E0FF, 0xFF7C4DFF,
        0xFF3DFF88, 0xFFFFF06A, 0xFFFFFFFF
    ]

    private var binding: Binding<Color> {
        Binding(
            get: { Color(hex: model.lightColor) },
            set: { model.lightColor = $0.hexWord ?? model.lightColor }
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(hex: model.lightColor))
                    .frame(height: 90)
                    .overlay(
                        Text(model.lightHex)
                            .font(.system(size: 18, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .shadow(radius: 2)
                    )

                ColorPicker("选择颜色", selection: binding, supportsOpacity: false)
                    .font(.headline)

                HStack(spacing: 12) {
                    ForEach(Self.presets, id: \.self) { value in
                        Button {
                            model.lightColor = value
                        } label: {
                            Circle()
                                .fill(Color(hex: value))
                                .frame(width: 36, height: 36)
                                .overlay(Circle().stroke(Color.primary.opacity(0.12), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer()

                Button {
                    model.sendHandleColor()
                    dismiss()
                } label: {
                    Text("发送到两侧灯条")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(model.ota?.running == true)
            }
            .padding(20)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("灯条颜色")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - File picking

struct FirmwareImporter: UIViewControllerRepresentable {
    let tft: Bool
    let onPick: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data, .item], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void

        init(onPick: @escaping (URL) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { onPick(url) }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
