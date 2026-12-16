import SwiftUI
import AVFoundation
import AppKit

// MARK: - Scaling a 1920 by 1080 canvas into any frame

/// Lays out `content` on the design canvas and scales it to fit, letterboxed.
/// Transparency, drawn as a dark checkerboard: 8 point squares of #090909
/// and #222222, the same size however large the preview.
struct Checkerboard: View {
    static let dark = Color(.sRGB, red: 9 / 255, green: 9 / 255, blue: 9 / 255)
    static let light = Color(.sRGB, red: 34 / 255, green: 34 / 255, blue: 34 / 255)
    var square: CGFloat = 8

    var body: some View {
        // One tile repeated (a path of every square, behind every thumbnail, showed up in each stall sample
        // when a song load redrew the slide grid).
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .tiledImage(Image(decorative: Self.tile(square), scale: 1)))
        }
    }

    private static var tiles: [CGFloat: CGImage] = [:]
    private static func tile(_ square: CGFloat) -> CGImage {
        if let t = tiles[square] { return t }
        let n = Int(square * 2)
        let cx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        cx.setFillColor(CGColor(srgbRed: 9 / 255, green: 9 / 255, blue: 9 / 255, alpha: 1)); cx.fill(CGRect(x: 0, y: 0, width: n, height: n))
        cx.setFillColor(CGColor(srgbRed: 34 / 255, green: 34 / 255, blue: 34 / 255, alpha: 1))
        cx.fill(CGRect(x: Int(square), y: 0, width: Int(square), height: Int(square)))
        cx.fill(CGRect(x: 0, y: Int(square), width: Int(square), height: Int(square)))
        let t = cx.makeImage()!
        tiles[square] = t
        return t
    }
}

struct CanvasFit<Content: View>: View {
    var canvas: CGSize = canvasSize
    var background: Color = .black
    /// Operator previews only: what's transparent shows as a
    /// checkerboard instead of black. Screens and outputs never do.
    var transparent = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width / canvas.width, geo.size.height / canvas.height)
            ZStack {
                if transparent { Checkerboard() } else { background }
                content()
                    .frame(width: canvas.width, height: canvas.height)
                    .clipped()
                    .scaleEffect(s)
                    .frame(width: canvas.width * s, height: canvas.height * s)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

/// Lays out `content` on the design canvas and scales it to cover the frame,
/// centred, cropping what falls outside. The media layer uses this so a
/// background fills a screen of any shape (a 2:1 LED wall) with no bars, while
/// the words stay in `CanvasFit`. On a 16:9 frame it matches `CanvasFit`.
struct CanvasCover<Content: View>: View {
    var canvas: CGSize = canvasSize
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { geo in
            let s = max(geo.size.width / canvas.width, geo.size.height / canvas.height)
            content()
                .frame(width: canvas.width, height: canvas.height)
                .clipped()
                .scaleEffect(s)
                .frame(width: geo.size.width, height: geo.size.height)
        }
        .clipped()
    }
}

// MARK: - Text

extension TextStyle {
    var swiftFont: Font {
        var f = Font.custom(font, size: size).weight(Self.weight(weight))
        if italic { f = f.italic() }
        return f
    }

    static func weight(_ w: Int) -> Font.Weight {
        switch w {
        case ..<150: .ultraLight
        case ..<250: .thin
        case ..<350: .light
        case ..<450: .regular
        case ..<550: .medium
        case ..<650: .semibold
        case ..<750: .bold
        case ..<850: .heavy
        default: .black
        }
    }

    var textAlignment: TextAlignment {
        switch hAlign { case .leading: .leading; case .center: .center; case .trailing: .trailing }
    }

    var frameAlignment: Alignment {
        switch (vAlign, hAlign) {
        case (.top, .leading): .topLeading
        case (.top, .center): .top
        case (.top, .trailing): .topTrailing
        case (.middle, .leading): .leading
        case (.middle, .center): .center
        case (.middle, .trailing): .trailing
        case (.bottom, .leading): .bottomLeading
        case (.bottom, .center): .bottom
        case (.bottom, .trailing): .bottomTrailing
        }
    }
}

