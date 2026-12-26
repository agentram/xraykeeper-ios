import SwiftUI

/// The colour tokens of XrayKeeper Desk. Text pairs keep a contrast of at least 4.5:1.
struct Tokens {
    let ink, bg, surface, raised, text, secondary, line, lineStrong: Color
    let accent, accentStrong, green, warn, danger, idle: Color

    static let dark = Tokens(
        ink: Color(hex: 0x080C18), bg: Color(hex: 0x0C1222), surface: Color(hex: 0x111A30), raised: Color(hex: 0x17223D),
        text: Color(hex: 0xE9EDF8), secondary: Color(hex: 0x8F99B8), line: Color(hex: 0x1F2B4A), lineStrong: Color(hex: 0x2C3B63),
        accent: Color(hex: 0x4C7DFF), accentStrong: Color(hex: 0x2F5EE8), green: Color(hex: 0x2FD98B),
        warn: Color(hex: 0xFFB020), danger: Color(hex: 0xFF4D6A), idle: Color(hex: 0x5B6688))

    static let light = Tokens(
        ink: Color(hex: 0xE8EDF8), bg: Color(hex: 0xF3F5FB), surface: Color(hex: 0xFFFFFF), raised: Color(hex: 0xEAEFF9),
        text: Color(hex: 0x111A30), secondary: Color(hex: 0x4A5578), line: Color(hex: 0xD5DCEE), lineStrong: Color(hex: 0xB8C3DF),
        accent: Color(hex: 0x2F5EE8), accentStrong: Color(hex: 0x2F5EE8), green: Color(hex: 0x0B7A4B),
        warn: Color(hex: 0x8A5A00), danger: Color(hex: 0xC62845), idle: Color(hex: 0x8A93AD))

    static func of(_ scheme: ColorScheme) -> Tokens { scheme == .dark ? dark : light }
}

/// Theme choice in Settings. Every install starts dark, like Desk, until a person picks another.
enum ThemeChoice: String, CaseIterable, Identifiable {
    case dark, light, system
    var id: String { rawValue }
    static let key = "theme"

    var scheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        case .system: return "Same as phone"
        }
    }
}

/// How a state looks: one colour family per meaning, as in Desk.
enum Look: Equatable {
    case off, busy, on, warn, fail

    func color(_ tokens: Tokens) -> Color {
        switch self {
        case .off: return tokens.idle
        case .busy: return tokens.accent
        case .on: return tokens.green
        case .warn: return tokens.warn
        case .fail: return tokens.danger
        }
    }
}

enum Motion {
    static let fast = 0.15
    static let standard = 0.25
    static let emphasized = 0.4
    static let ease = Animation.timingCurve(0.2, 0, 0, 1, duration: standard)
}

/// The Desk line icons on a 24 point grid, drawn with a 1.8 stroke and round caps.
enum StrokeIcon {
    case power, qr, paste, openLock, phone, pulse, swap, logo

