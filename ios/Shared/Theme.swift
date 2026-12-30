import SwiftUI
import UIKit

/// Dropferry's own look: a fjord by day, or by night in Dark Mode. Orange is only ever a fill (the main
/// button, progress, the boat's stripe), because orange text would be too pale to read.
enum Theme {
    static let ground = color(0xEEF4F3, 0x08151A)
    static let panel = color(0xFFFFFF, 0x10252C)
    static let line = color(0xD3E0E0, 0x21404A)
    static let ink = color(0x0A2A33, 0xE6F1F1)
    static let quiet = color(0x46646C, 0x9AB6BB)
    static let link = color(0x14596A, 0x86D3DF)
    static let bad = color(0xB3261E, 0xFFB4A8)
    static let orange = color(0xFF7133, 0xFF7D42)
    static let onOrange = color(0x2B1002, 0x2B1002)

    static let skyTop = color(0xB4D6DB, 0x051319)
    static let skyLow = color(0xE9F3F1, 0x12414D)
    static let farHills = color(0x93B9BE, 0x0E333D)
    static let nearHills = color(0x5B8F98, 0x0A262E)
    static let water = color(0x1D6677, 0x0B4452)
    static let waterFront = color(0x144F5E, 0x07323D)

    private static func color(_ day: UInt32, _ night: UInt32) -> Color {
        Color(UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? night : day
            return UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
}

extension Font {
    /// Wide, heavy letters like the name on a ship's side.
    static func sign(_ style: TextStyle) -> Font { .system(style, weight: .heavy).width(.expanded) }
}

/// A button that is one solid block of colour.
struct BlockButtonStyle: ButtonStyle {
    enum Kind { case main, plain }
    var kind = Kind.main
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(kind == .main ? Theme.onOrange : Theme.ink)
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(kind == .main ? Theme.orange : Theme.panel, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A titled group of rows.
struct Panel<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title).font(.sign(.headline)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader) }
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
        }
    }
}

struct RowLine: View {
    var body: some View { Theme.line.frame(height: 1).padding(.leading, 16) }
}

/// The fjord with the ferry on it. `position` runs from this device (0, left) to the other shore (1, right),
/// so the boat is the progress bar.
struct FerryScene: View {
    var position: Double
    var moving: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let waterShare = 0.36

    var body: some View {
        GeometryReader { space in
            let waterline = space.size.height * (1 - Self.waterShare)
            let boat = CGSize(width: 104, height: 50)
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Theme.skyTop, Theme.skyLow], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .top)
                Hills(points: [0.55, 0.9, 0.62, 0.78, 0.35, 0.5, 0.3, 0.72, 0.95, 0.7]).fill(Theme.farHills)
                    .frame(height: 74).offset(y: waterline - 70)
                Hills(points: [0.95, 0.6, 0.7, 0.3, 0.12, 0.06, 0.1, 0.3, 0.55, 0.85]).fill(Theme.nearHills)
                    .frame(height: 58).offset(y: waterline - 54)
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving || reduceMotion)) { clock in
                    let time = clock.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 600)
                    ZStack(alignment: .topLeading) {
                        Waves(phase: time * 1.1, height: 3).fill(Theme.water)
                            .frame(height: space.size.height - waterline).offset(y: waterline)
                        Ferry()
                            .frame(width: boat.width, height: boat.height)
                            .rotationEffect(.degrees(moving && !reduceMotion ? sin(time * 1.7) * 1.2 : 0))
                            .offset(x: 14 + (space.size.width - boat.width - 28) * min(max(position, 0), 1),
                                    y: waterline - boat.height + 12)
                            .animation(.smooth(duration: 0.8), value: position)
                        Waves(phase: 2 - time * 1.6, height: 4).fill(Theme.waterFront)
                            .frame(height: space.size.height - waterline - 9).offset(y: waterline + 9)
                    }
                }
            }
            .frame(width: space.size.width, height: space.size.height, alignment: .topLeading)
        }
        .accessibilityHidden(true)
    }
}

private struct Hills: Shape {
    let points: [Double]
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            for (index, height) in points.enumerated() {
                path.addLine(to: CGPoint(x: rect.minX + rect.width * Double(index) / Double(points.count - 1),
                                         y: rect.maxY - rect.height * height))
            }
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

private struct Waves: Shape {
    let phase: Double
    let height: Double
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            for x in stride(from: rect.minX, through: rect.maxX + 6, by: 6) {
                path.addLine(to: CGPoint(x: x, y: rect.minY + height * sin(Double(x) / 21 + phase)))
            }
            path.addLine(to: CGPoint(x: rect.maxX + 6, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

/// A Norwegian car ferry: the same at both ends, so it never has to turn round.
private struct Ferry: View {
    var body: some View {
        Canvas { context, size in
            func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: Color, corner: Double = 1.5) {
                let rect = CGRect(x: x * size.width, y: y * size.height, width: w * size.width, height: h * size.height)
                context.fill(Path(roundedRect: rect, cornerRadius: corner), with: .color(color))
            }
            let white = Color(red: 0.98, green: 0.99, blue: 0.99), glass = Color(red: 0.05, green: 0.2, blue: 0.25)
            box(0.56, 0.02, 0.07, 0.2, Theme.orange)
            box(0.38, 0.08, 0.16, 0.16, white)
            box(0.40, 0.12, 0.12, 0.06, glass)
            box(0.20, 0.22, 0.60, 0.22, white)
            for window in 0..<8 { box(0.235 + Double(window) * 0.068, 0.29, 0.042, 0.08, glass) }
            box(0.10, 0.42, 0.80, 0.16, white)
            var hull = Path()
            hull.move(to: CGPoint(x: 0, y: 0.52 * size.height))
            hull.addLine(to: CGPoint(x: size.width, y: 0.52 * size.height))
            hull.addLine(to: CGPoint(x: 0.90 * size.width, y: size.height))
            hull.addLine(to: CGPoint(x: 0.10 * size.width, y: size.height))
            hull.closeSubpath()
            context.fill(hull, with: .color(white))
            var stripe = Path()  // follows the slope of the hull
            stripe.addLines([(0.017, 0.60), (0.983, 0.60), (0.962, 0.70), (0.038, 0.70)]
                .map { CGPoint(x: $0.0 * size.width, y: $0.1 * size.height) })
            stripe.closeSubpath()
            context.fill(stripe, with: .color(Theme.orange))
        }
    }
}