struct StyledText: View {
    var text: String
    var style: TextStyle
    /// Words formatted one by one over `text`.
    var spans: [TextSpan]? = nil
    @Environment(\.buildStart) private var buildStart
    @Environment(\.buildNow) private var buildNow
    @Environment(\.buildClicks) private var buildClicks
    @Environment(\.buildEnd) private var buildEnd

    var body: some View {
        if TextTokens.ticks(text) {
            // Live words: a clock or timer, filled once a second, or at the frame's time on video outputs.
            if let now = buildNow {
                built(now: now)
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in built(now: ctx.date) }
            }
        } else {
            built(now: nil)
        }
    }

    /// The runs to draw, live tokens filled and capitals applied.
    private func runs(now: Date?) -> [TextSpan] {
        let fitted = RichText.fit(spans ?? [TextSpan(text: text)], to: text)
        let filled = fitted.map { sp in
            var sp = sp
            if let now, sp.text.contains("{") { sp.text = TextTokens.fill(sp.text, now: now) }
            sp.text = style.cased(sp.text)
            return sp
        }
        return style.list == .none ? filled : listed(filled)
    }

    /// A marker before each paragraph that has words, in the look of the paragraph's first run.
    private func listed(_ rs: [TextSpan]) -> [TextSpan] {
        var out: [TextSpan] = []
        var index = 0
        var atStart = true
        for sp in rs {
            var rest = Substring(sp.text)
            while !rest.isEmpty {
                let cut = rest.firstIndex(of: "\n").map { rest.index(after: $0) } ?? rest.endIndex
                let part = rest[..<cut]
                if atStart, part.contains(where: { !$0.isWhitespace }) {
                    var m = TextSpan(text: style.list.marker(index), look: sp.look); m.underline = nil; m.strike = nil
                    out.append(m); index += 1
                }
                out.append(TextSpan(text: String(part), look: sp.look))
                atStart = part.hasSuffix("\n")
                rest = rest[cut...]
            }
        }
        return out
    }

    @ViewBuilder private func built(now: Date?) -> some View {
        let rs = runs(now: now)
        if let a = style.animation, let start = buildStart {
            if let frame = buildNow {
                layers(rs, clock: clock(a, start: start, at: frame))
            } else {
                TimelineView(BuildSchedule(start: start, end: animationEnd(a, start: start, text: rs.map(\.text).joined()))) { ctx in
                    layers(rs, clock: clock(a, start: start, at: ctx.date))
                }
            }
        } else {
            layers(rs, clock: .still)
        }
    }

    private func clock(_ a: TextAnimation, start: Date, at now: Date) -> BuildClock {
        BuildClock(t: now.timeIntervalSince(start),
                   clicks: a.start == .onClick ? buildClicks.map { $0.timeIntervalSince(start) } : nil,
                   exit: buildEnd.map { now.timeIntervalSince($0) })
    }

    /// When the words stop moving, so the timeline can rest; nil keeps it running (a continued motion).
    private func animationEnd(_ a: TextAnimation, start: Date, text: String) -> Date? {
        if a.motion != .none { return nil }
        if let end = buildEnd { return end.addingTimeInterval(a.outLength(units: a.estimatedUnits(text)) + 0.1) }
        if a.start == .onClick { return (buildClicks.last ?? start).addingTimeInterval(a.duration + 0.1) }
        return start.addingTimeInterval(a.buildLength(units: a.estimatedUnits(text)) + 0.1)
    }

    private func layers(_ rs: [TextSpan], clock: BuildClock) -> some View {
        let anim = style.animation
        let highlights = rs.contains { $0.highlight != nil }
        return ZStack {
            if style.lineBox != nil || highlights {
                base(rs, colored: false).buildRender(anim, clock: clock, size: style.size, mode: .boxes(style.lineBox))
            }
            let sh = style.shadowStyle ?? TextShadow()
            ZStack {
                if style.outline > 0 {
                    // An outline drawn as offset copies behind the text: eight, or sixteen when thick.
                    let n = style.outline > 4 ? 16 : 8
                    ForEach(0..<n, id: \.self) { k in
                        let a = Double(k) * 2 * .pi / Double(n)
                        base(rs, colored: false).foregroundStyle(style.outlineColor.color)
                            .buildRender(anim, clock: clock, size: style.size, mode: .glyphs)
                            .offset(x: cos(a) * style.outline, y: sin(a) * style.outline)
                    }
                }
                base(rs, colored: true).foregroundStyle(fill)
                    .buildRender(anim, clock: clock, size: style.size, mode: .glyphs)
            }
            // The shadow and glow fall from the letters and their outline together.
            .compositingGroup()
            .shadow(color: style.shadow ? sh.color.color : .clear, radius: style.shadow ? sh.blur : 0, x: sh.x, y: sh.y)
            .shadow(color: style.glow?.color.color ?? .clear, radius: (style.glow?.radius ?? 0) / 2)
            .shadow(color: style.glow?.color.color ?? .clear, radius: style.glow?.radius ?? 0)
        }
    }

    private var fill: AnyShapeStyle {
        if let g = style.gradient { return AnyShapeStyle(g.style(from: style.color)) }
        return AnyShapeStyle(style.color.color)
    }

    private func base(_ rs: [TextSpan], colored: Bool) -> some View {
        composed(rs, colored: colored)
            .font(style.swiftFont)
            .tracking(style.tracking)
            .lineSpacing(style.lineSpacing)
            .multilineTextAlignment(style.textAlignment)
            .minimumScaleFactor(style.shrinkToFit ? 0.25 : 1)
    }

    /// The words as one Text: each run with its own look, and each piece numbered by word and paragraph so builds
    /// can move them one at a time. `colored` false leaves run colors out (the outline copies).
    private func composed(_ rs: [TextSpan], colored: Bool) -> Text {
        let plain = rs.allSatisfy { $0.look.isPlain }
        let numbered = style.animation.map { $0.unit == .word || ($0.unit == .line && $0.start == .onClick) } ?? false
        if plain && !numbered { return Text(rs.map(\.text).joined()) }
        var out = Text("")
        var word = 0, para = 0
        var inWord = false
        for sp in rs {
            var current = ""
            func flush() {
                guard !current.isEmpty else { return }
                out = out + piece(current, sp.look, word: max(0, word - 1), para: para, colored: colored)
                current = ""
            }
            for ch in sp.text {
                if ch.isWhitespace {
                    inWord = false
                } else if !inWord {
                    flush()
                    inWord = true
                    word += 1
                }
                current.append(ch)
                if ch == "\n" { flush(); para += 1 }
            }
            flush()
        }
        return out
    }

    private func piece(_ str: String, _ look: RunLook, word: Int, para: Int, colored: Bool) -> Text {
        var t = Text(str)
        if look.bold != nil || look.font != nil || look.scale != nil {
            let base = TextStyle.weight(style.weight)
            let w: Font.Weight = look.bold == true ? (style.weight >= 700 ? .black : .bold) : (look.bold == false ? .regular : base)
            var f = Font.custom(look.font ?? style.font, size: style.size * (look.scale ?? 1)).weight(w)
            if style.italic { f = f.italic() }
            t = t.font(f)
        }
        if look.italic == true { t = t.italic() }
        if look.underline == true { t = t.underline() }
        if look.strike == true { t = t.strikethrough() }
        if colored, let c = look.color { t = t.foregroundColor(c.color) }
        if #available(macOS 15.0, *) {
            t = t.customAttribute(WordIndex(index: word)).customAttribute(ParaIndex(index: para))
            if let h = look.highlight { t = t.customAttribute(Highlight(color: h)) }
        }
        return t
    }
}

