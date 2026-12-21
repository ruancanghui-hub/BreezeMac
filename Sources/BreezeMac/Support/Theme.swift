import SwiftUI

extension Color {
    static func adaptive(_ day: Int, _ night: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let n = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day
            return NSColor(srgbRed: CGFloat((n >> 16) & 255) / 255,
                           green: CGFloat((n >> 8) & 255) / 255,
                           blue: CGFloat(n & 255) / 255, alpha: 1)
        })
    }
    static let breeze = adaptive(0x008579, 0x55D7C3)
    static let panel = adaptive(0xFFFFFF, 0x252C33)
    static let canvas = adaptive(0xF5F8FA, 0x191F26)
    static let ink = adaptive(0x182E38, 0xEBF4F6)
    static let subtle = adaptive(0x5F737F, 0xA5B5C2)
    static let hair = adaptive(0xDAE4E9, 0x39424C)
    static let tide = adaptive(0xDDF3EF, 0x1D4545)
    static let iris = adaptive(0x7964CD, 0xAE9FF8)
    static let ocean = adaptive(0x347BDD, 0x72B4FF)
    static let coral = adaptive(0xCF7235, 0xFFAB68)
}

extension View {
    func panelStyle(padding: CGFloat = 18) -> some View {
        self.padding(padding)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.hair.opacity(0.58), lineWidth: 0.8) }
            .shadow(color: Color.black.opacity(0.022), radius: 6, y: 3)
    }
}

struct AccentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white).padding(.horizontal, 20).frame(minHeight: 38)
            .background(LinearGradient(colors: [Color(red: 0.0, green: 0.62, blue: 0.55), Color(red: 0.0, green: 0.485, blue: 0.47)], startPoint: .topLeading, endPoint: .bottomTrailing), in: Capsule())
            .shadow(color: Color.breeze.opacity(0.18), radius: 6, y: 3)
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.42)
            .contentShape(Capsule())
    }
}

struct SoftButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color.breeze).padding(.horizontal, 14).frame(minHeight: 32)
            .background(Color.breeze.opacity(configuration.isPressed ? 0.20 : 0.1), in: Capsule())
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Capsule())
    }
}

struct SymbolTile: View {
    var symbol: String
    var color: Color
    var side: CGFloat = 38
    var body: some View {
        Image(systemName: symbol).font(.system(size: side * 0.46, weight: .medium))
            .foregroundStyle(color).frame(width: side, height: side)
            .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: side * 0.31))
    }
}

enum Units {
    static func bytes(_ n: Int64) -> String {
        guard n > 0 else { return "0 B" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.zeroPadsFractionDigits = false
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: n)
    }

    static func percent(_ d: Double) -> String { String(format: "%.0f%%", d) }
    static func compact(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }
}
