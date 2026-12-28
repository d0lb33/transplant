// The scene of the icon (icon.py), drawn by the app: the controller's pad on a hill at sunrise, whose plant grows as someone gets on.
import SwiftUI

/// A path on the icon's canvas of 1024 points, by its numbers.
private struct Drawn: Shape {
    enum Part { case move(Double, Double), curve(Double, Double, Double, Double, Double, Double), quad(Double, Double, Double, Double) }
    var parts: [Part]
    func path(in r: CGRect) -> Path {
        let k = r.width / 1024
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + x * k, y: r.minY + y * k) }
        return Path { p in
            for part in parts {
                switch part {
                case .move(let x, let y): p.move(to: at(x, y))
                case .curve(let a, let b, let c, let d, let x, let y): p.addCurve(to: at(x, y), control1: at(a, b), control2: at(c, d))
                case .quad(let a, let b, let x, let y): p.addQuadCurve(to: at(x, y), control: at(a, b))
                }
            }
            p.closeSubpath()
        }
    }
    static let right = Drawn(parts: [.move(514, 500), .curve(484, 306, 584, 146, 850, 116), .curve(888, 112, 906, 130, 902, 166), .curve(874, 426, 730, 546, 548, 526), .quad(517, 522, 514, 500)])
    static let left = Drawn(parts: [.move(512, 548), .curve(508, 412, 416, 288, 206, 278), .curve(174, 277, 160, 294, 164, 326), .curve(190, 510, 336, 602, 484, 574), .quad(513, 568, 512, 548)])
}

/// The pad and its two leaves. grown: 0 has none, 1 the first, 2 both.
struct Sprout: View {
    var grown: Int
    @Environment(\.accessibilityReduceMotion) private var still
    private let pad = LinearGradient(colors: [Color(red: 0.23, green: 0.21, blue: 0.35), Color(red: 0.11, green: 0.09, blue: 0.19)], startPoint: .top, endPoint: .bottom)
    var body: some View {
        GeometryReader { g in
            let k = g.size.width / 1024
            ZStack {
                ZStack {
                    Path { p in
                        let round = CGSize(width: 50 * k, height: 50 * k)
                        p = Path(roundedRect: CGRect(x: 0, y: 204 * k, width: 608 * k, height: 200 * k), cornerSize: round, style: .continuous)
                            .union(Path(roundedRect: CGRect(x: 204 * k, y: 114 * k, width: 200 * k, height: 494 * k), cornerSize: round, style: .continuous))
                    }
                    .fill(pad).frame(width: 608 * k, height: 608 * k)
                    ForEach([(220.0, 0.0, 0.0), (0, 220, 90), (-220, 0, 180)], id: \.0) { x, y, turn in
                        Image(systemName: "arrowtriangle.right.fill").font(.system(size: 62 * k)).foregroundStyle(Color(red: 0.56, green: 0.52, blue: 0.72)).rotationEffect(.degrees(turn)).offset(x: x * k, y: y * k)
                    }
                }
                .shadow(color: .black.opacity(0.35), radius: 26 * k, y: 16 * k).position(x: 512 * k, y: 640 * k)
                leaf(.left, [Color(red: 0.55, green: 0.92, blue: 0.42), Color(red: 0.09, green: 0.64, blue: 0.37)], on: grown > 0, turn: 60, at: UnitPoint(x: 0.5, y: 0.54))
                leaf(.right, [Color(red: 0.78, green: 0.96, blue: 0.38), Color(red: 0.21, green: 0.77, blue: 0.42)], on: grown > 1, turn: -60, at: UnitPoint(x: 0.5, y: 0.5))
            }
        }
        .aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
    }
    private func leaf(_ shape: Drawn, _ colors: [Color], on: Bool, turn: Double, at root: UnitPoint) -> some View {
        shape.fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            .overlay { shape.stroke(.white.opacity(0.45), lineWidth: 1) }
            .shadow(color: .black.opacity(0.25), radius: 8, y: 5)
            .scaleEffect(on ? 1 : 0.01, anchor: root).rotationEffect(.degrees(on || still ? 0 : turn), anchor: root).opacity(on ? 1 : 0)
            .animation(still ? .easeInOut(duration: 0.2) : .spring(duration: 0.9, bounce: 0.35), value: on)
    }
}

struct Sunrise: View {
    var grown: Int
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let night = scheme == .dark
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                LinearGradient(colors: night ? [Color(red: 0.13, green: 0.07, blue: 0.2), Color(red: 0.42, green: 0.15, blue: 0.36)] : [Color(red: 0.94, green: 0.21, blue: 0.44), Color(red: 1, green: 0.63, blue: 0.36)], startPoint: .top, endPoint: .bottom)
                Circle().fill(LinearGradient(colors: night ? [Color(red: 1, green: 0.62, blue: 0.36), Color(red: 0.85, green: 0.23, blue: 0.45)] : [Color(red: 1, green: 0.91, blue: 0.6), Color(red: 1, green: 0.62, blue: 0.35)], startPoint: .top, endPoint: .center))
                    .frame(width: max(w, h * 0.7) * 1.7, height: max(w, h * 0.7) * 1.7).position(x: w / 2, y: h * 0.44 + max(w, h * 0.7) * 0.85 - Double(grown) * h * 0.03)
                    .animation(.easeInOut(duration: 1.2), value: grown)
                Sprout(grown: grown).frame(width: min(w * 0.86, h * 0.62)).position(x: w / 2, y: h * 0.52)
            }
        }
        .clipped().accessibilityHidden(true)
    }
}
