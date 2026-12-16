import AVFoundation
import Foundation

/// The media layer's video: two players in turn, so a new video
/// dissolves in over the old one while it is still playing, instead of the
/// screen going black while the new file loads. Each player has its own
/// frame feed for the video outputs. Trim, speed, volume and what happens at
/// the end follow the media's adjustments.
@MainActor
final class MediaDeck {
    static let shared = MediaDeck()

    final class Slot {
        let player = AVPlayer()
        let feed = VideoFeed()
        var media: MediaRef?
        var endObserver: NSObjectProtocol?
    }

    let slots = [Slot(), Slot()]
    private(set) var active = 0

    private init() {
        for s in slots { s.player.actionAtItemEnd = .pause }
    }

    var current: Slot { slots[active] }

    /// The mixer's slides-and-video fader times its main fader. Applied to the front video now.
    var gain: Float = AudioDeck.storedVideoGain() {
        didSet { if let m = current.media { current.player.volume = Float(m.adjust?.volume ?? 1) * gain } }
    }

    /// The slot showing `m` (by id), else the one in front.
    /// The front slot wins when both hold `m`: a video fired again while its clear
    /// was still fading sits on both, and the other one is the dying copy.
    func slot(for m: MediaRef) -> Slot { slotIfShowing(m) ?? current }
    func player(for m: MediaRef) -> AVPlayer { slot(for: m).player }
    /// The slot playing `m`, or nil when the deck isn't (a theme background, the logo).
    func slotIfShowing(_ m: MediaRef) -> Slot? {
        if current.media?.id == m.id { return current }
        return slots.first { $0.media?.id == m.id }
    }
    func feed(for m: MediaRef) -> VideoFeed { slot(for: m).feed }

    /// Starts `m` on the other player and makes it the front one. The old
    /// one keeps playing for `overlap` seconds (the transition), then stops.
    func start(_ m: MediaRef, overlap: Double, onEnd: @escaping @MainActor (MediaRef) -> Void) {
        let old = active
        let next = 1 - active
        let s = slots[next]
        if let o = s.endObserver { NotificationCenter.default.removeObserver(o); s.endObserver = nil }

        // A soft-looped file that loops from its start plays its soft-looped copy.
        let asset = AVURLAsset(url: SoftLoop.shared.url(for: m))
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = MediaFilter.composition(for: asset, m.adjust)
        if let out = m.adjust?.outPoint, out > (m.adjust?.inPoint ?? 0) {
            item.forwardPlaybackEndTime = CMTime(seconds: out, preferredTimescale: 600)
        }
        s.feed.attach(to: item)
        if !m.muted {
            // Its sound on the operator's level meter, with the audio bin's.
            VideoAudioMeter.shared.attach(to: item, asset: asset)
            AudioDeck.shared.startMeter()
        }
        s.player.replaceCurrentItem(with: item)
        s.player.isMuted = m.muted || ScreensEngineLink.outputsElsewhere   // the screens engine plays the sound
        let volume = Float(m.adjust?.volume ?? 1) * gain
        s.player.volume = overlap > 0.05 ? 0 : volume
        if overlap > 0.05 { ramp(s.player, to: volume, over: overlap) }
        ramp(slots[old].player, to: 0, over: overlap)
        s.media = m
        let start = m.adjust?.inPoint ?? 0
        if start > 0.01 { s.player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
        s.player.defaultRate = Float(m.adjust?.speed ?? 1)
        s.player.rate = Float(m.adjust?.speed ?? 1)
        s.endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self, weak s] _ in
            MainActor.assumeIsolated {
                guard let self, let s, s.media?.id == m.id else { return }
                switch m.endBehavior {
                case .loop:
                    s.player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    s.player.rate = Float(m.adjust?.speed ?? 1)
                case .hold:
                    break                       // paused on its last frame
                case .clear:
                    if self.slots[self.active] === s { onEnd(m) }
                }
            }
        }
        active = next
        stopping.remove(m.id)
        if let om = slots[old].media, old != next { schedule(slots[old], om, after: overlap) }
    }

    /// Stops the front player after `after` seconds (the fade out), unless
    /// it is shown again by then.
    func stop(after: Double) {
        guard let m = current.media else { return }
        stopping.insert(m.id)
        ramp(current.player, to: 0, over: after)       // its sound fades with its picture
        schedule(current, m, after: after)
    }

    /// Cancels a pending stop, when the same video is shown again before it ended.
    func keep(_ m: MediaRef) { stopping.remove(m.id) }

    private var stopping: Set<UUID> = []

    /// A player's volume to `target` over `seconds`, twenty steps a second.
    /// A newer ramp on the same player cancels the older one's remaining steps.
    private func ramp(_ p: AVPlayer, to target: Float, over seconds: Double) {
        let key = ObjectIdentifier(p)
        rampToken[key, default: 0] += 1
        let token = rampToken[key]!
        let from = p.volume
        guard seconds > 0.05 else { p.volume = target; return }
        let steps = max(1, Int(seconds * 20))
        for i in 1...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds * Double(i) / Double(steps)) {
                MainActor.assumeIsolated {
                    guard self.rampToken[key] == token else { return }
                    p.volume = from + (target - from) * Float(i) / Float(steps)
                }
            }
        }
    }
    private var rampToken: [ObjectIdentifier: Int] = [:]

    private func schedule(_ s: Slot, _ m: MediaRef, after: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, after) + 0.15) {
            MainActor.assumeIsolated {
                guard s.media?.id == m.id else { return }
                if self.current === s && !self.stopping.contains(m.id) { return }   // in front again
                self.stopping.remove(m.id)
                s.player.pause()
                s.player.replaceCurrentItem(with: nil)
                s.feed.set(nil)
                s.media = nil
                if let o = s.endObserver { NotificationCenter.default.removeObserver(o); s.endObserver = nil }
            }
        }
    }

    func pause() { current.player.pause() }
    func resume() { if current.media != nil { current.player.rate = Float(current.media?.adjust?.speed ?? 1) } }
}