    func path(in rect: CGRect) -> Path {
        var p = Path()
        switch self {
        case .power:
            p.move(to: CGPoint(x: 12, y: 3)); p.addLine(to: CGPoint(x: 12, y: 12))
            // addArc draws a line from the current point, so start a new subpath at the arc.
            p.move(to: CGPoint(x: 12 + 7 * cos(-Double.pi / 4), y: 13 + 7 * sin(-Double.pi / 4)))
            p.addArc(center: CGPoint(x: 12, y: 13), radius: 7, startAngle: .degrees(-45), endAngle: .degrees(225), clockwise: false)
        case .qr:
            for origin in [CGPoint(x: 4, y: 4), CGPoint(x: 14, y: 4), CGPoint(x: 4, y: 14)] {
                p.addRect(CGRect(origin: origin, size: CGSize(width: 6, height: 6)))
            }
            p.addRect(CGRect(x: 14, y: 14, width: 2, height: 2))
            p.addRect(CGRect(x: 18, y: 18, width: 2, height: 2))
            p.move(to: CGPoint(x: 14, y: 18)); p.addLine(to: CGPoint(x: 14, y: 20))
            p.move(to: CGPoint(x: 18, y: 14)); p.addLine(to: CGPoint(x: 20, y: 14))
        case .paste:
            p.addRect(CGRect(x: 9, y: 4, width: 6, height: 3))
            p.addLines([CGPoint(x: 7, y: 5), CGPoint(x: 5, y: 5), CGPoint(x: 5, y: 21), CGPoint(x: 19, y: 21),
                        CGPoint(x: 19, y: 5), CGPoint(x: 17, y: 5)])
            p.move(to: CGPoint(x: 9, y: 12)); p.addLine(to: CGPoint(x: 15, y: 12))
            p.move(to: CGPoint(x: 9, y: 16)); p.addLine(to: CGPoint(x: 13, y: 16))
        case .openLock:
            p.addRoundedRect(in: CGRect(x: 6, y: 11, width: 12, height: 9), cornerSize: CGSize(width: 1.5, height: 1.5))
            p.move(to: CGPoint(x: 8, y: 11)); p.addLine(to: CGPoint(x: 8, y: 7))
            p.addArc(center: CGPoint(x: 12, y: 7), radius: 4, startAngle: .degrees(180), endAngle: .degrees(333), clockwise: false)
        case .phone:
            p.addRoundedRect(in: CGRect(x: 7, y: 3, width: 10, height: 18), cornerSize: CGSize(width: 1.5, height: 1.5))
            p.move(to: CGPoint(x: 11, y: 18)); p.addLine(to: CGPoint(x: 13, y: 18))
        case .pulse:
            p.addLines([CGPoint(x: 3, y: 12), CGPoint(x: 7, y: 12), CGPoint(x: 10, y: 4), CGPoint(x: 14, y: 20),
                        CGPoint(x: 17, y: 12), CGPoint(x: 21, y: 12)])
        case .swap:
            p.move(to: CGPoint(x: 4, y: 8)); p.addLine(to: CGPoint(x: 20, y: 8))
            p.addLines([CGPoint(x: 16, y: 4), CGPoint(x: 20, y: 8), CGPoint(x: 16, y: 12)])
            p.move(to: CGPoint(x: 20, y: 16)); p.addLine(to: CGPoint(x: 4, y: 16))
            p.addLines([CGPoint(x: 8, y: 12), CGPoint(x: 4, y: 16), CGPoint(x: 8, y: 20)])
        case .logo:
            // The mark of XrayKeeper: a scanner frame around a keyhole.
            for corner in 0..<4 {
                let x: CGFloat = corner % 2 == 0 ? 1 : -1, y: CGFloat = corner < 2 ? 1 : -1
                let at = { (dx: CGFloat, dy: CGFloat) in CGPoint(x: 12 - x * (9 - dx), y: 12 - y * (9 - dy)) }
                p.move(to: at(0, 5)); p.addLine(to: at(0, 3))
                p.addQuadCurve(to: at(3, 0), control: at(0, 0)); p.addLine(to: at(5, 0))
            }
            p.addEllipse(in: CGRect(x: 9.7, y: 7.8, width: 4.6, height: 4.6))
            p.move(to: CGPoint(x: 12, y: 12.4)); p.addLine(to: CGPoint(x: 12, y: 16))
        }
        let scale = min(rect.width, rect.height) / 24
        return p.applying(CGAffineTransform(scaleX: scale, y: scale)
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
    }
}

struct IconView: View {
    let icon: StrokeIcon
    var size: CGFloat = 20
    /// Follows the text size, up to 1.6 times, so icons stay beside large labels.
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        let side = size * min(scale, 1.6)
        IconShape(icon: icon)
            .stroke(style: StrokeStyle(lineWidth: 1.8 * side / 24, lineCap: .round, lineJoin: .round))
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}

private struct IconShape: Shape {
    let icon: StrokeIcon
    func path(in rect: CGRect) -> Path { icon.path(in: rect) }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255,
                  blue: Double(hex & 255) / 255)
    }
}

/// Cards 16, controls 12, as in Desk.
struct Card<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        let tokens = Tokens.of(scheme)
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tokens.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(tokens.line, lineWidth: 1))
    }
}

/// Filled cobalt button (white on accent-strong) or the quiet outlined one.
struct WideButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    var filled = true

    func makeBody(configuration: Configuration) -> some View {
        let tokens = Tokens.of(scheme)
        configuration.label
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(filled ? Color.white : tokens.text)
            .background(filled ? tokens.accentStrong : tokens.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(filled ? Color.clear : tokens.lineStrong, lineWidth: 1))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.5)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: Motion.fast), value: configuration.isPressed)
    }
}