// MARK: - Elements

struct ElementView: View {
    var element: SlideElement
    var theme: Theme
    /// Text elements with the theme's box follow the theme's box (so a
    /// lower third look moves lyrics down), otherwise they keep their own.
    var useThemeBox: Bool = true
    /// On a live screen a placed video plays; in thumbnails it is a still.
    var live: Bool = false

    var body: some View {
        let box = (useThemeBox && element.kind == .text && element.box == .safe) ? theme.textBox : element.box
        let style = element.textStyle(theme.text)
        ZStack(alignment: style.frameAlignment) {
            if element.kind != .shape {
                if let fill = element.fill {
                    RoundedRectangle(cornerRadius: element.cornerRadius).fill(fill.color)
                }
                if let src = element.source, !(element.kind == .text && element.sourceFillsText) {
                    FillSourceView(source: src, size: CGSize(width: box.w, height: box.h), live: live)
                        .frame(width: box.w, height: box.h)
                        .clipShape(RoundedRectangle(cornerRadius: element.cornerRadius))
                }
                if let stroke = element.stroke, element.strokeWidth > 0 {
                    RoundedRectangle(cornerRadius: element.cornerRadius).strokeBorder(stroke.color, lineWidth: element.strokeWidth)
                }
            }
            switch element.kind {
            case .text:
                if let src = element.source, element.sourceFillsText {
                    // The letters cut out of a picture, a video or a live source.
                    FillSourceView(source: src, size: CGSize(width: box.w, height: box.h), live: live)
                        .frame(width: box.w, height: box.h)
                        .mask {
                            StyledText(text: element.text, style: style, spans: element.spans)
                                .padding(element.fill == nil ? 0 : 16)
                                .frame(width: box.w, height: box.h, alignment: style.frameAlignment)
                        }
                } else if let sc = style.scroll {
                    ScrollingText(element: element, style: style, scroll: sc, size: CGSize(width: box.w, height: box.h), live: live)
                } else {
                    StyledText(text: element.text, style: style, spans: element.spans)
                        .padding(element.fill == nil ? 0 : 16)
                        .frame(width: box.w, height: box.h, alignment: style.frameAlignment)
                }
            case .image:
                if let path = element.imagePath, let img = ImageCache.shared.image(path) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                }
            case .shape:
                ShapeView(element: element)
                if let src = element.source {
                    // A shape filled with media or a screen: the source, cut to the shape.
                    FillSourceView(source: src, size: CGSize(width: box.w, height: box.h), live: live)
                        .frame(width: box.w, height: box.h)
                        .mask { ShapeMask(element: element) }
                }
            case .media:
                if let m = element.media {
                    PlacedMediaView(media: m, size: CGSize(width: box.w, height: box.h), live: live)
                        .clipShape(RoundedRectangle(cornerRadius: element.cornerRadius))
                }
            }
        }
        .frame(width: box.w, height: box.h)
        .scaleEffect(x: element.flipX ? -1 : 1, y: element.flipY ? -1 : 1)
        .modifier(Feather(amount: element.feather))
        .shadow(color: element.dropShadow?.color.color ?? .clear, radius: element.dropShadow?.blur ?? 0,
                x: element.dropShadow?.x ?? 0, y: element.dropShadow?.y ?? 0)
        .opacity(element.opacity)
        .rotationEffect(.degrees(element.rotation))
        .position(x: box.x + box.w / 2, y: box.y + box.h / 2)
    }
}

