import Foundation
import Observation

/// The guide track input, as the Sync panel shows it: hears the chosen audio input, and when a call's
/// section starts, hands it to `SectionCues`. Off until the operator turns it on and picks the input the guide
/// comes in on.
@MainActor
@Observable
final class GuideInput {
    static let shared = GuideInput()

    var status = "Off"
    /// The last calls, newest last: "1:23  Chorus: Way Maker: Chorus".
    var calls: [String] = []
    var running = false

    @ObservationIgnored private var hearing: AnyObject?
    @ObservationIgnored private var tracker: GuideCalls.Tracker?
    @ObservationIgnored private var tick: Timer?
    @ObservationIgnored private var runningWith: String?

    private var settings: ControlSettings { Store.shared.show.control }

    /// What the input runs with; a change restarts it.
    private var signature: String { "\(settings.guideEnabled) \(settings.guideDevice) \(settings.guideChannel)" }

    /// Starts, stops or restarts to match the settings. Safe to call on every edit.
    func apply() {
        if !settings.guideEnabled { if running || runningWith != nil { stop() }; return }
        if running, runningWith == signature { tracker?.settings = timing(); return }
        stop()
        start()
    }

    /// The timing settings, with the tempo from MIDI clock, else the song's.
    func timing() -> GuideCalls.TimingSettings {
        let c = settings
        return GuideCalls.TimingSettings(timing: GuideCalls.Timing(rawValue: c.guideTiming) ?? .count,
                                         bars: max(0.25, c.guideBars), seconds: max(0, c.guideSeconds),
                                         bpm: (c.midiClockTempo ? MIDIClock.shared.bpm : nil) ?? PlaybackSync.shared.bpm, beatsPerBar: 4)
    }

    private func start() {
        runningWith = signature
        guard #available(macOS 26, *) else {
            status = "Needs macOS 26 (Apple's on-device speech recognition)"
            return
        }
        let h = GuideHearing()
        hearing = h
        tracker = GuideCalls.Tracker(settings: timing())
        status = "Getting speech recognition ready"
        let device = settings.guideDevice, channel = settings.guideChannel
        Task { @MainActor in
            do {
                try await h.start { words, final in
                    let now = h.heardSeconds
                    onMain { GuideInput.shared.heard(words, final: final, now: now) }
                }
                try h.startInput(deviceUID: device, channel: channel)
                guard self.hearing === h else { await h.cancel(); return }
                self.running = true
                let name = device.isEmpty ? "the default input" : (AudioInputs.inputs().first { $0.uid == device }?.name ?? "the chosen input")
                self.status = "Listening to \(name), " + (channel == 0 ? "all channels" : "channel \(channel)")
                Live.shared.log("Guide: \(self.status.prefix(1).lowercased() + self.status.dropFirst())")
                self.tick = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
                    MainActor.assumeIsolated { GuideInput.shared.check() }
                }
            } catch {
                self.status = "Can't hear the guide: \(error.localizedDescription)"
                Live.shared.log("Guide: \(self.status)")
                await h.cancel()
                if self.hearing === h { self.hearing = nil }
            }
        }
    }

    func stop() {
        tick?.invalidate(); tick = nil
        if #available(macOS 26, *), let h = hearing as? GuideHearing { Task { await h.cancel() } }
        hearing = nil; tracker = nil; running = false; runningWith = nil
        status = "Off"
    }

    private func heard(_ words: [GuideCalls.Word], final: Bool, now: Double) {
        guard let tracker else { return }
        tracker.settings = timing()
        tracker.heard(words, final: final, now: now)
    }

    private func check() {
        guard #available(macOS 26, *), let h = hearing as? GuideHearing, let tracker else { return }
        for c in tracker.due(now: h.heardSeconds) {
            if c.name == nil && !settings.guideCountAdvances { continue }
            let did = SectionCues.call(c.name, source: "Guide")
            let s = Int(c.time)
            calls.append(String(format: "%d:%02d  ", s / 60, s % 60) + (c.name ?? "count, next section") + "  \u{2192} " + did)
            if calls.count > 8 { calls.removeFirst(calls.count - 8) }
        }
    }
}
