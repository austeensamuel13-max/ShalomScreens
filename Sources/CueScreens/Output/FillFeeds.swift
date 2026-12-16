import AppKit
import CoreImage
import CoreVideo
import SwiftUI

/// Cameras, NDI sources and app windows as object fills: each source a fill shows runs its own
/// feed, kept while anything shows it and stopped a moment after the last one goes. A camera the media layer is
/// already running is shared rather than opened twice.
@MainActor
final class FillFeeds {
    static let shared = FillFeeds()

    private final class Held {
        var count = 0
        let frame: () -> CVPixelBuffer?
        let stop: () -> Void
        init(frame: @escaping () -> CVPixelBuffer?, stop: @escaping () -> Void) { self.frame = frame; self.stop = stop }
    }
    private var held: [String: Held] = [:]

    nonisolated static func isFeed(_ m: MediaRef) -> Bool { m.kind == .camera || m.kind == .ndi || m.kind == .window }

    func retain(_ m: MediaRef) {
        guard Self.isFeed(m) else { return }
        if let h = held[m.path] { h.count += 1; return }
        let h: Held
        switch m.kind {
        case .camera:
            let feed = CameraFeed()
            feed.start(m)
            h = Held(frame: { [weak feed] in
                // The media layer's session, when it runs this camera; else our own.
                let id = m.path.hasPrefix("camera:") ? String(m.path.dropFirst(7)) : m.path
                if CameraFeed.shared.deviceID == id, let f = CameraFeed.shared.frame() { return f }
                return feed?.frame()
            }, stop: { feed.stop() })
        case .ndi:
            let feed = NDIFeed()
            feed.start(m)
            h = Held(frame: { [weak feed] in feed?.frame() }, stop: { feed.stop() })
        default:
            let feed = WindowFeed()
            feed.start(m)
            h = Held(frame: { [weak feed] in feed?.frame() }, stop: { feed.stop() })
        }
        h.count = 1
        held[m.path] = h
    }

    func release(_ m: MediaRef) {
        guard let h = held[m.path] else { return }
        h.count -= 1
        guard h.count <= 0 else { return }
        // A short grace, so a redraw that drops and takes the same source doesn't restart it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let now = self.held[m.path], now === h, now.count <= 0 else { return }
                now.stop()
                self.held[m.path] = nil
            }
        }
    }

    /// The newest frame of a source something is holding.
    func frame(_ m: MediaRef) -> CVPixelBuffer? { held[m.path]?.frame() }

    /// The newest frame as a picture, for outputs drawn by `ImageRenderer`.
    func image(_ m: MediaRef) -> CGImage? {
        guard let pb = held[m.path]?.frame() else { return nil }
        return Self.ci.createCGImage(CIImage(cvPixelBuffer: pb), from: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb)))
    }
    private static let ci = CIContext(options: [.cacheIntermediates: false])

    /// The live feeds a slide's objects fill with.
    static func sources(_ elements: [SlideElement]) -> [MediaRef] {
        elements.compactMap { e in
            if case .media(let m) = e.source, isFeed(m) { return m }
            return nil
        }
    }
}

/// A live feed in an object's box: its newest frame thirty times a second, filling (cameras, NDI) or fitted (windows).
struct FeedFillView: NSViewRepresentable {
    var media: MediaRef

    final class FrameView: NSView {
        var media: MediaRef?
        private var timer: Timer?
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let m = self.media, let pb = FillFeeds.shared.frame(m) else { return }
                    self.layer?.contents = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue()
                }
            }
        }
        required init?(coder: NSCoder) { nil }
        deinit { timer?.invalidate() }
    }

    final class Coordinator { var held: MediaRef? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> FrameView {
        let v = FrameView(frame: .zero)
        v.layer?.contentsGravity = media.kind == .window ? .resizeAspect : .resizeAspectFill
        v.media = media
        FillFeeds.shared.retain(media)
        context.coordinator.held = media
        return v
    }

    func updateNSView(_ v: FrameView, context: Context) {
        guard context.coordinator.held?.path != media.path else { return }
        if let old = context.coordinator.held { FillFeeds.shared.release(old) }
        FillFeeds.shared.retain(media)
        context.coordinator.held = media
        v.media = media
        v.layer?.contentsGravity = media.kind == .window ? .resizeAspect : .resizeAspectFill
    }

    static func dismantleNSView(_ v: FrameView, coordinator: Coordinator) {
        if let m = coordinator.held { MainActor.assumeIsolated { FillFeeds.shared.release(m) } }
    }
}
