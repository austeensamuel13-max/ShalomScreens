import Foundation

/// A lower third, designed on its own, with its own editor so it can look exactly as
/// wanted. A look's screen (usually the stream) that picks one shows the live words in it instead of
/// as slides: a bar, an accent, a logo, a first line and a second line, each styled on its own, coming in and going
/// out with its own motion.
struct LowerThird: Codable, Hashable, Identifiable {
    enum Position: String, Codable, CaseIterable {
        case left, center, right
        var title: String { switch self { case .left: "Left"; case .center: "Middle"; case .right: "Right" } }
    }
    enum Motion: String, Codable, CaseIterable {
        case slide, wipe, rise, fade, cut
        var title: String { switch self { case .slide: "Slide in"; case .wipe: "Wipe on"; case .rise: "Rise"; case .fade: "Fade"; case .cut: "Cut" } }
    }
    enum AccentSide: String, Codable, CaseIterable {
        case left, top, bottom
        var title: String { switch self { case .left: "Left edge"; case .top: "Top edge"; case .bottom: "Bottom edge" } }
    }
    /// Which words go on the second line.
    enum Split: String, Codable, CaseIterable {
        case firstLine, none
        var title: String { switch self { case .firstLine: "First line big, the rest below"; case .none: "Every line the same" } }
    }

    var id = UUID()
    var name: String
    // Layout, on the 1920 by 1080 canvas
    var position: Position = .left
    var width: Double = 1180
    var height: Double = 180
    var margin: Double = 96               // from the side and the bottom
    var bottom: Double = 90
    var padding: Double = 40
    var growsWithText = true              // the bar fits the words (up to `width`) instead of a fixed width
    // The bar
    var bar: RGBA = RGBA(r: 9 / 255, g: 14 / 255, b: 20 / 255, a: 0.88)
    var barGradient: RGBA? = nil          // the bar fades to this across
    var corner: Double = 8
    var accent: RGBA? = RGBA(r: 202 / 255, g: 231 / 255, b: 249 / 255)
    var accentSide: AccentSide = .left
    var accentSize: Double = 10
    var logoPath: String? = nil           // a picture at the bar's leading end
    // The words
    var split: Split = .firstLine
    var line1: TextStyle = LowerThird.defaultLine1
    var line2: TextStyle = LowerThird.defaultLine2
    var lineGap: Double = 6
    // Motion
    var motion: Motion = .slide
    var duration: Double = 0.55
    var textBuild: TextAnimation? = TextAnimation(unit: .word, effect: .rise, duration: 0.45, stagger: 0.04)
    var textDelay: Double = 0.2           // the words start after the bar has started

    static var defaultLine1: TextStyle {
        var t = TextStyle(); t.size = 54; t.weight = 800; t.hAlign = .leading; t.vAlign = .middle; t.shadow = false; t.shrinkToFit = true; t.lineSpacing = 2
        return t
    }
    static var defaultLine2: TextStyle {
        var t = TextStyle(); t.size = 34; t.weight = 500; t.hAlign = .leading; t.vAlign = .middle; t.shadow = false; t.shrinkToFit = true; t.lineSpacing = 2
        t.color = RGBA(r: 202 / 255, g: 231 / 255, b: 249 / 255)
        return t
    }

    init(name: String) { self.name = name }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LowerThird(name: "Lower third")
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? d.name
        position = (try? c.decode(Position.self, forKey: .position)) ?? d.position
        width = (try? c.decode(Double.self, forKey: .width)) ?? d.width
        height = (try? c.decode(Double.self, forKey: .height)) ?? d.height
        margin = (try? c.decode(Double.self, forKey: .margin)) ?? d.margin
        bottom = (try? c.decode(Double.self, forKey: .bottom)) ?? d.bottom
        padding = (try? c.decode(Double.self, forKey: .padding)) ?? d.padding
        growsWithText = (try? c.decode(Bool.self, forKey: .growsWithText)) ?? d.growsWithText
        bar = (try? c.decode(RGBA.self, forKey: .bar)) ?? d.bar
        barGradient = try? c.decode(RGBA.self, forKey: .barGradient)
        corner = (try? c.decode(Double.self, forKey: .corner)) ?? d.corner
        accent = c.contains(.accent) ? (try? c.decode(RGBA.self, forKey: .accent)) : d.accent
        accentSide = (try? c.decode(AccentSide.self, forKey: .accentSide)) ?? d.accentSide
        accentSize = (try? c.decode(Double.self, forKey: .accentSize)) ?? d.accentSize
        logoPath = try? c.decode(String.self, forKey: .logoPath)
        split = (try? c.decode(Split.self, forKey: .split)) ?? d.split
        line1 = (try? c.decode(TextStyle.self, forKey: .line1)) ?? d.line1
        line2 = (try? c.decode(TextStyle.self, forKey: .line2)) ?? d.line2
        lineGap = (try? c.decode(Double.self, forKey: .lineGap)) ?? d.lineGap
        motion = (try? c.decode(Motion.self, forKey: .motion)) ?? d.motion
        duration = (try? c.decode(Double.self, forKey: .duration)) ?? d.duration
        textBuild = c.contains(.textBuild) ? (try? c.decode(TextAnimation.self, forKey: .textBuild)) : d.textBuild
        textDelay = (try? c.decode(Double.self, forKey: .textDelay)) ?? d.textDelay
    }

    /// The words split into the two lines.
    func lines(_ words: String) -> (String, String) {
        let all = words.split(separator: "\n", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }
        guard split == .firstLine, all.count > 1 else { return (all.joined(separator: "\n"), "") }
        return (all[0], all.dropFirst().joined(separator: "\n"))
    }

    /// Seconds from going live until everything has arrived, and the time it takes to leave.
    var inLength: Double { max(duration, textDelay + (textBuild.map { $0.buildLength(units: 12) } ?? 0)) }
    var outLength: Double { motion == .cut ? 0 : duration * 0.8 }

    /// Ready-made designs.
    static var starters: [LowerThird] {
        var bar = LowerThird(name: "Bar, left")
        var caption = LowerThird(name: "Caption, middle")
        caption.position = .center; caption.width = 1500; caption.height = 150; caption.accent = nil; caption.motion = .rise
        caption.bar = RGBA(r: 0, g: 0, b: 0, a: 0.6); caption.corner = 14; caption.split = .none
        caption.line1.hAlign = .center; caption.line1.size = 46; caption.line1.weight = 700
        caption.textBuild = TextAnimation(unit: .line, effect: .fade, duration: 0.35, stagger: 0.12)
        var name = LowerThird(name: "Name and title")
        name.width = 900; name.height = 170; name.motion = .wipe; name.accentSide = .bottom; name.accentSize = 6
        name.barGradient = RGBA(r: 30 / 255, g: 52 / 255, b: 80 / 255, a: 0.9)
        bar.textBuild = TextAnimation(unit: .word, effect: .rise, duration: 0.45, stagger: 0.04)
        return [bar, caption, name]
    }
}
