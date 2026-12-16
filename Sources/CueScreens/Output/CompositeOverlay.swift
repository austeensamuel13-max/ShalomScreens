import SwiftUI
import AVFoundation
import AppKit

/// What a screen shows, drawn for `ImageRenderer` so it can go to a video
/// output. It mirrors `ScreenComposite` with three differences:
///   - the live video is left out (the compositor lays the player's frames
///     underneath), so only an image or color on the media layer is drawn;
///   - nothing paints where nothing is showing, so the result can be keyed;
///   - video theme backgrounds and a video logo are drawn as a still frame,
///     because `ImageRenderer` cannot draw an `AVPlayerLayer`.
/// It is drawn on the 1920 by 1080 canvas; the renderer scales it.
struct CompositeOverlay: View {
    var screenID: UUID
    /// False for the video outputs, which draw the media layer themselves so
    /// it can change with its own transition.
    var includeMedia = true
    @State private var live = Live.shared
    @State private var store = Store.shared

    var body: some View {
        let screen = store.show.screens.first { $0.id == screenID }
        if screen?.role == .stage {
            OverlayStage(layoutID: store.stageLayoutID(for: screen))
        } else {
            audience
        }
    }

    private var audience: some View {
        let look = store.liveLook(for: screenID)
        return ZStack(alignment: .topLeading) {
            Color.clear
            if includeMedia, look.layers.contains(.media) {
                if let m = live.media {
                    if m.kind != .video && m.kind != .camera && m.kind != .ndi { OverlayMediaView(media: m) }
                } else if live.logo, let logo = store.show.logo {
                    OverlayMediaView(media: logo)
                }
            }
            if look.layers.contains(.slide), let ps = live.currentSlide, let lt = store.show.lowerThirds.first(where: { $0.id == look.lowerThirdID }),
               !ps.slide.flattened.elements.isEmpty {
                LowerThirdView(design: lt, words: ps.slide.flattened.plainText)
            } else if look.layers.contains(.slide), let ps = live.currentSlide, let p = live.presentation(for: live.slide),
               look.themeID == nil || !ps.slide.flattened.elements.isEmpty {
                OverlaySlideCanvas(slide: look.themeID != nil ? ps.slide.flattened : ps.slide, theme: theme(for: p, look: look), videosBehind: !includeMedia)
            }
            if look.layers.contains(.announcements), let ps = live.playSlide(live.announcement),
               let p = live.presentation(for: live.announcement) {
                OverlaySlideCanvas(slide: ps.slide, theme: store.theme(for: p), videosBehind: !includeMedia)
            }
            if look.layers.contains(.props) {
                ForEach(store.show.props.filter { live.props.contains($0.id) }) { prop in
                    ZStack(alignment: .topLeading) {
                        ForEach(prop.elements) { e in ElementView(element: e, theme: store.defaultTheme, useThemeBox: false, live: true) }
                    }
                    .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
                }
            }
            if look.layers.contains(.messages), let msg = live.message,
               let def = store.show.messages.first(where: { $0.id == msg.id }) {
                ElementView(element: SlideElement(text: msg.text, box: def.box, style: def.style, fill: def.fill),
                            theme: store.defaultTheme, useThemeBox: false)
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        .clipped()
    }

    private func theme(for p: Presentation, look: ScreenLook) -> Theme {
        if look.themeID != nil, let own = store.theme(p.streamThemeID) { return own }
        return store.theme(look.themeID).map { store.withBuild($0, of: p) } ?? store.theme(for: p)
    }
}

/// Everything above the media layer on a presentation screen, as plain
/// values taken on the main actor just before drawing. The video
/// outputs draw this rather than `CompositeOverlay`, because `ImageRenderer`
/// could hand back an older picture of a view that reads `Live` itself:
/// a cleared output showed the words of a slide from minutes before.
struct OverlaySnapshot: Equatable {
    var slide: ShownSlide?
    /// The slide that just left, while its words build out, and when it left.
    var leaving: ShownSlide?
    var leftAt: Date?
    var announcement: ShownSlide?
    var props: [Prop] = []
    var message: SlideElement?
    var defaultTheme: Theme
    /// Theme backgrounds show only when the media layer is empty.
    var themeBackground = true

    /// A test pattern on this screen: drawn over everything.
    var pattern: TestPatterns.Kind? = nil
    var screenName = ""

    /// The live feeds its objects fill with, for the output to hold while it shows them.
    @MainActor var feeds: [MediaRef] {
        FillFeeds.sources([slide, announcement].compactMap { $0 }.flatMap(\.slide.elements) + props.flatMap(\.elements))
    }

    var isEmpty: Bool { slide == nil && announcement == nil && props.isEmpty && message == nil && pattern == nil }

    /// Words that change on their own once a second: a clock or timer token.
    @MainActor var ticks: Bool {
        let texts = [slide, announcement].compactMap { $0 }.flatMap { $0.slide.elements.map(\.text) }
            + props.flatMap { $0.elements.map(\.text) } + [message?.text ?? ""]
        return texts.contains { TextTokens.ticks($0) }
    }

    /// When words on it stop moving: nil when nothing builds, distantFuture for a continued motion.
    var movingUntil: Date? {
        var until: Date? = nil
        if let s = slide, let lt = s.lowerThird, let start = s.start {
            until = start.addingTimeInterval(lt.inLength + 0.05)
        }
        for s in [slide, announcement].compactMap({ $0 }) where s.lowerThird == nil {
            guard let start = s.start else { continue }
            for e in s.slide.elements where e.kind == .text {
                guard let a = e.textStyle(s.theme.text).animation else { continue }
                let shown = e.textStyle(s.theme.text).cased(e.text)
                var end = a.motion != .none ? Date.distantFuture : start.addingTimeInterval(a.buildLength(units: a.estimatedUnits(shown)) + 0.05)
                if a.start == .onClick { end = (s.clicks.last ?? start).addingTimeInterval(a.duration + 0.05) }
                until = max(until ?? end, end)
            }
        }
        if let l = leaving, let at = leftAt { until = max(until ?? .distantPast, at.addingTimeInterval(l.outLength + 0.05)) }
        // Live fills (a camera, NDI, a window, another screen) keep moving.
        let all = [slide, announcement].compactMap { $0 }.flatMap(\.slide.elements) + props.flatMap(\.elements)
        if all.contains(where: { e in
            guard let src = e.source else { return false }
            if case .media(let m) = src { return FillFeeds.isFeed(m) }
            return true
        }) { until = .distantFuture }
        // Scrolling words never stop.
        let scrolls = [slide, announcement].compactMap { $0 }.contains { s in s.slide.elements.contains { $0.textStyle(s.theme.text).scroll != nil } }
            || props.contains { $0.elements.contains { $0.style?.scroll != nil } }
        if scrolls { until = .distantFuture }
        return until
    }

    @MainActor static func take(screenID: UUID) -> OverlaySnapshot {
        let live = Live.shared, store = Store.shared
        let look = store.liveLook(for: screenID)
        var s = OverlaySnapshot(defaultTheme: store.defaultTheme)
        s.pattern = TestPatterns.shared.active[screenID]
        s.screenName = store.show.screens.first { $0.id == screenID }?.name ?? ""
        // What the media layer shows, as ScreenComposite works it out: a screen on a canvas shows the canvas's media.
        let canvas = store.mediaCanvas(forScreen: screenID)
        let shownMedia = canvas.map { live.media(onCanvas: $0) } ?? (live.media ?? (live.logo ? store.show.logo : nil))
        s.themeBackground = !(look.layers.contains(.media) && shownMedia != nil)
        if look.layers.contains(.slide), let ps = live.currentSlide, let p = live.presentation(for: live.slide),
           let lt = store.show.lowerThirds.first(where: { $0.id == look.lowerThirdID }), !ps.slide.flattened.elements.isEmpty {
            s.slide = ShownSlide(slide: ps.slide.flattened, theme: store.theme(for: p), start: live.slideShownAt, lowerThird: lt)
        } else if look.layers.contains(.slide), let ps = live.currentSlide, let p = live.presentation(for: live.slide),
           look.lowerThirdID == nil, look.themeID == nil || !ps.slide.flattened.elements.isEmpty {
            let theme: Theme
            if look.themeID != nil, let own = store.theme(p.streamThemeID) { theme = own }
            else { theme = store.theme(look.themeID).map { store.withBuild($0, of: p) } ?? store.theme(for: p) }
            s.slide = ShownSlide(slide: look.themeID != nil ? ps.slide.flattened : ps.slide, theme: theme, start: live.slideShownAt, clicks: live.slideClicks)
        }
        if look.layers.contains(.slide), look.themeID == nil, let cue = live.leftSlide, let ps = live.playSlide(cue), let p = live.presentation(for: cue) {
            let lt = store.show.lowerThirds.first { $0.id == look.lowerThirdID }
            let gone = ShownSlide(slide: lt != nil ? ps.slide.flattened : ps.slide, theme: store.theme(for: p), start: live.leftSlideShownAt, lowerThird: lt)
            if gone.outLength > 0, Date().timeIntervalSince(live.slideLeftAt) < gone.outLength, gone.slide.id != s.slide?.slide.id {
                s.leaving = gone; s.leftAt = live.slideLeftAt
            }
        }
        if look.layers.contains(.announcements), let ps = live.playSlide(live.announcement), let p = live.presentation(for: live.announcement) {
            s.announcement = ShownSlide(slide: ps.slide, theme: store.theme(for: p), start: live.announceShownAt)
        }
        if look.layers.contains(.props) { s.props = store.show.props.filter { live.props.contains($0.id) } }
        if look.layers.contains(.messages), let msg = live.message, let def = store.show.messages.first(where: { $0.id == msg.id }) {
            s.message = SlideElement(text: msg.text, box: def.box, style: def.style, fill: def.fill)
        }
        return s
    }
}

/// `OverlaySnapshot` drawn on the canvas, with placed videos left out (the
/// output lays them in frame by frame underneath).
struct SnapshotOverlay: View {
    var snapshot: OverlaySnapshot

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let s = snapshot.leaving {
                Group {
                    if let lt = s.lowerThird { LowerThirdView(design: lt, words: s.slide.plainText) }
                    else { OverlaySlideCanvas(slide: s.slide, theme: s.theme, videosBehind: true, themeBackground: false) }
                }
                .environment(\.buildStart, s.start).environment(\.buildEnd, snapshot.leftAt)
            }
            if let s = snapshot.slide, let lt = s.lowerThird {
                LowerThirdView(design: lt, words: s.slide.plainText).environment(\.buildStart, s.start)
            } else if let s = snapshot.slide { OverlaySlideCanvas(slide: s.slide, theme: s.theme, videosBehind: true, themeBackground: snapshot.themeBackground).environment(\.buildStart, s.start).environment(\.buildClicks, s.clicks) }
            if let s = snapshot.announcement { OverlaySlideCanvas(slide: s.slide, theme: s.theme, videosBehind: true, themeBackground: snapshot.themeBackground).environment(\.buildStart, s.start) }
            ForEach(snapshot.props) { prop in
                ZStack(alignment: .topLeading) {
                    ForEach(prop.elements) { e in ElementView(element: e, theme: snapshot.defaultTheme, useThemeBox: false, live: true) }
                }
                .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
            }
            if let m = snapshot.message { ElementView(element: m, theme: snapshot.defaultTheme, useThemeBox: false) }
            if let k = snapshot.pattern { TestPatternView(kind: k, screenName: snapshot.screenName) }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        .clipped()
    }
}

/// `SlideCanvas` for output: a video theme background is a still frame.
struct OverlaySlideCanvas: View {
    var slide: Slide
    var theme: Theme
    /// The output lays placed videos in itself, frame by frame, so they are left out here.
    var videosBehind = false
    var themeBackground = true

