import Foundation
import CoreGraphics

/// How a layer changes from one thing to the next. The
/// media layer and the slide layer each have their own: the show sets the
/// default, a presentation can set its own, and a slide its own again.
struct Transition: Codable, Hashable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case cut, dissolve, dip, push, cover, wipe, zoom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .cut: "Cut"
            case .dissolve: "Dissolve"
            case .dip: "Dip to black"
            case .push: "Push"
            case .cover: "Slide over"
            case .wipe: "Wipe"
            case .zoom: "Zoom"
            }
        }
        var hasDirection: Bool { self == .push || self == .cover || self == .wipe }
    }

    /// The way the new picture travels: `left` comes in from the right and moves left.
    enum Direction: String, Codable, CaseIterable, Identifiable {
        case left, right, up, down
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        /// The unit vector it moves along, in canvas coordinates (y down).
        var vector: CGVector {
            switch self {
            case .left: CGVector(dx: -1, dy: 0)
            case .right: CGVector(dx: 1, dy: 0)
            case .up: CGVector(dx: 0, dy: -1)
            case .down: CGVector(dx: 0, dy: 1)
            }
        }
    }

    var kind: Kind = .dissolve
    var duration: Double = 0.5
    var direction: Direction = .left

    init(kind: Kind = .dissolve, duration: Double = 0.5, direction: Direction = .left) {
        self.kind = kind; self.duration = duration; self.direction = direction
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .dissolve
        duration = (try? c.decode(Double.self, forKey: .duration)) ?? 0.5
        direction = (try? c.decode(Direction.self, forKey: .direction)) ?? .left
    }

    static let cut = Transition(kind: .cut, duration: 0)

    /// Seconds it takes; a cut takes none.
    var seconds: Double { kind == .cut ? 0 : max(0, duration) }

    /// "Dissolve 0.5 s", "Push left 0.8 s", "Cut".
    var summary: String {
        if kind == .cut || seconds < 0.01 { return "Cut" }
        let d = String(format: duration.truncatingRemainder(dividingBy: 1) == 0 ? "%.0f s" : "%.1f s", duration)
        return kind.hasDirection ? "\(kind.title) \(direction.rawValue) \(d)" : "\(kind.title) \(d)"
    }

    /// Eased progress, so moves start and land gently.
    static func ease(_ t: Double) -> Double {
        let x = max(0, min(1, t))
        return x * x * (3 - 2 * x)
    }

    /// What one picture looks like part way through a change: how opaque,
    /// how far moved, how large, and how much of it shows. `enter` is how
    /// far this picture has come in (1 once it is fully in); `exit` is how
    /// far the next one has come in over it, with `next`'s transition, or nil
    /// when nothing has replaced it. `opaque` layers (media) leave the old
    /// picture whole underneath while the new one dissolves in, so there is no
    /// dip; see-through layers (text) fade the old one out at the same time.
    struct Look: Equatable {
        var opacity: Double = 1
        var offset: CGVector = .zero        // in units of the canvas size
        var scale: Double = 1
        /// The part that shows, in units of the canvas (0...1), or nil for all of it.
        var reveal: CGRect? = nil
        var visible: Bool { opacity > 0.001 && (reveal.map { $0.width > 0.0005 && $0.height > 0.0005 } ?? true) }
    }

    /// `own` is the transition this picture came in with; `next` the one
    /// replacing it (with `nextIsEmpty` when the layer is being cleared).
    static func look(own: Transition, enter: Double, next: Transition?, exit: Double?, nextIsEmpty: Bool, opaque: Bool) -> Look {
        var l = Look()
        // Coming in.
        let p = own.seconds < 0.01 ? 1 : ease(enter)
        if p < 1 {
            switch own.kind {
            case .cut: break
            case .dissolve: l.opacity = p
            case .dip: l.opacity = max(0, 2 * p - 1)
            case .push, .cover:
                let v = own.direction.vector
                l.offset = CGVector(dx: -v.dx * (1 - p), dy: -v.dy * (1 - p))
            case .wipe: l.reveal = wipeRect(own.direction, p, entering: true)
            case .zoom:
                l.opacity = p
                l.scale = 1.12 - 0.12 * p
            }
        }
        // Going out, under whatever replaces it.
        if let next, let exit {
            let q = next.seconds < 0.01 ? 1 : ease(exit)
            let keep = opaque && !nextIsEmpty       // the new picture covers it as it comes in
            switch next.kind {
            case .cut: l.opacity = 0
            case .dissolve, .zoom: if !keep { l.opacity *= 1 - q }
            case .dip: l.opacity *= max(0, 1 - 2 * q)
            case .push:
                let v = next.direction.vector
                l.offset = CGVector(dx: l.offset.dx + v.dx * q, dy: l.offset.dy + v.dy * q)
            case .cover:
                if !keep { l.opacity *= 1 - q }
            case .wipe:
                if !keep || q >= 1 {
                    let r = wipeRect(next.direction, q, entering: false)
                    l.reveal = l.reveal.map { $0.intersection(r) } ?? r
                }
            }
            if q >= 1 { l.opacity = 0 }
        }
        return l
    }

    /// The part of the canvas a wipe has uncovered (entering) or not yet
    /// reached (leaving), in units of the canvas.
    static func wipeRect(_ d: Direction, _ p: Double, entering: Bool) -> CGRect {
        let a = entering ? p : 1 - p
        switch (d, entering) {
        case (.left, true), (.right, false): return CGRect(x: 1 - a, y: 0, width: a, height: 1)
        case (.right, true), (.left, false): return CGRect(x: 0, y: 0, width: a, height: 1)
        case (.up, true), (.down, false): return CGRect(x: 0, y: 1 - a, width: 1, height: a)
        case (.down, true), (.up, false): return CGRect(x: 0, y: 0, width: 1, height: a)
        }
    }
}

