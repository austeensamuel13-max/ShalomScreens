import SwiftUI

// Drawing text effects and text animations.
//
// A live slide carries the moment it went live (`ShownSlide.start`); the
// screens put it in the environment as `buildStart` and each text element
// plays its build from then, so every screen agrees. The video outputs draw
// frames with `ImageRenderer`, which can't run a timeline: they set
// `buildNow` to the frame's time instead and draw again while words move.
// Thumbnails and the editor have no start and show the finished slide.

private struct BuildStartKey: EnvironmentKey { static let defaultValue: Date? = nil }
private struct BuildNowKey: EnvironmentKey { static let defaultValue: Date? = nil }
private struct BuildClicksKey: EnvironmentKey { static let defaultValue: [Date] = [] }
private struct BuildEndKey: EnvironmentKey { static let defaultValue: Date? = nil }

extension EnvironmentValues {
    /// When the words on this layer went live; nil draws them finished and still.
    var buildStart: Date? {
        get { self[BuildStartKey.self] }
        set { self[BuildStartKey.self] = newValue }
    }
    /// Each Next press on this slide so far, for On Each Next builds.
    var buildClicks: [Date] {
        get { self[BuildClicksKey.self] }
        set { self[BuildClicksKey.self] = newValue }
    }
    /// When the slide left the screen, for build out; nil while it's up.
    var buildEnd: Date? {
        get { self[BuildEndKey.self] }
        set { self[BuildEndKey.self] = newValue }
    }
    /// A fixed time to draw at (video output frames); nil follows the clock.
    var buildNow: Date? {
        get { self[BuildNowKey.self] }
        set { self[BuildNowKey.self] = newValue }
    }
}

/// The custom attributes the renderer reads: which word and paragraph a run is, and its highlight.
@available(macOS 15.0, *)
struct WordIndex: TextAttribute { var index: Int }
@available(macOS 15.0, *)
struct ParaIndex: TextAttribute { var index: Int }
@available(macOS 15.0, *)
struct Highlight: TextAttribute { var color: RGBA }

/// Where a build is: seconds since the slide went live, the Next presses since (On Each Next), and seconds
/// since it left (build out). Nil `t` is finished and still.
struct BuildClock: Equatable {
    var t: Double?
    var clicks: [Double]? = nil
    var exit: Double? = nil

    static let still = BuildClock(t: nil)

    func progress(_ a: TextAnimation, rank: Int) -> Double {
        guard let t else { return 1 }
        var p = a.start == .onClick ? a.progress(rank: rank, t: t, clicks: clicks ?? []) : a.progress(rank: rank, t: t)
        if let exit, a.buildOut { p = min(p, 1 - a.outProgress(rank: rank, t: exit)) }
        return p
    }
}

/// Ticks 60 times a second from `start` until `end`, then stops (a build
/// with no continued motion costs nothing once it's done).
struct BuildSchedule: TimelineSchedule {
    var start: Date
    var end: Date?

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var next = max(startDate, start)
        let step = mode == .lowFrequency ? 1.0 : 1.0 / 60
        let end = self.end
        var done = false
        return AnyIterator {
            if done { return nil }
            let d = next
            if let end, d >= end { done = true; return end }
            next = d.addingTimeInterval(step)
            return d
        }
    }
}

extension TextAnimation {
    /// A count of units good enough to know when the build ends (lines wrap, so a few spare).
    func estimatedUnits(_ text: String) -> Int {
        switch unit {
        case .character: return text.count
        case .word: return text.split(whereSeparator: { $0.isWhitespace }).count
        case .line: return text.split(separator: "\n", omittingEmptySubsequences: false).count + 3
        case .all: return 1
        }
    }
}

/// Draws a text layout one unit at a time (glyph mode), or only what sits behind it: the box behind each line and
/// any highlighted words (box mode).
@available(macOS 15.0, *)
struct BuildTextRenderer: TextRenderer {
    enum Mode { case glyphs, boxes(LineBox?) }
    var animation: TextAnimation?
    var clock: BuildClock
    var size: Double
    var mode: Mode

    private struct Piece { var slice: Text.Layout.RunSlice; var unit: Int; var line: Int; var run: Int; var highlight: RGBA? }

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        var pieces: [Piece] = []
        var char = 0
        let byPara = animation?.start == .onClick && animation?.unit == .line
        var runNumber = 0
        for (li, line) in layout.enumerated() {
            for run in line {
                runNumber += 1
                let word = run[WordIndex.self]?.index ?? 0
                let para = run[ParaIndex.self]?.index ?? 0
                let hl = run[Highlight.self]?.color
                for slice in run {
                    let u: Int
                    switch animation?.unit ?? .all {
                    case .character: u = char
                    case .word: u = word
                    case .line: u = byPara ? para : li
                    case .all: u = 0
                    }
                    pieces.append(Piece(slice: slice, unit: u, line: li, run: runNumber, highlight: hl))
                    char += 1
                }
            }
        }
        let units = (pieces.map(\.unit).max() ?? 0) + 1
        func pose(_ unit: Int) -> TextAnimation.Pose {
            guard let a = animation, clock.t != nil else { return TextAnimation.Pose() }
            let rank = a.start == .onClick ? unit : a.rank(unit, of: units)
            return a.pose(progress: clock.progress(a, rank: rank), rank: rank, units: units, t: clock.t ?? 0)
        }