    var body: some View {
        ZStack(alignment: .topLeading) {
            if themeBackground {
                if theme.background.a > 0 { theme.background.color }
                if let m = theme.media { OverlayMediaView(media: m) }
            }
            if let bg = slide.background { bg.color }
            ForEach(slide.elements.filter { !(videosBehind && $0.kind == .media && $0.media?.kind == .video) }) { e in
                ElementView(element: e, theme: theme, live: true)   // live: object fills show their source
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
    }
}

/// A slide's picture for the stage's Current and Next boxes. Pictures load
/// at once from `ImageCache` (as the side screens' media layer does); the
/// background `MediaLibrary.still` load left picture-only slides black on stage.
enum StagePicture {
    @MainActor static func image(_ m: MediaRef) -> NSImage? {
        switch m.kind {
        case .image: ImageCache.shared.image(m.path)
        case .video: StillFrames.shared.image(for: m) ?? MediaLibrary.shared.still(m)
        default: nil
        }
    }
    @MainActor static func cgImage(_ m: MediaRef) -> CGImage? {
        image(m)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

/// `MediaLayerView` for output: images and colors as they are, a video as
/// its still frame, audio as nothing.
struct OverlayMediaView: View {
    var media: MediaRef

    var body: some View {
        switch media.kind {
        case .image:
            if media.adjust?.changesPicture == true, let img = AdjustedImages.shared.image(media, size: canvasSize, scale: 1) {
                Image(nsImage: img).resizable().frame(width: canvasSize.width, height: canvasSize.height)
            } else if let img = ImageCache.shared.image(media.path) { fill(img) }
        case .video:
            if let img = StillFrames.shared.image(for: media) { fill(img) }
        case .color:
            (RGBA(hex: media.path) ?? .black).color
        case .audio, .camera, .ndi, .window:
            EmptyView()
        }
    }

    private func fill(_ img: NSImage) -> some View {
        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            .frame(width: canvasSize.width, height: canvasSize.height).clipped()
    }
}

/// Full size still frames of videos, for backgrounds drawn by `ImageRenderer`.
@MainActor
final class StillFrames {
    static let shared = StillFrames()
    private var cache: [String: NSImage] = [:]
    private var failed: Set<String> = []

    func image(for m: MediaRef) -> NSImage? {
        if let i = cache[m.path] { return i }
        if failed.contains(m.path) { return nil }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: m.url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: canvasSize.width * 2, height: canvasSize.height * 2)
        let early = try? gen.copyCGImage(at: CMTime(seconds: 0.5, preferredTimescale: 600), actualTime: nil)
        guard let cg = early ?? (try? gen.copyCGImage(at: .zero, actualTime: nil)) else {
            failed.insert(m.path)
            return nil
        }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache[m.path] = img
        return img
    }
}

// MARK: - Stage

/// `StageComposite` for output, on the canvas without `CanvasFit`.
struct OverlayStage: View {
    var layoutID: UUID?
    @State private var store = Store.shared

    var body: some View {
        let layout = store.stageLayout(layoutID) ?? store.show.stageLayouts.first ?? Defaults.stageLayout()
        ZStack(alignment: .topLeading) {
            layout.background.color
            ForEach(layout.items) { item in
                OverlayStageItem(item: item)
                    .frame(width: item.box.w, height: item.box.h)
                    .position(x: item.box.x + item.box.w / 2, y: item.box.y + item.box.h / 2)
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        .clipped()
    }
}

/// Slide pictures are drawn here with still backgrounds; everything else is
/// the ordinary `StageItemView`.
struct OverlayStageItem: View {
    var item: StageItem
    @State private var live = Live.shared
    @State private var store = Store.shared

    var body: some View {
        switch item.kind {
        case .currentSlide: picture(live.currentSlide)
        case .nextSlide: picture(live.nextSlide)
        default: StageItemView(item: item)
        }
    }

    @ViewBuilder private func picture(_ ps: PlaySlide?) -> some View {
        if let ps, let p = live.presentation(for: live.slide) {
            // Sized from the item's own box (no GeometryReader, which `ImageRenderer`
            // can lay out at zero), and the picture drawn from a CGImage.
            let s = min(item.box.w / canvasSize.width, item.box.h / canvasSize.height)
            let pic = ps.slide.media.flatMap { StagePicture.cgImage($0) }
            ZStack {
                Color.black
                if let pic {
                    Image(decorative: pic, scale: 1).resizable().frame(width: canvasSize.width * s, height: canvasSize.height * s)
                }
                OverlaySlideCanvas(slide: ps.slide, theme: store.theme(for: p))
                    .scaleEffect(s, anchor: .topLeading)
                    .frame(width: canvasSize.width * s, height: canvasSize.height * s, alignment: .topLeading)
                    .clipped()
            }
            .frame(width: item.box.w, height: item.box.h)
            .overlay(RoundedRectangle(cornerRadius: item.cornerRadius ?? 4).stroke(item.borderColor?.color ?? Color.gray.opacity(0.5), lineWidth: item.borderWidth ?? 1))
        } else {
            Color.black.overlay(RoundedRectangle(cornerRadius: item.cornerRadius ?? 4).stroke(item.borderColor?.color ?? Color.gray.opacity(0.5), lineWidth: item.borderWidth ?? 1))
        }
    }
}
