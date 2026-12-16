import AVFoundation
import SwiftUI

/// Playheads for what is timed on the outputs in the outputs window, just above the audio meters:
/// how far along any timed media or audio on the outputs is, with several rows when screens play different videos.
/// One row each for the main media layer's video (named for the screens showing it), each canvas playing a video of
/// its own (named for its screens), and the music: elapsed, a progress bar and the time left. Hidden when nothing timed
/// is playing. Each row has play/pause, and its
/// bar drags to a new time (videos follow the drag; music moves when it's let go).
struct PlayheadStrip: View {
    var live = Live.shared
    var deck = AudioDeck.shared
    var store = Store.shared
    @State private var tick = 0
    /// While a bar is dragged: which row and where (0...1), so the bar follows the hand, not the player.
    @State private var scrub: (id: String, f: Double)?
    private let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    enum Target: Equatable { case main, canvas(String), music }

    struct Head: Identifiable, Equatable {
        let id: String
        let target: Target
        let place: String      // "Side Screens", "Center LED", "Music"
        let name: String       // the file
        let icon: String
        let position: Double
        let duration: Double
        let loops: Bool
        let paused: Bool
    }

    var body: some View {
        let heads = Self.heads(live: live, deck: deck, store: store, tick: tick)
        Group {
            if !heads.isEmpty {
                VStack(spacing: 8) {
                    ForEach(heads) { row($0) }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .overlay(alignment: .top) { Hairline() }
            }
        }
        .onReceive(timer) { _ in tick &+= 1 }
    }

    private func row(_ h: Head) -> some View {
        let dragging = scrub?.id == h.id
        let f = dragging ? scrub!.f : (h.duration > 0 ? max(0, min(1, h.position / h.duration)) : 0)
        let shown = f * h.duration
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button { Self.togglePlay(h); tick &+= 1 } label: {
                    Image(systemName: h.paused ? "play.fill" : "pause.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(h.paused ? Signal.warning : Signal.ink)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Signal.surfaceRaised))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(h.paused ? "Play \(h.place)" : "Pause \(h.place)")
                Image(systemName: h.icon).font(.system(size: 9, weight: .semibold)).foregroundStyle(Signal.inkSubtle)
                Text(h.place).font(Signal.sans(10.5, .semibold)).foregroundStyle(Signal.ink).lineLimit(1)
                Text(h.name).font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if h.loops { Image(systemName: "repeat").font(.system(size: 8, weight: .bold)).foregroundStyle(Signal.inkSubtle).help("Loops") }
                Text(Self.clock(shown)).font(Signal.mono(10)).foregroundStyle(Signal.inkMuted)
                Text("-" + Self.clock(max(0, h.duration - shown))).font(Signal.mono(10))
                    .foregroundStyle(!h.loops && h.duration - shown < 10 ? Signal.warning : Signal.ink)
            }
            GeometryReader { g in
                let w = max(1, g.size.width)
                ZStack(alignment: .leading) {
                    Capsule().fill(Signal.surfaceRaised).frame(height: 5)
                    Capsule().fill(h.paused ? Signal.warning : Signal.accent).frame(width: max(5, w * f), height: 5)
                    Circle().fill(Signal.ink).frame(width: dragging ? 12 : 9, height: dragging ? 12 : 9)
                        .shadow(color: .black.opacity(0.4), radius: 1.5)
                        .offset(x: max(0, min(w - (dragging ? 12 : 9), w * f - (dragging ? 6 : 4.5))))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let x = max(0, min(1, v.location.x / w))
                        scrub = (h.id, Double(x))
                        if h.target != .music { Self.seek(h, to: x * h.duration) }   // video follows the hand
                    }
                    .onEnded { v in
                        let x = max(0, min(1, v.location.x / w))
                        Self.seek(h, to: x * h.duration)
                        // Let the player catch up before the bar goes back to reading it.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if scrub?.id == h.id { scrub = nil } }
                    })
            }
            .frame(height: 14)
            .help("Drag to move \(h.place) to another time")
        }
    }

    // MARK: Control

