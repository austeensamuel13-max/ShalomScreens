import AVFoundation
import Foundation
import Observation

/// The audio bin: a single cue, or a playlist of music
/// (walk-in, offering, post-service) with crossfades, shuffle and loop, and a
/// level meter for the operator. Plays through its own engine, so its level
/// can be read and faded without touching the video player.
///
/// Every engine call runs on its own queue and the engine is made only when
/// something first plays: opening an audio device can stall (a virtual
/// device such as a remote desktop's, or a busy audio server), and that must
/// never freeze the operator's window.
@MainActor
@Observable
final class AudioDeck {
    static let shared = AudioDeck()

    private(set) var playing: MediaRef?
    private(set) var playlistID: UUID?
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    /// Paused (the playhead holds still); a seek or resume moves on from `offset`.
    private(set) var paused = false
    /// Peak level in dB (about -60 to 0), for the meter. Both channels.
    private(set) var levels: (Float, Float) = (-80, -80)
    /// Set when the audio output doesn't answer.
    private(set) var problem: String?
    /// The mixer. Music fader (`volume`), the slides-and-video fader, the main fader, and a mute on
    /// each, kept between launches. Music plays at volume x main; video at its own fader x main (`MediaDeck.gain`).
    var volume: Float = AudioDeck.stored("mixMusic", 1) { didSet { save("mixMusic", volume); applyVolume() } }
    var videoVolume: Float = AudioDeck.stored("mixVideo", 1) { didSet { save("mixVideo", videoVolume); applyVideo() } }
    var master: Float = AudioDeck.stored("mixMain", 1) { didSet { save("mixMain", master); applyVolume(); applyVideo() } }
    var musicMuted = UserDefaults.standard.bool(forKey: "mixMusicMute") { didSet { UserDefaults.standard.set(musicMuted, forKey: "mixMusicMute"); applyVolume() } }
    var videoMuted = UserDefaults.standard.bool(forKey: "mixVideoMute") { didSet { UserDefaults.standard.set(videoMuted, forKey: "mixVideoMute"); applyVideo() } }
    var mainMuted = UserDefaults.standard.bool(forKey: "mixMainMute") { didSet { UserDefaults.standard.set(mainMuted, forKey: "mixMainMute"); applyVolume(); applyVideo() } }
    /// Each part on its own meter: the music, the videos, and the guide track coming in.
    private(set) var musicLevels: (Float, Float) = (-80, -80)
    private(set) var videoLevels: (Float, Float) = (-80, -80)
    private(set) var guideLevels: (Float, Float) = (-80, -80)
    private(set) var vocalLevels: (Float, Float) = (-80, -80)

    nonisolated static func stored(_ k: String, _ d: Float) -> Float { (UserDefaults.standard.object(forKey: k) as? Double).map(Float.init) ?? d }
    private func save(_ k: String, _ v: Float) { UserDefaults.standard.set(Double(v), forKey: k) }
    /// The video gain the mixer asks for, read before AudioDeck exists (MediaDeck starts first).
    nonisolated static func storedVideoGain() -> Float {
        let d = UserDefaults.standard
        if d.bool(forKey: "mixVideoMute") || d.bool(forKey: "mixMainMute") { return 0 }
        return stored("mixVideo", 1) * stored("mixMain", 1)
    }
    private func applyVideo() { MediaDeck.shared.gain = (videoMuted || mainMuted) ? 0 : videoVolume * master }
    /// Silent while the screens engine plays the sound; the deck still runs for the operator's view.
    var silenced = false { didSet { applyVolume() } }
    private func applyVolume() {
        let v = (silenced || musicMuted || mainMuted) ? 0 : volume * master
        let core = self.core
        // Never opens the engine early: noted, and set when it next runs.
        core.queue.async { core.gain = v; if core.ready { core.engine.mainMixerNode.outputVolume = v } }
    }

    @ObservationIgnored private var queue: [MediaRef] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var tick: Timer?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var offset: Double = 0          // seconds played before `startedAt`
    @ObservationIgnored private var file: AVAudioFile?          // the track playing, for a seek
    @ObservationIgnored private var looping = false
    @ObservationIgnored private let core = Core()

