import SwiftUI

extension Color {
    private static func adaptive(_ light: Int, _ dark: Int, boostContrast: Bool = false) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.accessibilityHighContrastAqua,
                                                    .accessibilityHighContrastDarkAqua, .aqua, .darkAqua])
            if boostContrast && match == .accessibilityHighContrastAqua { return .black }
            if boostContrast && match == .accessibilityHighContrastDarkAqua { return .white }
            let rgb = match == .darkAqua || match == .accessibilityHighContrastDarkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                           green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }

    static let siloquyPaper = adaptive(0xF9F6EF, 0x211F1C)
    static let siloquyInk = adaptive(0x23221F, 0xF9F6EF)
    /// Maintain legible captions on the warm paper background in either appearance.
    static let siloquySecondaryInk = adaptive(0x5C5954, 0xCCC9C2, boostContrast: true)
    static let siloquyAccent = adaptive(0xE94D22, 0xFF7448)
}

struct SetupWordmark: View {
    var body: some View {
        HStack(spacing: 9) {
            Image("SiloquyWaveform")
                .renderingMode(.template)
                .resizable()
                .frame(width: 32, height: 32)
                .foregroundStyle(Color.siloquyAccent)
                .accessibilityHidden(true)
            Text("Siloquy").font(.system(size: 21, weight: .bold, design: .rounded)).tracking(-0.7)
            #if LOCAL_BUILD
            Text("DEV").font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(1)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.siloquyInk.opacity(0.32)))
            #endif
        }
        .foregroundStyle(Color.siloquyInk)
        .frame(height: 30)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// A single envelope drawn as offset curves. Two loops drift in opposite
/// directions behind a keycap. No image assets or animation timer needed.
struct SetupKeyArt: View {
    let shortcut: Shortcut?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let unit = min(w / 420, h / 350)
            ZStack {
                Canvas { context, size in
                    context.scaleBy(x: size.width / 420, y: size.height / 350)
                    for index in 0...34 {
                        let t = CGFloat(index) / 34
                        var curve = Path()
                        curve.move(to: CGPoint(x: -24, y: 194 + 35 * t))
                        curve.addCurve(to: CGPoint(x: 187 + 42*t, y: 123 + 105*t),
                            control1: CGPoint(x: 95, y: 191 - 51*t),
                            control2: CGPoint(x: 73 + 51*t, y: -141 + 554*t))
                        curve.addCurve(to: CGPoint(x: 462, y: 130 + 58*t),
                            control1: CGPoint(x: 290 + 40*t, y: 369 - 419*t),
                            control2: CGPoint(x: 333 + 24*t, y: 391 - 245*t))
                        context.stroke(curve, with: .color(.siloquyAccent.opacity(0.86)), lineWidth: 1.36)
                    }
                }
                .mask(LinearGradient(stops: [
                    .init(color: .clear, location: 0), .init(color: .black, location: 0.13),
                    .init(color: .black, location: 0.88), .init(color: .clear, location: 1)
                ], startPoint: .leading, endPoint: .trailing))

                ZStack {
                    RoundedRectangle(cornerRadius: 30 * unit)
                        .fill(Color(red: 0.69, green: 0.20, blue: 0.06))
                        .offset(y: 13 * unit)
                        .shadow(color: .black.opacity(0.24), radius: 16 * unit, y: 14 * unit)
                    RoundedRectangle(cornerRadius: 30 * unit)
                        .fill(LinearGradient(colors: [Color(red: 1, green: 0.49, blue: 0.25),
                                                      Color(red: 0.94, green: 0.26, blue: 0.09)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .overlay(RoundedRectangle(cornerRadius: 30 * unit).stroke(.white.opacity(0.36), lineWidth: unit * 2))
                        .overlay {
                            Image(systemName: keySymbol)
                                .font(.system(size: 74 * unit, weight: .medium))
                                .foregroundStyle(Color(white: 0.99))
                                .shadow(color: .black.opacity(0.13), radius: 1, y: -2 * unit)
                        }
                        .offset(y: hovered && !reduceMotion ? 8 * unit : 0)
                }
                .frame(width: 148 * unit, height: 140 * unit)
                .rotationEffect(.degrees(-12))
                .animation(.spring(duration: 0.28), value: hovered)
                .onHover { hovered = $0 }
            }
        }
        .accessibilityHidden(true)
    }

    private var keySymbol: String {
        guard let shortcut, shortcut.isSingleModifierOnly else { return "mic.fill" }
        switch shortcut.modifierFlags {
        case .option: return "option"
        case .command: return "command"
        case .control: return "control"
        case .shift: return "shift"
        case .function: return "globe"
        default: return "mic.fill"
        }
    }
}

struct SetupAction: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .padding(.horizontal, 22).frame(height: 48)
            .background(Color.siloquyInk, in: Capsule())
            .foregroundStyle(Color.siloquyPaper)
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .contentShape(Capsule())
    }
}
