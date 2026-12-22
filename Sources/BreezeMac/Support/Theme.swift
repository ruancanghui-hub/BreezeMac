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

    static let breeze = adaptive(0x0667D9, 0x69B3FF)
    static let panel = adaptive(0xFFFFFF, 0x292A2F)
    static let canvas = adaptive(0xF5F6F9, 0x191A1E)
    static let ink = adaptive(0x1B1C21, 0xF5F5F7)
    static let subtle = adaptive(0x626570, 0xB2B5C1)
    static let hair = adaptive(0xDFE1E7, 0x414349)
    static let tide = adaptive(0xE5F0FF, 0x1C395B)
    static let iris = adaptive(0x7A55CF, 0xBA9DFF)
    static let ocean = adaptive(0x007E9C, 0x5CD6EC)
    static let coral = adaptive(0xC25915, 0xFFAA65)
    static let mintLeaf = adaptive(0x068274, 0x51D7B7)
    static let surfaceLine = adaptive(0x0E1438, 0xFFFFFF).opacity(0.085)
}

extension View {
    func panelStyle(padding: CGFloat = 18) -> some View {
        modifier(InsetGroup(inset: padding))
    }

    @ViewBuilder
    func controlSurface<S: InsettableShape>(_ shape: S) -> some View {
        if #available(macOS 26, *) {
            self.background(Color.panel.opacity(0.56), in: shape)
                .glassEffect(.regular, in: shape)
                .overlay(shape.strokeBorder(Color.surfaceLine, lineWidth: 0.65).allowsHitTesting(false))
        } else {
            self.background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.surfaceLine, lineWidth: 0.7).allowsHitTesting(false))
                .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
        }
    }
}

private struct InsetGroup: ViewModifier {
    var inset: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        content.padding(inset)
            .background { shape.fill(Color.panel).shadow(color: .black.opacity(0.027), radius: 6, y: 2) }
            .overlay {
                shape.strokeBorder(contrast == .increased ? Color.subtle : Color.surfaceLine, lineWidth: 0.7)
                    .allowsHitTesting(false)
            }
    }
}

struct AccentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var still
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label.font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white).padding(.horizontal, 17).frame(minHeight: 35)
            .background {
                Capsule().fill(LinearGradient(colors: [.adaptive(0x1380F4, 0x167FF4), .adaptive(0x0265DF, 0x0368DE)],
                                              startPoint: .top, endPoint: .bottom))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 1))
                    .shadow(color: Color.blue.opacity(enabled ? 0.18 : 0), radius: 5, y: 2)
            }
            .contentShape(Capsule()).brightness(pressed ? -0.08 : 0)
            .scaleEffect(pressed && !still ? 0.975 : 1)
            .opacity(enabled ? 1 : 0.44)
            .animation(still ? nil : .easeOut(duration: 0.12), value: pressed)
    }
}

struct SoftButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color.ink).padding(.horizontal, 13).frame(minHeight: 31)
            .background(Color.ink.opacity(configuration.isPressed ? 0.14 : 0.065), in: Capsule())
            .opacity(enabled ? 1 : 0.42)
            .contentShape(Capsule())
    }
}

/// Compact macOS-style colored glyphs for destinations and shortcuts.
struct SymbolTile: View {
    var symbol: String
    var color: Color
    var side: CGFloat = 38

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.25, style: .continuous)
        Image(systemName: symbol).font(.system(size: side * 0.48, weight: .medium))
            .symbolRenderingMode(.monochrome).foregroundStyle(.white)
            .shadow(color: .black.opacity(0.12), radius: 0.8, y: 0.6)
            .frame(width: side, height: side)
            .background {
                shape.fill(color).overlay {
                    shape.fill(LinearGradient(stops: [
                        .init(color: .white.opacity(0.29), location: 0),
                        .init(color: .white.opacity(0.05), location: 0.60),
                        .init(color: .black.opacity(0.09), location: 1)
                    ], startPoint: .top, endPoint: .bottom))
                }
                .overlay(shape.strokeBorder(.white.opacity(0.21), lineWidth: 1))
                .shadow(color: color.opacity(0.17), radius: 2, y: 1)
            }.accessibilityHidden(true)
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