    /// The engine and its two players, touched only on `core.queue`.
    private final class Core: @unchecked Sendable {
        let queue = DispatchQueue(label: "cuescreens.audio.engine", qos: .userInitiated)
        lazy var engine = AVAudioEngine()
        var nodes: [AVAudioPlayerNode] = []
        var active = 0
        /// Each player's current fade. A newer fade (or a new track on that player) supersedes the
        /// older one, whose steps and its "then stop" are dropped. Only touched on `queue`.
        var rampTokens: [ObjectIdentifier: Int] = [:]
        func cancelRamp(_ n: AVAudioPlayerNode) { rampTokens[ObjectIdentifier(n), default: 0] += 1 }
        var ready = false
        let meterLock = NSLock()
        var peak: (Float, Float) = (0, 0)
        var lastAlive = Date()
        /// The output device asked for (nil is the Mac's default) and the one the engine is on.
        var wantDevice: AudioDeviceID?
        var onDevice: AudioDeviceID?
        var deviceSet = false
        var gain: Float = 1

        /// Puts the engine on the wanted output. Stops and restarts it when it moves, and the
        /// track that was playing carries on from where it was.
        func useDevice() {
            let id = wantDevice ?? AudioOutput.defaultOutputID()
            guard let id, !deviceSet || id != onDevice, let unit = engine.outputNode.audioUnit else { return }
            let wasRunning = engine.isRunning
            let playing = nodes.indices.filter { nodes[$0].isPlaying }
            if wasRunning { engine.stop() }
            AudioUnitUninitialize(unit)
            outputOnly(unit)
            var dev = id
            let st = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
            if st == noErr { onDevice = id; deviceSet = true }
            if wasRunning {
                engine.prepare()
                try? engine.start()
                for i in playing { nodes[i].play() }
            }
        }

        /// The engine only plays. Its output unit on a Mac can also open the device's input,
        /// which asked for the microphone on a device with inputs (Dante Virtual Soundcard).
        func outputOnly(_ unit: AudioUnit) {
            var off: UInt32 = 0
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &off, UInt32(MemoryLayout<UInt32>.size))
        }