    /// Pauses a playing row, plays a paused one.
    @MainActor static func togglePlay(_ h: Head) {
        switch h.target {
        case .main:
            guard let m = Live.shared.media, let slot = MediaDeck.shared.slotIfShowing(m) else { return }
            if slot.player.rate == 0 { slot.player.rate = Float(m.adjust?.speed ?? 1) } else { slot.player.pause() }
        case .canvas(let path):
            guard let p = CanvasPlayers.shared.existing(path) else { return }
            if p.rate == 0 { p.play() } else { p.pause() }
        case .music:
            let d = AudioDeck.shared
            if d.paused { d.resume() } else { d.pause() }
        }
        Live.shared.log("\(h.place): \(h.paused ? "play" : "pause") \(h.name)")
    }

    /// Moves a row to `seconds` from its start (a video's in point counts as 0).
    @MainActor static func seek(_ h: Head, to seconds: Double) {
        let t = max(0, min(max(0, h.duration - 0.05), seconds))
        switch h.target {
        case .main:
            guard let m = Live.shared.media, let slot = MediaDeck.shared.slotIfShowing(m) else { return }
            let at = CMTime(seconds: (m.adjust?.inPoint ?? 0) + t, preferredTimescale: 600)
            slot.player.seek(to: at, toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 0.1, preferredTimescale: 600))
        case .canvas(let path):
            CanvasPlayers.shared.existing(path)?.seek(to: CMTime(seconds: t, preferredTimescale: 600),
                                                      toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 0.1, preferredTimescale: 600))
        case .music:
            AudioDeck.shared.seek(to: t)
        }
    }

    // MARK: Reading

    /// m:ss, or h:mm:ss past an hour.
    static func clock(_ s: Double) -> String {
        guard s.isFinite else { return "0:00" }
        let t = Int(s.rounded(.down))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    /// What is timed on the outputs now. `tick` is only there so a timer redraws it.
    @MainActor static func heads(live: Live, deck: AudioDeck, store: Store, tick: Int = 0) -> [Head] {
        var out: [Head] = []
        let screens = store.show.screens.filter { $0.enabled && $0.role != .stage }
        // A canvas with media of its own shows that; every other screen with a media layer shows the main media.
        let ownCanvas: (ScreenConfig) -> MediaCanvas? = { s in
            store.mediaCanvas(forScreen: s.id).flatMap { live.canvasMedia[$0.id] != nil ? $0 : nil }
        }
        if let m = live.media, m.kind == .video, let slot = MediaDeck.shared.slotIfShowing(m), let item = slot.player.currentItem,
           let (t, d) = timing(item, slot.player, m) {
            let names = screens.filter { ownCanvas($0) == nil }.map(\.name)
            out.append(Head(id: "main", target: .main, place: names.isEmpty ? "Background" : list(names), name: m.name, icon: "film",
                            position: t, duration: d, loops: m.endBehavior == .loop, paused: slot.player.rate == 0))
        }
        for c in store.show.canvases {
            guard let m = live.canvasMedia[c.id], m.kind == .video, let p = CanvasPlayers.shared.existing(m.path),
                  let item = p.currentItem, let (t, d) = timing(item, p, nil) else { continue }
            let names = screens.filter { ownCanvas($0)?.id == c.id }.map(\.name)
            out.append(Head(id: "canvas-\(c.id)", target: .canvas(m.path), place: names.isEmpty ? c.name : list(names), name: m.name,
                            icon: "film", position: t, duration: d, loops: true, paused: p.rate == 0))
        }
        if let a = deck.playing, deck.duration > 0 {
            out.append(Head(id: "music", target: .music, place: "Music", name: a.name, icon: "music.note",
                            position: deck.position, duration: deck.duration, loops: false, paused: deck.paused))
        }
        return out
    }

    /// A player's time and length, within the media's in and out points.
    private static func timing(_ item: AVPlayerItem, _ p: AVPlayer, _ m: MediaRef?) -> (Double, Double)? {
        let full = item.duration.seconds
        guard full.isFinite, full > 0 else { return nil }
        let inP = m?.adjust?.inPoint ?? 0
        let outP = min(full, m?.adjust?.outPoint ?? full)
        let d = max(0.01, outP - inP)
        let t = max(0, min(d, p.currentTime().seconds - inP))
        return (t, d)
    }

    private static func list(_ names: [String]) -> String {
        names.count <= 2 ? names.joined(separator: " & ") : "\(names[0]) +\(names.count - 1)"
    }
}
