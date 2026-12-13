import SwiftUI
import UIKit

/// Rave It Out Season 2 palette, sampled from the official Season 2 banner:
/// hot pink → violet gradient lettering, deep crimson, black and silver.
enum RIO {
    static let pink = Color(hex: 0xFF3DA6)
    static let pinkSoft = Color(hex: 0xFF7CC4)
    static let violet = Color(hex: 0xA42BD6)
    static let purple = Color(hex: 0x6E2AA8)
    static let crimson = Color(hex: 0x900049)
    static let blush = Color(hex: 0xDDB5C9)
    static let silver = Color(hex: 0xD6D3DA)
    static let ink = Color(hex: 0x0B080D)
    static let panel = Color(hex: 0x16111A)
    static let panelRaised = Color(hex: 0x211926)
    static let lane = Color(hex: 0x110D14)
    static let laneSelected = Color(hex: 0x24122B)
    static let hairline = Color.white.opacity(0.08)

    static let logoGradient = LinearGradient(colors: [pinkSoft, pink, violet, purple],
                                             startPoint: .top, endPoint: .bottom)
    static let barGradient = LinearGradient(colors: [pink, violet], startPoint: .leading, endPoint: .trailing)

    enum UI {
        static let pink = UIColor(hex: 0xFF3DA6)
        static let pinkSoft = UIColor(hex: 0xFF7CC4)
        static let violet = UIColor(hex: 0xA42BD6)
        static let purple = UIColor(hex: 0x6E2AA8)
        static let crimson = UIColor(hex: 0x900049)
        static let blush = UIColor(hex: 0xDDB5C9)
        static let ink = UIColor(hex: 0x0B080D)
        static let lane = UIColor(hex: 0x110D14)
        static let laneSelected = UIColor(hex: 0x24122B)
        static let panel = UIColor(hex: 0x16111A)
    }

    /// Track colour choices (index stored in the project).
    static let trackColors: [UIColor] = [
        UIColor(hex: 0xFF3DA6), UIColor(hex: 0xA42BD6), UIColor(hex: 0x3DD6FF),
        UIColor(hex: 0xFFC23D), UIColor(hex: 0x5CFF9D), UIColor(hex: 0xFF5C5C),
    ]
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

/// Logo-style wordmark: heavy italic with the Season 2 gradient.
struct RIOWordmark: View {
    var size: CGFloat = 22
    var body: some View {
        HStack(spacing: 6) {
            Text("RAVE IT OUT")
                .font(.system(size: size, weight: .black, design: .default).italic())
                .foregroundStyle(RIO.logoGradient)
                .shadow(color: RIO.pink.opacity(0.5), radius: 6)
            Text("STUDIO")
                .font(.system(size: size * 0.55, weight: .heavy).italic())
                .tracking(size * 0.18)
                .foregroundStyle(RIO.silver)
        }
    }
}

struct GlassPanel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(RIO.panel.opacity(0.92))
            .overlay(alignment: .bottom) { Rectangle().fill(RIO.hairline).frame(height: 1) }
    }
}

extension View {
    func glassPanel() -> some View { modifier(GlassPanel()) }
}

/// Round pill-style buttons used across the transport and edit bars.
struct RIOButtonStyle: ButtonStyle {
    var prominent = false
    var tint: Color = RIO.pink
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(prominent ? Color.white : RIO.silver)
            .frame(minWidth: 40, minHeight: 40)
            .padding(.horizontal, 4)
            .background {
                if prominent {
                    Circle().fill(LinearGradient(colors: [tint, tint == RIO.pink ? RIO.violet : tint.opacity(0.7)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                        .shadow(color: tint.opacity(0.55), radius: configuration.isPressed ? 2 : 8)
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(configuration.isPressed ? 0.14 : 0.05))
                }
            }
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

enum TimeFormat {
    static func clock(_ seconds: Double, showMillis: Bool = true) -> String {
        let s = max(0, seconds)
        let h = Int(s) / 3600, m = (Int(s) / 60) % 60, sec = Int(s) % 60
        let ms = Int(((s - floor(s)) * 1000).rounded(.down))
        if showMillis {
            return h > 0 ? String(format: "%d:%02d:%02d.%03d", h, m, sec, ms) : String(format: "%02d:%02d.%03d", m, sec, ms)
        }
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}
