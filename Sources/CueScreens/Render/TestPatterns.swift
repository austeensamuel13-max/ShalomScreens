import SwiftUI

/// Test patterns on a screen, for lining up projectors, checking an LED wall or a confidence
/// monitor: drawn on top of everything that screen shows, on its window and its Blackmagic and NDI
/// outputs alike. Command-1 still takes them down with the screens; Off or Clear all takes them away.
@MainActor
@Observable
final class TestPatterns {
    static let shared = TestPatterns()

    enum Kind: String, CaseIterable, Codable {
        case grid, bars, ramp, white, black, name
        var title: String {
            switch self {
            case .grid: "Alignment grid"; case .bars: "Color bars"; case .ramp: "Gray ramp"
            case .white: "White"; case .black: "Black"; case .name: "Screen name"
            }
        }
    }

    /// Which screens show a pattern.
    var active: [UUID: Kind] = [:]

    func set(_ screen: UUID, _ kind: Kind?) { active[screen] = kind }
    func clear() { active = [:] }
}

struct TestPatternView: View {
    var kind: TestPatterns.Kind
    var screenName: String

    var body: some View {
        let w = canvasSize.width, h = canvasSize.height
        ZStack {
            switch kind {
            case .white: Color.white
            case .black: Color.black
            case .bars:
                HStack(spacing: 0) {
                    ForEach([Color.white, .yellow, .cyan, .green, Color(red: 1, green: 0, blue: 1), .red, .blue], id: \.self) { $0 }
                }
            case .ramp:
                HStack(spacing: 0) { ForEach(0..<11, id: \.self) { i in Color(white: Double(i) / 10) } }
            case .grid, .name:
                Color.black
                Canvas { ctx, size in
                    // A line every 120 points, the middle cross, the 5% safe area and a circle that should look round.
                    var grid = Path()
                    for x in stride(from: 0.0, through: w, by: 120) { grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: h)) }
                    for y in stride(from: 0.0, through: h, by: 120) { grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: w, y: y)) }
                    ctx.stroke(grid, with: .color(.white.opacity(kind == .name ? 0.15 : 0.55)), lineWidth: 2)
                    var cross = Path()
                    cross.move(to: CGPoint(x: w / 2, y: 0)); cross.addLine(to: CGPoint(x: w / 2, y: h))
                    cross.move(to: CGPoint(x: 0, y: h / 2)); cross.addLine(to: CGPoint(x: w, y: h / 2))
                    ctx.stroke(cross, with: .color(.yellow), lineWidth: 4)
                    ctx.stroke(Path(CGRect(x: 0, y: 0, width: w, height: h).insetBy(dx: 3, dy: 3)), with: .color(.red), lineWidth: 6)
                    ctx.stroke(Path(CGRect(x: w * 0.05, y: h * 0.05, width: w * 0.9, height: h * 0.9)), with: .color(.green), style: StrokeStyle(lineWidth: 3, dash: [16, 10]))
                    ctx.stroke(Path(ellipseIn: CGRect(x: w / 2 - h * 0.42, y: h * 0.08, width: h * 0.84, height: h * 0.84)), with: .color(.cyan), lineWidth: 4)
                }
            }
            if kind == .name || kind == .grid {
                VStack(spacing: 10) {
                    Text(screenName).font(.system(size: kind == .name ? 160 : 72, weight: .bold))
                    Text("\(Int(w)) × \(Int(h)) canvas").font(.system(size: 36, weight: .medium)).opacity(0.7)
                }
                .foregroundStyle(.white)
                .padding(30)
                .background(Color.black.opacity(0.6))
            }
        }
        .frame(width: w, height: h)
    }
}
