import Foundation

// Text effects and text animations. Data and maths only: the
// drawing is in Render/TextBuild.swift, so this file compiles on its own for tests.

/// A shadow with its own color, softness and offset.
struct TextShadow: Codable, Hashable {
    var color: RGBA = RGBA(r: 0, g: 0, b: 0, a: 0.65)
    var blur: Double = 10
    var x: Double = 0
    var y: Double = 4

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self); let d = TextShadow()
        color = (try? c.decode(RGBA.self, forKey: .color)) ?? d.color
        blur = (try? c.decode(Double.self, forKey: .blur)) ?? d.blur
        x = (try? c.decode(Double.self, forKey: .x)) ?? d.x
        y = (try? c.decode(Double.self, forKey: .y)) ?? d.y
    }
}

/// A colored halo around the letters.
struct TextGlow: Codable, Hashable {
    var color: RGBA = RGBA(r: 202 / 255, g: 231 / 255, b: 249 / 255, a: 0.9)
    var radius: Double = 18

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self); let d = TextGlow()
        color = (try? c.decode(RGBA.self, forKey: .color)) ?? d.color
        radius = (try? c.decode(Double.self, forKey: .radius)) ?? d.radius
    }
}

/// The text color fading to a second color across the words.
struct TextGradient: Codable, Hashable {
    var color: RGBA = RGBA(r: 202 / 255, g: 231 / 255, b: 249 / 255)
    var angle: Double = 90               // degrees: 90 is top to bottom, 0 left to right

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self); let d = TextGradient()
        color = (try? c.decode(RGBA.self, forKey: .color)) ?? d.color
        angle = (try? c.decode(Double.self, forKey: .angle)) ?? d.angle
    }
}

/// A box behind each line of words, sized to that line.
struct LineBox: Codable, Hashable {
    var color: RGBA = RGBA(r: 0, g: 0, b: 0, a: 0.7)
    var padding: Double = 18             // left and right; top and bottom take half
    var radius: Double = 8

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self); let d = LineBox()
        color = (try? c.decode(RGBA.self, forKey: .color)) ?? d.color
        padding = (try? c.decode(Double.self, forKey: .padding)) ?? d.padding
        radius = (try? c.decode(Double.self, forKey: .radius)) ?? d.radius
    }
}

/// How words build onto the screen when their slide goes live, and how they
/// keep moving after. Played from the moment the slide goes live, on
/// every screen and output alike.
struct TextAnimation: Codable, Hashable {
    enum Unit: String, Codable, CaseIterable {
        case character, word, line, all
        var title: String { switch self { case .character: "By letter"; case .word: "By word"; case .line: "By line"; case .all: "All at once" } }
    }
    enum Effect: String, Codable, CaseIterable {
        case fade, rise, drop, slideLeft, slideRight, zoom, pop, blur, typewriter, maskReveal, zoomBlur
        var title: String {
            switch self {
            case .fade: "Fade"; case .rise: "Rise"; case .drop: "Drop"; case .slideLeft: "Slide left"
            case .slideRight: "Slide right"; case .zoom: "Zoom"; case .pop: "Pop"; case .blur: "Focus"; case .typewriter: "Typewriter"
            case .maskReveal: "Wipe on"; case .zoomBlur: "Zoom and focus"
            }
        }
    }
    enum Order: String, Codable, CaseIterable {
        case forward, reverse, center, random
        var title: String { switch self { case .forward: "First to last"; case .reverse: "Last to first"; case .center: "From the middle"; case .random: "Random" } }
    }
    enum Motion: String, Codable, CaseIterable {
        case none, float, wave, pulse, shimmer, drift, shrink, up, down
        var title: String {
            switch self {
            case .none: "None"; case .float: "Float"; case .wave: "Wave"; case .pulse: "Pulse"; case .shimmer: "Shimmer"
            case .drift: "Grow"; case .shrink: "Shrink"; case .up: "Up"; case .down: "Down"
            }
        }
    }