        switch mode {
        case .boxes(let box):
            if let box {
                for (li, line) in layout.enumerated() {
                    let r = line.typographicBounds.rect
                    guard r.width > 1 else { continue }
                    // The box arrives with its line's first unit.
                    let first = pieces.filter { $0.line == li }.map(\.unit).min() ?? 0
                    let p = pose(first)
                    guard p.opacity > 0.001 else { continue }
                    let moves = animation?.unit == .line || animation?.unit == .all
                    let rect = r.insetBy(dx: -box.padding, dy: -box.padding / 2).offsetBy(dx: moves ? p.dx * size : 0, dy: moves ? p.dy * size : 0)
                    var lc = ctx
                    lc.opacity = p.opacity
                    lc.fill(Path(roundedRect: rect, cornerRadius: box.radius), with: .color(box.color.color))
                }
            }
            // Highlighted words: one marker behind each highlighted run (per unit while it builds), arriving with it.
            var marks: [String: (rect: CGRect, color: RGBA, unit: Int)] = [:]
            var order: [String] = []
            for p in pieces {
                guard let hl = p.highlight else { continue }
                let key = clock.t == nil ? "\(p.run)" : "\(p.run)/\(p.unit)"
                let r = p.slice.typographicBounds.rect
                if let m = marks[key] { marks[key]!.rect = m.rect.union(r) } else { marks[key] = (r, hl, p.unit); order.append(key) }
            }
            for key in order {
                guard let m = marks[key] else { continue }
                let ps = pose(m.unit)
                guard ps.opacity > 0.001 else { continue }
                var c = ctx
                c.opacity = ps.opacity
                let r = m.rect.insetBy(dx: -size * 0.08, dy: -size * 0.02)
                c.fill(Path(roundedRect: r.offsetBy(dx: ps.dx * size, dy: ps.dy * size), cornerRadius: size * 0.1), with: .color(m.color.color))
            }
        case .glyphs:
            guard animation != nil, clock.t != nil else {
                for p in pieces { ctx.draw(p.slice) }
                return
            }
            for p in pieces {
                let ps = pose(p.unit)
                guard ps.opacity > 0.001, ps.reveal > 0.001 else { continue }
                var c = ctx
                c.opacity = ps.opacity
                let r = p.slice.typographicBounds.rect
                if ps.reveal < 0.999 {
                    // Wipe on: the unit shows from its left edge.
                    c.clip(to: Path(CGRect(x: r.minX - size, y: r.minY - size, width: size + r.width * ps.reveal, height: r.height + size * 2)))
                }
                c.translateBy(x: ps.dx * size, y: ps.dy * size)
                if abs(ps.scale - 1) > 0.0001 {
                    c.translateBy(x: r.midX, y: r.midY)
                    c.scaleBy(x: ps.scale, y: ps.scale)
                    c.translateBy(x: -r.midX, y: -r.midY)
                }
                if ps.blur > 0.001 { c.addFilter(.blur(radius: ps.blur * size)) }
                c.draw(p.slice)
            }
        }
    }
}

extension View {
    /// Applies the build renderer when there is something for it to do.
    @ViewBuilder func buildRender(_ animation: TextAnimation?, clock: BuildClock, size: Double, mode: BuildMode) -> some View {
        if #available(macOS 15.0, *) {
            switch mode {
            case .glyphs:
                if animation != nil, clock.t != nil {
                    self.textRenderer(BuildTextRenderer(animation: animation, clock: clock, size: size, mode: .glyphs))
                } else { self }
            case .boxes(let b):
                self.textRenderer(BuildTextRenderer(animation: animation, clock: clock, size: size, mode: .boxes(b)))
            }
        } else {
            // macOS 14: the whole block builds as one.
            if let a = animation, clock.t != nil {
                let p = a.pose(progress: clock.progress(a, rank: 0), rank: 0, units: 1, t: clock.t ?? 0)
                self.opacity(p.opacity).offset(x: p.dx * size, y: p.dy * size).scaleEffect(p.scale)
            } else { self }
        }
    }
}

enum BuildMode { case glyphs, boxes(LineBox?) }

extension TextGradient {
    func style(from base: RGBA) -> LinearGradient {
        let a = angle * .pi / 180
        let dx = cos(a) / 2, dy = sin(a) / 2
        return LinearGradient(colors: [base.color, color.color],
                              startPoint: UnitPoint(x: 0.5 - dx, y: 0.5 - dy), endPoint: UnitPoint(x: 0.5 + dx, y: 0.5 + dy))
    }
}