/// How a picture or video is shown: fitted, zoomed and moved, flipped,
/// colored, blurred, and for video where it starts and stops, how fast, how
/// loud and what happens at the end. Nil on a `MediaRef` means as it is.
struct MediaAdjust: Codable, Hashable {
    enum Scaling: String, Codable, CaseIterable, Identifiable {
        case fill, fit, stretch
        var id: String { rawValue }
        var title: String { switch self { case .fill: "Fill"; case .fit: "Fit"; case .stretch: "Stretch" } }
    }
    enum End: String, Codable, CaseIterable, Identifiable {
        case loop, hold, clear
        var id: String { rawValue }
        var title: String { switch self { case .loop: "Loop"; case .hold: "Hold the last frame"; case .clear: "Clear the media layer" } }
    }

    var scaling: Scaling = .fill
    var zoom: Double = 1                // 1 is the scaled size; 2 is twice as large
    var offsetX: Double = 0             // in canvas points, right is positive
    var offsetY: Double = 0             // down is positive
    var flipH = false
    var flipV = false
    var brightness: Double = 0          // -1...1
    var contrast: Double = 1            // 0...2
    var saturation: Double = 1          // 0...2, 0 is black and white
    var blur: Double = 0                // points
    var inPoint: Double = 0             // seconds
    var outPoint: Double? = nil         // seconds; nil is the end of the file
    var speed: Double = 1
    var volume: Double = 1
    var end: End? = nil                 // nil follows the media's own loop setting

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scaling = (try? c.decode(Scaling.self, forKey: .scaling)) ?? .fill
        zoom = (try? c.decode(Double.self, forKey: .zoom)) ?? 1
        offsetX = (try? c.decode(Double.self, forKey: .offsetX)) ?? 0
        offsetY = (try? c.decode(Double.self, forKey: .offsetY)) ?? 0
        flipH = (try? c.decode(Bool.self, forKey: .flipH)) ?? false
        flipV = (try? c.decode(Bool.self, forKey: .flipV)) ?? false
        brightness = (try? c.decode(Double.self, forKey: .brightness)) ?? 0
        contrast = (try? c.decode(Double.self, forKey: .contrast)) ?? 1
        saturation = (try? c.decode(Double.self, forKey: .saturation)) ?? 1
        blur = (try? c.decode(Double.self, forKey: .blur)) ?? 0
        inPoint = (try? c.decode(Double.self, forKey: .inPoint)) ?? 0
        outPoint = try? c.decode(Double.self, forKey: .outPoint)
        speed = (try? c.decode(Double.self, forKey: .speed)) ?? 1
        volume = (try? c.decode(Double.self, forKey: .volume)) ?? 1
        end = try? c.decode(End.self, forKey: .end)
    }

    /// True when the picture itself is changed (not just timing or sound).
    var changesPicture: Bool {
        scaling != .fill || abs(zoom - 1) > 0.001 || abs(offsetX) > 0.5 || abs(offsetY) > 0.5 || flipH || flipV
            || abs(brightness) > 0.001 || abs(contrast - 1) > 0.001 || abs(saturation - 1) > 0.001 || blur > 0.05
    }

    var isPlain: Bool { !changesPicture && inPoint < 0.01 && outPoint == nil && abs(speed - 1) < 0.001 && abs(volume - 1) < 0.001 && end == nil }
}