    /// When it plays: as the slide goes live, or one step each time Next is pressed.
    enum Start: String, Codable, CaseIterable {
        case withSlide, onClick
        var title: String { switch self { case .withSlide: "With the slide"; case .onClick: "Each Next" } }
    }

    var start: Start = .withSlide
    var buildOut = false                 // the same build, backwards, as the slide leaves
    var unit: Unit = .word
    var effect: Effect = .rise
    var order: Order = .forward
    var duration: Double = 0.6           // seconds each unit takes to arrive
    var stagger: Double = 0.06           // seconds between one unit starting and the next
    var delay: Double = 0                // seconds after the slide goes live
    var motion: Motion = .none
    var motionStrength: Double = 1       // 0 to 2
    var motionSpeed: Double = 1          // 0.25 to 3

    init() {}
    init(unit: Unit, effect: Effect, order: Order = .forward, duration: Double = 0.6, stagger: Double = 0.06, motion: Motion = .none) {
        self.unit = unit; self.effect = effect; self.order = order; self.duration = duration; self.stagger = stagger; self.motion = motion
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self); let d = TextAnimation()
        unit = (try? c.decode(Unit.self, forKey: .unit)) ?? d.unit
        effect = (try? c.decode(Effect.self, forKey: .effect)) ?? d.effect
        order = (try? c.decode(Order.self, forKey: .order)) ?? d.order
        duration = (try? c.decode(Double.self, forKey: .duration)) ?? d.duration
        stagger = (try? c.decode(Double.self, forKey: .stagger)) ?? d.stagger
        delay = (try? c.decode(Double.self, forKey: .delay)) ?? d.delay
        motion = (try? c.decode(Motion.self, forKey: .motion)) ?? d.motion
        motionStrength = (try? c.decode(Double.self, forKey: .motionStrength)) ?? d.motionStrength
        motionSpeed = (try? c.decode(Double.self, forKey: .motionSpeed)) ?? d.motionSpeed
        start = (try? c.decode(Start.self, forKey: .start)) ?? d.start
        buildOut = (try? c.decode(Bool.self, forKey: .buildOut)) ?? d.buildOut
    }

    /// Three strengths: Subtle, Standard and Dramatic.
    static let strengths: [(String, Double)] = [("Subtle", 0.5), ("Standard", 1), ("Dramatic", 1.8)]

    /// Ready-made builds, as a menu.
    static let presets: [(String, TextAnimation)] = [
        ("Words rise", TextAnimation(unit: .word, effect: .rise)),
        ("Words fade", TextAnimation(unit: .word, effect: .fade, stagger: 0.08)),
        ("Lines rise", TextAnimation(unit: .line, effect: .rise, duration: 0.7, stagger: 0.25)),
        ("Lines slide in", TextAnimation(unit: .line, effect: .slideLeft, duration: 0.7, stagger: 0.2)),
        ("Letters pop", TextAnimation(unit: .character, effect: .pop, duration: 0.35, stagger: 0.025)),
        ("Typewriter", TextAnimation(unit: .character, effect: .typewriter, duration: 0.01, stagger: 0.045)),
        ("Focus in", TextAnimation(unit: .word, effect: .blur, duration: 0.8, stagger: 0.05)),
        ("Zoom from the middle", TextAnimation(unit: .word, effect: .zoom, order: .center, duration: 0.6, stagger: 0.07)),
        ("Gentle float", TextAnimation(unit: .all, effect: .fade, duration: 0.8, stagger: 0, motion: .float)),
        ("Wave", TextAnimation(unit: .character, effect: .rise, duration: 0.5, stagger: 0.02, motion: .wave)),
        ("Lines rise, then grow", TextAnimation(unit: .line, effect: .rise, duration: 0.7, stagger: 0.25, motion: .drift)),
        ("Wipe on", TextAnimation(unit: .word, effect: .maskReveal, duration: 0.5, stagger: 0.08)),
        ("Zoom and focus", TextAnimation(unit: .word, effect: .zoomBlur, duration: 0.7, stagger: 0.06)),
        ("A line each Next", { var a = TextAnimation(unit: .line, effect: .rise, duration: 0.6, stagger: 0); a.start = .onClick; return a }()),
    ]

    // MARK: Timing

    /// The order a unit arrives in, 0 first, out of `count`.
    func rank(_ index: Int, of count: Int) -> Int {
        guard count > 1 else { return 0 }
        switch order {
        case .forward: return index
        case .reverse: return count - 1 - index
        case .center:
            // Distance from the middle: the middle arrives first, both ends last.
            let mid = Double(count - 1) / 2
            let dist = abs(Double(index) - mid)
            return Int(dist.rounded(.up))
        case .random:
            return Self.shuffled(count)[index]
        }
    }

    /// How many Next presses an On Each Next build takes for `text`: one per letter, word, paragraph, or one.
    func steps(_ text: String) -> Int {
        switch unit {
        case .character: return text.count
        case .word: return text.split(whereSeparator: { $0.isWhitespace }).count
        case .line: return text.split(separator: "\n", omittingEmptySubsequences: true).count
        case .all: return 1
        }
    }

    /// A fixed shuffle for each count, so every screen agrees on "random".
    static func shuffled(_ count: Int) -> [Int] {
        var ranks = Array(0..<count)
        var seed: UInt64 = 0x9E3779B97F4A7C15 &* UInt64(count + 1)
        for i in stride(from: count - 1, to: 0, by: -1) {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let j = Int((seed >> 33) % UInt64(i + 1))
            ranks.swapAt(i, j)
        }
        return ranks
    }

    /// How far the unit at `rank` has arrived on an On Each Next build: each step starts at its own click.
    func progress(rank: Int, t: Double, clicks: [Double]) -> Double {
        guard rank < clicks.count else { return 0 }
        if effect == .typewriter { return t >= clicks[rank] ? 1 : 0 }
        return min(1, max(0, (t - clicks[rank]) / max(0.01, duration)))
    }

    /// How far the unit at `rank` has gone on its way out, `t` seconds after the slide left (build out).
    func outProgress(rank: Int, t: Double) -> Double {
        let start = Double(rank) * max(0, stagger) * 0.5
        return min(1, max(0, (t - start) / max(0.01, duration * 0.7)))
    }

    /// Seconds a build out takes, for keeping the leaving words on screen.
    func outLength(units: Int) -> Double { Double(max(0, units - 1)) * max(0, stagger) * 0.5 + max(0.01, duration * 0.7) }

    /// How far the unit at `rank` has arrived, 0 to 1, `t` seconds after the slide went live.
    func progress(rank: Int, t: Double) -> Double {
        let start = delay + Double(rank) * max(0, stagger)
        if effect == .typewriter { return t >= start ? 1 : 0 }
        let d = max(0.01, duration)
        return min(1, max(0, (t - start) / d))
    }

    /// Seconds until every unit has arrived.
    func buildLength(units: Int) -> Double {
        delay + Double(max(0, units - 1)) * max(0, stagger) + (effect == .typewriter ? 0 : max(0.01, duration))
    }

    /// Still moving at `t`: building, or a continued motion.
    func isMoving(units: Int, t: Double) -> Bool { motion != .none || t < buildLength(units: units) }

    /// Where a unit is drawn, as offsets in font sizes, a scale, an opacity and a blur.
    struct Pose: Equatable {
        var dx = 0.0, dy = 0.0           // in font sizes
        var scale = 1.0
        var opacity = 1.0
        var blur = 0.0                   // in font sizes
        var reveal = 1.0                 // how much of the unit shows, left to right (Wipe on)
    }

    /// The pose of a unit that has arrived `p` of the way (0 to 1), plus the continued motion.
    func pose(progress p: Double, rank: Int, units: Int, t: Double) -> Pose {
        var pose = Pose()
        let e = Self.easeOut(p)
        switch effect {
        case .fade: pose.opacity = e
        case .rise: pose.opacity = e; pose.dy = (1 - e) * 0.55
        case .drop: pose.opacity = e; pose.dy = -(1 - e) * 0.55
        case .slideLeft: pose.opacity = e; pose.dx = (1 - e) * 1.2
        case .slideRight: pose.opacity = e; pose.dx = -(1 - e) * 1.2
        case .zoom: pose.opacity = e; pose.scale = 0.35 + 0.65 * e
        case .pop: pose.opacity = min(1, p * 3); pose.scale = Self.easeOutBack(p)
        case .blur: pose.opacity = e; pose.blur = (1 - e) * 0.25
        case .typewriter: pose.opacity = p > 0 ? 1 : 0
        case .maskReveal: pose.reveal = e
        case .zoomBlur: pose.opacity = e; pose.scale = 1.6 - 0.6 * e; pose.blur = (1 - e) * 0.18
        }
        // Continued motion, eased in as the unit arrives so nothing jumps.
        let k = motionStrength * e
        let w = 2 * Double.pi * motionSpeed
        switch motion {
        case .none: break
        case .float: pose.dy += sin(t * w * 0.25) * 0.06 * k
        case .wave: pose.dy += sin(t * w * 0.5 - Double(rank) * 0.45) * 0.08 * k
        case .pulse: pose.scale *= 1 + sin(t * w * 0.35) * 0.035 * k
        case .shimmer: pose.opacity *= 1 - (0.5 + 0.5 * sin(t * w * 0.6 - Double(rank) * 0.35)) * 0.4 * min(1, k)
        case .drift, .shrink, .up, .down:
            // A slow push over twenty seconds (at speed 1), for Grow, Shrink, Up and Down.
            let along = min(1, max(0, t) / (20 / max(0.1, motionSpeed))) * k
            switch motion {
            case .drift: pose.scale *= 1 + along * 0.06
            case .shrink: pose.scale *= 1 - along * 0.05
            case .up: pose.dy -= along * 0.25
            default: pose.dy += along * 0.25
            }
        }
        return pose
    }

    static func easeOut(_ p: Double) -> Double { 1 - pow(1 - min(1, max(0, p)), 3) }
    static func easeOutBack(_ p: Double) -> Double {
        let x = min(1, max(0, p)), c1 = 1.70158, c3 = c1 + 1
        return 1 + c3 * pow(x - 1, 3) + c1 * pow(x - 1, 2)
    }
}

