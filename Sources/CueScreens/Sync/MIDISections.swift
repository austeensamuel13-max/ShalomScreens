import Foundation
import CoreMIDI

/// MIDI section markers and MIDI clock: the other way any track app can lead the slides.
/// MultiTracks Playback, Prime and Ableton can all send a MIDI note or program change at each section; CueScreens
/// maps the number to a section name (a table in the Sync panel) and hands it to `SectionCues`, the same as a guide
/// call. MIDI clock from any source gives the tempo, for the guide's "bars after the call" and Time from audio.
///
/// The default table, on channel 16, note or program:
///   0 Intro, 1 Verse 1, 2 Verse 2, 3 Verse 3, 4 Verse 4, 5 Pre-Chorus, 6 Chorus, 7 Chorus 2, 8 Chorus 3,
///   9 Bridge, 10 Bridge 2, 11 Interlude, 12 Instrumental, 13 Turnaround, 14 Tag, 15 Vamp, 16 Refrain,
///   17 Breakdown, 18 Outro, 19 Ending, 20 Next (the song's next section, whatever it is).
/// A section the song lacks matches loosely (Chorus 3 is the next Chorus; see `GuideCalls.group`).
enum MIDISections {
    static let defaultNames = ["Intro", "Verse 1", "Verse 2", "Verse 3", "Verse 4", "Pre-Chorus", "Chorus", "Chorus 2",
                               "Chorus 3", "Bridge", "Bridge 2", "Interlude", "Instrumental", "Turnaround", "Tag",
                               "Vamp", "Refrain", "Breakdown", "Outro", "Ending", "Next"]

    /// What a marker means: a section name, `.next`, or nothing (not in the table, or another channel).
    enum Marker: Equatable { case section(String), next }

    /// `status` is the message's upper nibble: 0x9 note on (velocity above 0) or 0xC program change.
    static func marker(status: Int, channel: Int, number: Int, velocity: Int,
                       wantChannel: Int, names: [String]) -> Marker? {
        guard wantChannel == 0 || channel == wantChannel else { return nil }
        guard (status == 0x9 && velocity > 0) || status == 0xC else { return nil }
        guard names.indices.contains(number) else { return nil }
        let n = names[number].trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return nil }
        if n.caseInsensitiveCompare("next") == .orderedSame { return .next }
        return .section(n)
    }

    // MARK: System messages (clock), from a CoreMIDI event list

    /// A system real time or common message: F8 clock, FA start, FB continue, FC stop, F2 song position.
    struct System: Hashable { var status: UInt8; var data: Int; var time: UInt64 }

    /// The system messages (UMP type 1) in an event list, with each packet's host time (0 is "now").
    static func system(_ list: UnsafePointer<MIDIEventList>) -> [System] {
        var out: [System] = []
        for packet in list.unsafeSequence() {
            let t = packet.pointee.timeStamp
            for w in MIDIEventPacket.WordCollection(packet) where (w >> 28) == 0x1 {
                let status = UInt8((w >> 16) & 0xFF)
                let data = Int((w >> 8) & 0x7F) | (Int(w & 0x7F) << 7)
                out.append(System(status: status, data: data, time: t))
            }
        }
        return out
    }

    // MARK: Tempo from MIDI clock

    /// 24 clocks a quarter note. The tempo is the mean over the last two beats, so one late tick barely moves it;
    /// it is gone half a second after the clock stops.
    struct ClockTempo {
        private var ticks: [Double] = []     // seconds
        mutating func tick(at t: Double) {
            if let last = ticks.last, t - last > 0.5 { ticks = [] }
            ticks.append(t)
            if ticks.count > 49 { ticks.removeFirst(ticks.count - 49) }
        }
        mutating func reset() { ticks = [] }
        func bpm(now: Double) -> Double? {
            guard ticks.count >= 13, let last = ticks.last, now - last < 0.5, let first = ticks.first else { return nil }
            let per = (last - first) / Double(ticks.count - 1)
            guard per > 0 else { return nil }
            return 60 / (per * 24)
        }
    }

    /// Host time in seconds (CoreMIDI's packet timestamps).
    static func seconds(hostTime: UInt64) -> Double {
        var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
        return Double(hostTime == 0 ? mach_absolute_time() : hostTime) * Double(tb.numer) / Double(tb.denom) / 1e9
    }
}

/// The tempo from MIDI clock, fed from CoreMIDI's thread, read anywhere.
final class MIDIClock: @unchecked Sendable {
    static let shared = MIDIClock()
    private let lock = NSLock()
    private var tempo = MIDISections.ClockTempo()
    private(set) var running = false

    func handle(_ m: MIDISections.System) {
        lock.withLock {
            switch m.status {
            case 0xF8: tempo.tick(at: MIDISections.seconds(hostTime: m.time))
            case 0xFA, 0xFB: running = true
            case 0xFC: running = false
            default: break
            }
        }
    }

    /// Beats a minute, rounded to a tenth, while clock arrives.
    var bpm: Double? {
        lock.withLock { tempo.bpm(now: MIDISections.seconds(hostTime: 0)).map { ($0 * 10).rounded() / 10 } }
    }
}