/// Words that run through their box: right to left on one line, or bottom to top wrapped to the box.
/// Timed from the clock, so every screen and output agrees; still in thumbnails and the editor.
struct ScrollingText: View {
    var element: SlideElement
    var style: TextStyle
    var scroll: TextScroll
    var size: CGSize
    var live: Bool
    @Environment(\.buildNow) private var frameNow

    var body: some View {
        if live {
            if let now = frameNow { moving(at: now) } else { TimelineView(.animation) { ctx in moving(at: ctx.date) } }
        } else {
            moving(at: nil)
        }
    }

    /// How long one pass of the words is, along the way they move.
    private var length: Double {
        var st = style; st.shrinkToFit = false
        let font = NSFont(name: style.font, size: style.size) ?? NSFont.systemFont(ofSize: style.size, weight: .bold)
        let text = style.cased(element.text) as NSString
        if scroll.direction == .left {
            let one = text.replacingOccurrences(of: "\n", with: "   ") as NSString
            return Double(one.size(withAttributes: [.font: font]).width) + style.tracking * Double(one.length)
        }
        let r = text.boundingRect(with: CGSize(width: size.width, height: 100_000), options: [.usesLineFragmentOrigin],
                                  attributes: [.font: font])
        return Double(r.height) + style.lineSpacing * Double(text.components(separatedBy: "\n").count)
    }