/// Capitalization choices (All caps stays `TextStyle.uppercase`).
enum Capitalization: String, Codable, CaseIterable {
    case asTyped, title, sentence, lower
    var title: String { switch self { case .asTyped: "As typed"; case .title: "Title Case"; case .sentence: "Sentence case"; case .lower: "lowercase" } }
}

/// Words that run through their box, as a ticker or credits.
struct TextScroll: Codable, Hashable {
    enum Direction: String, Codable, CaseIterable {
        case left, up
        var title: String { switch self { case .left: "Right to left"; case .up: "Bottom to top" } }
    }
    var direction: Direction = .left
    var speed: Double = 120              // points a second
    var gap: Double = 200                // between one pass and the next

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self); let d = TextScroll()
        direction = (try? c.decode(Direction.self, forKey: .direction)) ?? d.direction
        speed = (try? c.decode(Double.self, forKey: .speed)) ?? d.speed
        gap = (try? c.decode(Double.self, forKey: .gap)) ?? d.gap
    }
}

/// A bullet or number before each paragraph.
enum ListStyle: String, Codable, CaseIterable {
    case none, bullet, dash, number, letter
    var title: String { switch self { case .none: "None"; case .bullet: "• Bullets"; case .dash: "– Dashes"; case .number: "1. Numbers"; case .letter: "a. Letters" } }

    func marker(_ i: Int) -> String {
        switch self {
        case .none: ""
        case .bullet: "•  "
        case .dash: "–  "
        case .number: "\(i + 1).  "
        case .letter: "\(Character(UnicodeScalar(97 + i % 26)!)).  "
        }
    }
}
