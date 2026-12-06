import SwiftUI
import UIKit
import UniformTypeIdentifiers
import NinebotDebugCore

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
                    .font(.headline2)
                    .foregroundStyle(Theme.ink)
                Text("DIS / TFT 仪表固件工具")
                    .font(.bodyText)
                    .foregroundStyle(Theme.inkSecondary)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("免责声明").font(.cardTitle).foregroundStyle(Theme.ink)
                    Text("本工具用于个人设备调试与固件维护。固件写入可能导致仪表失效、车辆不可用或失去保修。")
                    Text("写入前请确认车辆型号、仪表方案和固件版本完全匹配。标注为“第三方用户上传固件”的文件由使用者自行确认来源、完整性和适用性。")
                    Text("因选错型号或写入不匹配固件造成的后果，由使用者自行承担。")
                    Text("App 只在蓝牙范围内与车辆通信，不上传任何数据。")
                        .foregroundStyle(Theme.inkSecondary)
                }
                .font(.system(size: 15))
                .foregroundStyle(Theme.ink)
                .lineSpacing(5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 24)
            }

            Button {
                onAccept()
            } label: {
                Text("我已知晓并继续")
            }
            .buttonStyle(FilledButtonStyle())
            .padding(.horizontal, 24)
            .padding(.bottom, 28)
        }
        .background(Theme.canvas.ignoresSafeArea())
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
                        Text("暂无记录").font(.footnote).foregroundStyle(Theme.inkSecondary)
                    } else {
                        ForEach(model.logLines) { LogRow(line: $0) }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.canvas.ignoresSafeArea())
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
