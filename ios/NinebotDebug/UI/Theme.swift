import SwiftUI

/// Apple-style design tokens (from the apple-design skill), expressed as Swift.
///
/// Palette: #FFFFFF / #F5F5F7 / #1D1D1F, text #6E6E73, one accent blue used
/// sparingly. Generous whitespace, 20 pt radii, single soft shadow. Typography
/// uses the system stack (SF Pro / PingFang SC) so Chinese and Latin both render
/// with the platform's own cut.
enum Theme {
    // Backgrounds
    static let canvas = Color(red: 0.961, green: 0.961, blue: 0.969)   // #F5F5F7
    static let surface = Color.white
    static let elevated = Color(red: 0.984, green: 0.984, blue: 0.992) // #FBFBFD

    // Text
    static let ink = Color(red: 0.114, green: 0.114, blue: 0.122)      // #1D1D1F
    static let inkSecondary = Color(red: 0.431, green: 0.431, blue: 0.451) // #6E6E73
    static let inkTertiary = Color(red: 0.525, green: 0.525, blue: 0.545)  // #86868B

    // Accents
    static let accent = Color(red: 0.0, green: 0.4, blue: 0.8)         // #0066CC
    static let green = Color(red: 0.176, green: 0.549, blue: 0.235)    // #2D8C3C
    static let orange = Color(red: 0.910, green: 0.365, blue: 0.016)   // #E85D04
    static let red = Color(red: 0.890, green: 0.0, blue: 0.0)          // #E30000

    static let hairline = Color.black.opacity(0.06)
    static let fill = Color(red: 0.949, green: 0.949, blue: 0.961)
}

// MARK: - Typography

extension Font {
    static func display(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold, design: .default)
    }

    static let headline1 = Font.system(size: 34, weight: .bold)
    static let headline2 = Font.system(size: 28, weight: .bold)
    static let section = Font.system(size: 20, weight: .semibold)
    static let cardTitle = Font.system(size: 17, weight: .semibold)
    static let bodyText = Font.system(size: 15, weight: .regular)
    static let footnote = Font.system(size: 13, weight: .regular)
}

// MARK: - Components

struct Panel<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.cardTitle)
                    .foregroundStyle(Theme.ink)
                if let subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: Color.black.opacity(0.04), radius: 14, x: 0, y: 6)
    }
}

struct Pill: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(tint.opacity(0.10)))
    }
}

struct ActionRow: View {
    let icon: String
    let title: String
    var detail: String?
    var note: String?
    var tint: Color = Theme.accent
    var destructive = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(destructive ? Theme.red : tint)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(destructive ? Theme.red : Theme.ink)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let note {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.orange)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.inkTertiary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 10)
    }
}

/// Apple-style primary/secondary buttons used across the screen.
struct FilledButtonStyle: ButtonStyle {
    var tint: Color = Theme.accent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(tint.opacity(configuration.isPressed ? 0.75 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct TintedButtonStyle: ButtonStyle {
    var tint: Color = Theme.accent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(tint.opacity(configuration.isPressed ? 0.16 : 0.08))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct SectionHeader: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(Theme.inkTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 4)
    }
}

struct LogRow: View {
    let line: VehicleHandshakeModel.LogLine

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(line.time)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Theme.inkTertiary)
            Text(line.text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