    private func moving(at now: Date?) -> some View {
        var st = style; st.shrinkToFit = false
        let one = scroll.direction == .left ? element.text.replacingOccurrences(of: "\n", with: "   ") : element.text
        let words = StyledText(text: one, style: st, spans: scroll.direction == .left ? nil : element.spans)
        let len = max(1, length), period = len + scroll.gap
        let travelled = now.map { ($0.timeIntervalSinceReferenceDate * scroll.speed).truncatingRemainder(dividingBy: period) } ?? 0
        let span = scroll.direction == .left ? size.width : size.height
        let copies = Int((span / period).rounded(.up)) + 1
        return ZStack(alignment: .topLeading) {
            ForEach(0..<copies, id: \.self) { k in
                let at = Double(k) * period - travelled
                if scroll.direction == .left {
                    words.fixedSize().frame(height: size.height, alignment: .center).offset(x: at)
                } else {
                    words.frame(width: size.width).fixedSize(horizontal: false, vertical: true).offset(y: at)
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
    }
}

/// Feathered edges: a softened mask, only when asked (a mask would clip a glow or shadow at the box).
struct Feather: ViewModifier {
    var amount: Double
    func body(content: Content) -> some View {
        if amount > 0 {
            content.mask { Rectangle().padding(amount).blur(radius: amount / 2) }
        } else {
            content
        }
    }
}

/// A rectangle, ellipse, line or triangle, filled and outlined.
struct ShapeView: View {
    var element: SlideElement

    var body: some View {
        let fill = (element.fill ?? (element.shape == .line ? .clear : RGBA(r: 1, g: 1, b: 1, a: 0.9))).color
        let stroke = (element.stroke ?? .white).color
        let lw = element.shape == .line ? max(2, element.strokeWidth) : element.strokeWidth
        switch element.shape {
        case .rectangle:
            RoundedRectangle(cornerRadius: element.cornerRadius).fill(fill)
                .overlay { if lw > 0 { RoundedRectangle(cornerRadius: element.cornerRadius).strokeBorder(stroke, lineWidth: lw) } }
        case .ellipse:
            Ellipse().fill(fill).overlay { if lw > 0 { Ellipse().strokeBorder(stroke, lineWidth: lw) } }
        case .triangle:
            TriangleShape().fill(fill).overlay { if lw > 0 { TriangleShape().stroke(stroke, style: StrokeStyle(lineWidth: lw, lineJoin: .round)) } }
        case .line:
            LineShape().stroke(stroke, style: StrokeStyle(lineWidth: lw, lineCap: .round))
        }
    }
}

/// A shape's outline as a mask, for a source cut to it.
struct ShapeMask: View {
    var element: SlideElement
    var body: some View {
        switch element.shape {
        case .rectangle: RoundedRectangle(cornerRadius: element.cornerRadius)
        case .ellipse: Ellipse()
        case .triangle: TriangleShape()
        case .line: Rectangle()
        }
    }
}

struct TriangleShape: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.closeSubpath() }
    }
}

/// A line across the middle of its box (rotate the box to angle it).
struct LineShape: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in p.move(to: CGPoint(x: r.minX, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY)) }
    }
}

/// One slide on the canvas, with its theme's background.
struct SlideCanvas: View {
    var slide: Slide
    var theme: Theme
    var drawThemeBackground = true
    var live = false
    /// For thumbnails and the editor: the media this slide fires, drawn
    /// under its words the way it will look live.
    var showsSlideMedia = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if showsSlideMedia, let m = slide.media, m.kind != .audio {
                SlideMediaStill(media: m)
            } else if drawThemeBackground {
                if theme.background.a > 0 { theme.background.color }
                if let m = theme.media { MediaLayerView(media: m, usesLivePlayer: false) }
            }
            if let bg = slide.background { bg.color }    // this slide's own color
            ForEach(slide.elements) { e in ElementView(element: e, theme: theme, live: live) }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
    }
}