        func prepare() {
            guard !ready else { return }
            if let unit = engine.outputNode.audioUnit { AudioUnitUninitialize(unit); outputOnly(unit) }
            nodes = [AVAudioPlayerNode(), AVAudioPlayerNode()]
            for n in nodes { engine.attach(n); engine.connect(n, to: engine.mainMixerNode, format: nil) }
            let fmt = engine.mainMixerNode.outputFormat(forBus: 0)
            engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in
                guard let self, let data = buf.floatChannelData else { return }
                let n = Int(buf.frameLength), ch = Int(buf.format.channelCount)
                var p: [Float] = [0, 0]
                for c in 0..<min(ch, 2) {
                    var m: Float = 0
                    let s = data[c]
                    for i in stride(from: 0, to: n, by: 2) { m = max(m, abs(s[i])) }
                    p[c] = m
                }
                if ch == 1 { p[1] = p[0] }
                self.meterLock.lock()
                self.peak = (max(self.peak.0, p[0]), max(self.peak.1, p[1]))
                self.meterLock.unlock()
            }
            engine.mainMixerNode.outputVolume = gain
            ready = true
            // The output device can reset under the engine (Dante Virtual Soundcard restarted its audio
            // engine a minute after CueScreens opened). macOS stops the engine and says so; without answering it, the
            // music showed as playing and made no sound until a relaunch.
            NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
                guard let self else { return }
                self.queue.asyncAfter(deadline: .now() + 0.3) { self.recover() }
            }
        }

        /// After a device reset, back onto the wanted output, connections renewed, the engine started,
        /// and the track that was playing carried on.
        var shouldPlay: () -> Int? = { nil }
        func recover() {
            guard ready, let unit = engine.outputNode.audioUnit else { return }
            let active = shouldPlay()
            engine.stop()
            AudioUnitUninitialize(unit)
            outputOnly(unit)
            deviceSet = false
            useDevice()
            for n in nodes { engine.disconnectNodeOutput(n); engine.connect(n, to: engine.mainMixerNode, format: nil) }
            engine.mainMixerNode.outputVolume = gain
            engine.prepare()
            try? engine.start()
            if let i = active, nodes.indices.contains(i) { nodes[i].play() }
            let name = deviceName(onDevice)
            DispatchQueue.main.async { MainActor.assumeIsolated { Live.shared.log("Audio: the output (\(name)) reset; reconnected" + (active != nil ? " and carried on" : "")) } }
        }

        func deviceName(_ id: AudioDeviceID?) -> String {
            guard var dev = id else { return "default output" }
            var name: CFString = "" as CFString
            var size = UInt32(MemoryLayout<CFString>.size)
            var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let st = withUnsafeMutablePointer(to: &name) { AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, $0) }
            _ = dev; dev = 0
            return st == noErr ? name as String : "the output"
        }

        func takePeak() -> (Float, Float) { meterLock.lock(); defer { peak = (0, 0); meterLock.unlock() }; return peak }
    }

    private init() {
        applyVolume()
        // Which player has the music, for carrying on after a device reset (read on the engine's queue).
        let core = self.core
        core.shouldPlay = { [weak core] in
            guard let core else { return nil }
            let playing = DispatchQueue.main.sync { MainActor.assumeIsolated { AudioDeck.shared.playing != nil } }
            return playing ? core.active : nil
        }
    }

    /// Runs on the engine's queue, preparing it first. Notes when the device
    /// takes too long, so the operator hears why there's no sound.
    private func on(_ work: @escaping @Sendable (Core) -> Void) {
        let core = self.core
        let asked = Date()
        core.queue.async {
            core.prepare()
            core.useDevice()
            if !core.engine.isRunning { try? core.engine.start() }
            work(core)
            core.lastAlive = Date()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if core.lastAlive < asked {
                    self.problem = "The audio output isn't answering. Check System Settings, Sound, Output (a remote desktop's audio device can hold it)."
                    Live.shared.log(self.problem ?? "")
                } else {
                    self.problem = nil
                }
            }
        }
    }

    /// Plays through this output device from now on (nil is the Mac's default). Before
    /// anything has played it is only noted, so choosing a device never opens the engine early.
    func setOutput(deviceID: AudioDeviceID?) {
        let core = self.core
        core.queue.async {
            core.wantDevice = deviceID
            if core.ready { core.useDevice() }
        }
    }

    // MARK: Playing

    /// One track, now, fading out whatever was playing.
    func play(_ m: MediaRef, fade: Double = 0.5) {
        queue = []
        playlistID = nil
        start(m, fade: fade, loop: m.loop)
    }

    /// A playlist from its first track (shuffled when it says so).
    func play(playlist id: UUID) {
        guard let pl = Store.shared.show.audioPlaylists.first(where: { $0.id == id }), !pl.tracks.isEmpty else { return }
        queue = pl.shuffle ? pl.tracks.shuffled() : pl.tracks
        playlistID = id
        start(queue.removeFirst(), fade: pl.crossfade, loop: false)
    }

    func next() {
        guard let id = playlistID, let pl = Store.shared.show.audioPlaylists.first(where: { $0.id == id }) else { stop(); return }
        if queue.isEmpty {
            guard pl.loop else { stop(fade: pl.crossfade); return }
            queue = pl.shuffle ? pl.tracks.shuffled() : pl.tracks
        }
        guard !queue.isEmpty else { stop(); return }
        start(queue.removeFirst(), fade: pl.crossfade, loop: false)
    }

    /// Pause holds the playhead where it is; resume carries on from there.
    func pause() {
        guard playing != nil, !paused else { on { $0.nodes[$0.active].pause() }; return }
        offset = currentPosition(); position = offset; paused = true
        on { $0.nodes[$0.active].pause() }
    }
    func resume() {
        guard playing != nil else { return }
        if paused { paused = false; startedAt = Date() }
        on { $0.nodes[$0.active].play() }
    }

    /// Play the current track from `seconds` (dragging its playhead). Paused, it stays paused there.
    func seek(to seconds: Double) {
        guard let f = file, playing != nil, duration > 0 else { return }
        let t = max(0, min(duration - 0.05, seconds))
        generation += 1                 // the old schedule's "finished" is the seek's, not the track's end
        let gen = generation, loop = looping, wasPaused = paused
        offset = t; position = t; startedAt = Date()
        let start = AVAudioFramePosition(t * f.processingFormat.sampleRate)
        on { core in
            let n = core.nodes[core.active]
            core.cancelRamp(n)
            n.stop()
            n.volume = 1
            Self.schedule(f, on: n, loop: loop, gen: gen, queue: core.queue, from: start)
            if !wasPaused { n.play() }
        }
    }

    private func currentPosition() -> Double {
        guard duration > 0 else { return 0 }
        return paused ? offset : (offset + Date().timeIntervalSince(startedAt)).truncatingRemainder(dividingBy: duration)
    }

    /// Fades out and stops.
    func stop(fade: Double = 1.5) {
        generation += 1
        let gen = generation
        playing = nil
        playlistID = nil
        queue = []
        position = 0; duration = 0
        file = nil; offset = 0; paused = false
        Live.shared.audio = nil
        on { core in
            let n = core.nodes[core.active]
            Self.ramp(n, from: n.volume, to: 0, over: fade, core: core) {
                Task { @MainActor in
                    guard AudioDeck.shared.generation == gen else { return }
                    core.queue.async { n.stop() }
                }
            }
        }
    }

    private func start(_ m: MediaRef, fade: Double, loop: Bool) {
        guard let f = try? AVAudioFile(forReading: m.url) else {
            Live.shared.log("Couldn't play \(m.name).")
            if playlistID != nil { next() }
            return
        }
        generation += 1
        let gen = generation
        let crossfade = playing != nil && fade > 0
        duration = Double(f.length) / f.processingFormat.sampleRate
        position = 0
        playing = m
        startedAt = Date()
        file = f; looping = loop; offset = 0; paused = false
        Live.shared.audio = m
        startTick()
        on { core in
            let old = core.nodes[core.active]
            core.active = 1 - core.active
            let n = core.nodes[core.active]
            core.cancelRamp(n)               // an older fade on this player must not touch the new track
            n.stop()
            n.volume = crossfade ? 0 : 1
            Self.schedule(f, on: n, loop: loop, gen: gen, queue: core.queue)
            n.play()
            if crossfade {
                Self.ramp(n, from: 0, to: 1, over: fade, core: core) {}
                Self.ramp(old, from: old.volume, to: 0, over: fade, core: core) { old.stop() }
            } else {
                core.cancelRamp(old)
                old.stop()
            }
        }
    }

    /// The track on `n`, from frame `start` (a seek) or the top; at its end it loops, plays the playlist's
    /// next track, or stops.
    nonisolated private static func schedule(_ f: AVAudioFile, on n: AVAudioPlayerNode, loop: Bool, gen: Int, queue: DispatchQueue,
                                             from start: AVAudioFramePosition = 0) {
        let done: @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void = { _ in
            Task { @MainActor in
                let deck = AudioDeck.shared
                guard deck.generation == gen else { return }
                if loop {
                    deck.startedAt = Date(); deck.offset = 0
                    queue.async { f.framePosition = 0; schedule(f, on: n, loop: true, gen: gen, queue: queue) }
                } else if deck.playlistID != nil {
                    deck.next()
                } else {
                    deck.playing = nil
                    Live.shared.audio = nil
                }
            }
        }
        if start > 0, start < f.length {
            n.scheduleSegment(f, startingFrame: start, frameCount: AVAudioFrameCount(f.length - start), at: nil,
                              completionCallbackType: .dataPlayedBack, completionHandler: done)
        } else {
            n.scheduleFile(f, at: nil, completionCallbackType: .dataPlayedBack, completionHandler: done)
        }
    }

    /// Volume over time, twenty steps a second, on the engine's queue. A later fade or track on the
    /// same player cancels this one (its steps and `done` are dropped), so a fade still running from a
    /// stop or crossfade a moment ago can't silence, or stop, the music that has since started there.
    nonisolated private static func ramp(_ n: AVAudioPlayerNode, from a: Float, to b: Float, over seconds: Double,
                                         core: Core, done: @escaping @Sendable () -> Void) {
        core.cancelRamp(n)
        let id = ObjectIdentifier(n)
        let token = core.rampTokens[id] ?? 0
        guard seconds > 0.05 else { n.volume = b; done(); return }
        let steps = max(1, Int(seconds * 20))
        for i in 1...steps {
            core.queue.asyncAfter(deadline: .now() + seconds * Double(i) / Double(steps)) {
                guard core.rampTokens[id] == token else { return }
                n.volume = a + (b - a) * Float(i) / Float(steps)
                if i == steps { done() }
            }
        }
    }

    // MARK: Meter and progress

    /// Keeps the meter moving for sound that isn't the audio bin's (videos).
    func startMeter() { startTick() }

    private func startTick() {
        guard tick == nil else { return }
        tick = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { _ in
            MainActor.assumeIsolated { AudioDeck.shared.update() }
        }
    }

    private func update() {
        // The audio bin's engine and the videos' sound, on one meter.
        let a = core.takePeak(), v = VideoAudioMeter.shared.takePeak(), g = InputMeter.guide.takePeak()
        func db(_ v: Float) -> Float { v > 0 ? max(-80, 20 * log10(v)) : -80 }
        // Fall back slowly, the way a meter's ballistics do.
        func fall(_ p: (Float, Float), _ old: (Float, Float)) -> (Float, Float) { (max(db(p.0), old.0 - 1.5), max(db(p.1), old.1 - 1.5)) }
        // The deck's tap is after its fader; the video tap is before it, so scale it to what goes out.
        let vg = MediaDeck.shared.gain
        musicLevels = fall(a, musicLevels)
        videoLevels = fall((v.0 * vg, v.1 * vg), videoLevels)
        guideLevels = fall(g, guideLevels)
        vocalLevels = fall(InputMeter.vocal.takePeak(), vocalLevels)
        levels = (max(musicLevels.0, videoLevels.0), max(musicLevels.1, videoLevels.1))
        if playing != nil, duration > 0, !paused { position = currentPosition() }
    }
}
