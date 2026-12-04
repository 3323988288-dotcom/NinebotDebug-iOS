import SwiftUI

/// Fresh visual language for the iOS port: system grouped background, cards,
/// Ninebot red accent, SF Symbols. Deliberately different from the Android
/// tool's hand-drawn dark panels.
enum Theme {
    static let accent = Color(red: 0.90, green: 0.06, blue: 0.12)
    static let background = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let secondaryText = Color.secondary
    static let success = Color(red: 0.13, green: 0.65, blue: 0.35)
    static let warning = Color(red: 0.90, green: 0.55, blue: 0.05)
}

struct Card<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct StatusDot: View {
    let color: Color

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .overlay(Circle().stroke(color.opacity(0.25), lineWidth: 6))
    }
}

struct OperationRow: View {
    let icon: String
    let title: String
    var detail: String?
    var badge: String?
    var destructive = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(destructive ? Theme.accent : .primary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(destructive ? Theme.accent : .primary)
                    if let badge {
                        Text(badge)
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Theme.warning.opacity(0.18)))
                            .foregroundStyle(Theme.warning)
                    }
                }
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 6)
    }
}

struct LogRow: View {
    let line: VehicleHandshakeModel.LogLine

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(line.time)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
            Text(line.text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