/// The media a slide fires, as a still, filling the canvas.
struct SlideMediaStill: View {
    var media: MediaRef
    var body: some View {
        switch media.kind {
        case .image, .video:
            if let img = AdjustedImages.shared.image(media, size: canvasSize, scale: 0.25) {
                Image(nsImage: img).resizable().frame(width: canvasSize.width, height: canvasSize.height)
            } else { Color.black }
        case .color: (RGBA(hex: media.path) ?? .black).color
        case .camera, .ndi, .window:
            ZStack {
                Color(white: 0.12)
                Label(media.name, systemImage: media.kind == .camera ? "video.fill" : media.kind == .window ? "macwindow" : "dot.radiowaves.left.and.right")
                    .font(.system(size: 90, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
            }
        case .audio: EmptyView()
        }
    }
}

/// A picture or video placed on a slide, in its box.
struct PlacedMediaView: View {
    var media: MediaRef
    var size: CGSize
    var live: Bool

    var body: some View {
        switch media.kind {
        case .video where live:
            PlacedVideo(media: media, size: size).frame(width: size.width, height: size.height)
        case .image, .video:
            if let img = AdjustedImages.shared.image(media, size: size, scale: 1.5) {
                Image(nsImage: img).resizable().frame(width: size.width, height: size.height)
            }
        case .color:
            (RGBA(hex: media.path) ?? .black).color
        default:
            EmptyView()
        }
    }
}

/// Plays a placed video while it is on screen.
struct PlacedVideo: NSViewRepresentable {
    var media: MediaRef
    var size: CGSize

    final class Coordinator { var held: MediaRef? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PlayerNSView {
        let v = PlayerNSView()
        v.playerLayer.videoGravity = .resize            // the composition has already fitted it
        v.playerLayer.player = ElementPlayers.shared.retain(media, size: size).player
        context.coordinator.held = media
        return v
    }

    func updateNSView(_ v: PlayerNSView, context: Context) {
        guard context.coordinator.held != media else { return }
        if let old = context.coordinator.held { ElementPlayers.shared.release(old) }
        v.playerLayer.player = ElementPlayers.shared.retain(media, size: size).player
        context.coordinator.held = media
    }

    static func dismantleNSView(_ v: PlayerNSView, coordinator: Coordinator) {
        v.playerLayer.player = nil
        if let m = coordinator.held { MainActor.assumeIsolated { ElementPlayers.shared.release(m) } }
    }
}

// MARK: - Media

final class ImageCache {
    static let shared = ImageCache()
    private var cache: [String: NSImage] = [:]
    private let lock = NSLock()
    func image(_ path: String) -> NSImage? {
        lock.lock(); defer { lock.unlock() }
        if let i = cache[path] { return i }
        guard let i = NSImage(contentsOfFile: path) else { return nil }
        cache[path] = i
        return i
    }
}

final class PlayerNSView: NSView {
    let playerLayer = AVPlayerLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.addSublayer(playerLayer)
        playerLayer.videoGravity = .resizeAspectFill
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

struct PlayerView: NSViewRepresentable {
    var player: AVPlayer
    func makeNSView(context: Context) -> PlayerNSView {
        let v = PlayerNSView()
        v.playerLayer.player = player
        return v
    }
    func updateNSView(_ v: PlayerNSView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }
}

/// Looping players for theme backgrounds, thumbnails and canvases, separate from the live media layer. Each is
/// counted while a view shows it (`LoopVideo`) and paused and let go a few seconds after the last one goes, so a
/// background shown once doesn't keep decoding for the rest of the service.
@MainActor
final class LoopPlayers {
    static let shared = LoopPlayers()
    private var players: [String: AVQueuePlayer] = [:]
    private var loopers: [String: AVPlayerLooper] = [:]
    private var counts: [String: Int] = [:]

    func player(_ path: String) -> AVPlayer {
        if let p = players[path] { return p }
        let q = AVQueuePlayer()
        q.isMuted = true
        loopers[path] = AVPlayerLooper(player: q, templateItem: AVPlayerItem(url: SoftLoop.shared.playableURL(path)))
        players[path] = q
        q.play()
        return q
    }

    func retain(_ path: String) -> AVPlayer {
        counts[path, default: 0] += 1
        let p = player(path)
        if p.rate == 0 { p.play() }
        return p
    }

    func release(_ path: String) {
        counts[path, default: 1] -= 1
        guard counts[path, default: 0] <= 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.counts[path, default: 0] <= 0, let p = self.players[path] else { return }
                p.pause()
                p.removeAllItems()
                self.players[path] = nil
                self.loopers[path] = nil
                self.counts[path] = nil
            }
        }
    }

    /// How many are loaded, for tests.
    var loaded: Int { players.count }
}

/// A looping video counted while it shows (theme backgrounds, thumbnails, canvases).
struct LoopVideo: NSViewRepresentable {
    var path: String
    final class Coordinator { var path: String? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> PlayerNSView {
        let v = PlayerNSView()
        v.playerLayer.player = LoopPlayers.shared.retain(path)
        context.coordinator.path = path
        return v
    }
    func updateNSView(_ v: PlayerNSView, context: Context) {
        guard context.coordinator.path != path else { return }
        if let old = context.coordinator.path { LoopPlayers.shared.release(old) }
        v.playerLayer.player = LoopPlayers.shared.retain(path)
        context.coordinator.path = path
    }
    static func dismantleNSView(_ v: PlayerNSView, coordinator: Coordinator) {
        v.playerLayer.player = nil
        if let p = coordinator.path { MainActor.assumeIsolated { LoopPlayers.shared.release(p) } }
    }
}

struct MediaLayerView: View {
    var media: MediaRef
    var usesLivePlayer = true

    var body: some View {
        switch media.kind {
        case .image:
            if media.adjust?.changesPicture == true, let img = AdjustedImages.shared.image(media, size: canvasSize, scale: 1.5) {
                Image(nsImage: img).resizable().frame(width: canvasSize.width, height: canvasSize.height)
            } else if let img = ImageCache.shared.image(media.path) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: canvasSize.width, height: canvasSize.height).clipped()
            }
        case .video:
            // The media deck's player for this video (the outgoing one keeps
            // its own during a transition); theme backgrounds and the logo loop.
            Group {
                if usesLivePlayer, let slot = MediaDeck.shared.slotIfShowing(media) {
                    PlayerView(player: slot.player)
                } else {
                    LoopVideo(path: media.path)
                }
            }
            .frame(width: canvasSize.width, height: canvasSize.height)
        case .color:
            (RGBA(hex: media.path) ?? .black).color
        case .camera:
            CameraLayerView().frame(width: canvasSize.width, height: canvasSize.height)
        case .ndi:
            NDILayerView().frame(width: canvasSize.width, height: canvasSize.height)
        case .window:
            WindowLayerView().frame(width: canvasSize.width, height: canvasSize.height)
        case .audio:
            EmptyView()
        }
    }
}

/// A still for thumbnails: the first frame of a video, or the image itself.
@MainActor
final class Thumbnails {
    static let shared = Thumbnails()
    private var cache: [String: NSImage] = [:]
    func image(for m: MediaRef) -> NSImage? {
        if let i = cache[m.path] { return i }
        var out: NSImage?
        switch m.kind {
        case .image: out = ImageCache.shared.image(m.path)
        case .video:
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: m.url))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 480, height: 270)
            if let cg = try? gen.copyCGImage(at: CMTime(seconds: 1, preferredTimescale: 600), actualTime: nil) {
                out = NSImage(cgImage: cg, size: .zero)
            }
        default: break
        }
        if let out { cache[m.path] = out }
        return out
    }
}