/// Videos placed on slides: one looping, muted player per placed video,
/// kept while something shows it and let go a moment after.
@MainActor
final class ElementPlayers {
    static let shared = ElementPlayers()

    final class Entry {
        let player = AVPlayer()
        let feed = VideoFeed()
        var users = 0
        var observer: NSObjectProtocol?
        var media: MediaRef
        init(_ m: MediaRef) { media = m }
    }
    private var entries: [String: Entry] = [:]

    /// A key per file and look, so two boxes showing the same video share it.
    private func key(_ m: MediaRef) -> String { m.path + "|" + String((m.adjust ?? MediaAdjust()).hashValue) }

    func retain(_ m: MediaRef, size: CGSize) -> Entry {
        let k = key(m)
        if let e = entries[k] { e.users += 1; return e }
        let e = Entry(m)
        // A soft-looped file that loops from its start plays its soft-looped copy.
        let asset = AVURLAsset(url: SoftLoop.shared.url(for: m))
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = MediaFilter.composition(for: asset, m.adjust, renderSize: CGSize(width: max(16, size.width), height: max(16, size.height)))
        if let out = m.adjust?.outPoint { item.forwardPlaybackEndTime = CMTime(seconds: out, preferredTimescale: 600) }
        e.feed.attach(to: item)
        e.player.replaceCurrentItem(with: item)
        e.player.isMuted = true
        e.player.actionAtItemEnd = .pause
        let start = CMTime(seconds: m.adjust?.inPoint ?? 0, preferredTimescale: 600)
        if start.seconds > 0.01 { e.player.seek(to: start) }
        e.observer = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak e] _ in
            MainActor.assumeIsolated {
                guard let e, e.media.endBehavior == .loop else { return }
                e.player.seek(to: start); e.player.rate = Float(e.media.adjust?.speed ?? 1)
            }
        }
        e.player.rate = Float(m.adjust?.speed ?? 1)
        e.users = 1
        entries[k] = e
        return e
    }

    func release(_ m: MediaRef) {
        let k = key(m)
        guard let e = entries[k] else { return }
        e.users -= 1
        guard e.users <= 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated {
                guard let e = self.entries[k], e.users <= 0 else { return }
                e.player.pause(); e.player.replaceCurrentItem(with: nil); e.feed.set(nil)
                if let o = e.observer { NotificationCenter.default.removeObserver(o) }
                self.entries[k] = nil
            }
        }
    }

    /// The feed of a placed video already playing, for the video outputs.
    func feed(_ m: MediaRef) -> VideoFeed? { entries[key(m)]?.feed }
}
