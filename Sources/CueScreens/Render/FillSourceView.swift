import SwiftUI

// Object fills: what an object's box shows beyond a color. On a live screen the source plays;
// in thumbnails and the editor a screen or slide fill draws as a labelled stand-in, so a grid of
// thumbnails never runs players. The video outputs draw a screen's words and pictures (not its video).

private struct ScreenContextKey: EnvironmentKey { static let defaultValue: UUID? = nil }
private struct FillDepthKey: EnvironmentKey { static let defaultValue = 0 }

extension EnvironmentValues {
    /// The screen being drawn, so a screen fill never shows itself.
    var screenContext: UUID? {
        get { self[ScreenContextKey.self] }
        set { self[ScreenContextKey.self] = newValue }
    }
    /// How many screen fills deep this is (one screen inside another, at most two).
    var fillDepth: Int {
        get { self[FillDepthKey.self] }
        set { self[FillDepthKey.self] = newValue }
    }
}

struct FillSourceView: View {
    var source: FillSource
    var size: CGSize
    var live: Bool
    @Environment(\.screenContext) private var screen
    @Environment(\.fillDepth) private var depth
    @Environment(\.buildNow) private var outputFrame

    var body: some View {
        switch source {
        case .media(let m):
            switch m.kind {
            case .image, .video, .color:
                PlacedMediaView(media: m, size: size, live: live && outputFrame == nil)
            case .camera, .ndi, .window:
                if !live {
                    standIn(m.name, icon: m.kind == .window ? "macwindow" : m.kind == .ndi ? "dot.radiowaves.left.and.right" : "video.fill")
                } else if outputFrame != nil {
                    // Video outputs: the feed's newest frame (the output holds the feed while it shows).
                    if let cg = FillFeeds.shared.image(m) {
                        Image(decorative: cg, scale: 1).resizable().aspectRatio(contentMode: m.kind == .window ? .fit : .fill)
                            .frame(width: size.width, height: size.height).clipped()
                    } else { Color.black }
                } else {
                    FeedFillView(media: m).frame(width: size.width, height: size.height)
                }
            default:
                standIn(m.name, icon: "video")
            }
        case .screen(let id):
            if !live || depth >= 2 || id == screen {
                standIn(source.title, icon: "rectangle.on.rectangle")
            } else if outputFrame != nil {
                // Video outputs: the other screen's words and pictures, as `ImageRenderer` can draw them.
                CanvasFit { CompositeOverlay(screenID: id, includeMedia: true) }
                    .environment(\.fillDepth, depth + 1)
            } else {
                ScreenComposite(screenID: id)
                    .environment(\.fillDepth, depth + 1)
                    .environment(\.screenContext, id)
            }
        case .currentSlide, .nextSlide:
            if live { LiveSlideFill(next: source == .nextSlide) } else { standIn(source.title, icon: "play.rectangle") }
        }
    }

    private func standIn(_ name: String, icon: String) -> some View {
        ZStack {
            Color(white: 0.14)
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: min(size.width, size.height) * 0.18))
                Text(name).font(.system(size: max(14, min(size.width, size.height) * 0.09), weight: .semibold)).lineLimit(2).multilineTextAlignment(.center)
            }
            .foregroundStyle(.white.opacity(0.6))
            .padding(8)
        }
    }
}

/// The slide that is live, or the one Next would show, in its theme.
struct LiveSlideFill: View {
    var next: Bool
    @State private var live = Live.shared
    var store = Store.shared

    var body: some View {
        let ps = next ? live.nextSlide : live.currentSlide
        let p = live.presentation(for: live.slide)
        CanvasFit {
            if let ps, let p {
                SlideCanvas(slide: ps.slide, theme: store.theme(for: p), showsSlideMedia: true)
            } else {
                Color.black
            }
        }
    }
}
