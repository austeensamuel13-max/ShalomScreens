// Headless test for MIDI section markers and MIDI clock. Never starts CueScreens.
//
// Build:
//   swiftc -O -parse-as-library Tools/dev/midi_sections_test.swift Sources/CueScreens/Sync/MIDISections.swift \
//     Sources/CueScreens/Sync/GuideCalls.swift -o /tmp/midi_sections_test
// Run:
//   /tmp/midi_sections_test ["IAC Driver SuperRack In"]
//
// 1. Notes on channel 16, built in memory (never sent: CueLights fires a cue for every note it hears on any source,
//    so test notes on a shared bus could move real lights), decoded and mapped through the default table.
// 2. Over an existing IAC bus (never a new one: creating a bus needs MIDIServer restarted): program changes on
//    channel 16 and MIDI clock at 120 then 90 BPM, sent and heard back through CoreMIDI, mapped and timed.
import Foundation
import CoreMIDI

func name(_ e: MIDIEndpointRef) -> String {
    var s: Unmanaged<CFString>?
    MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &s)
    return (s?.takeRetainedValue() as String?) ?? "?"
}

/// Channel voice messages in an event list: (status nibble, channel 1 to 16, number, value).
func voice(_ list: UnsafePointer<MIDIEventList>) -> [(Int, Int, Int, Int)] {
    var out: [(Int, Int, Int, Int)] = []
    for p in list.unsafeSequence() {
        for w in MIDIEventPacket.WordCollection(p) where (w >> 28) == 0x2 {
            out.append((Int((w >> 20) & 0xF), Int((w >> 16) & 0xF) + 1, Int((w >> 8) & 0x7F), Int(w & 0x7F)))
        }
    }
    return out
}

func describe(_ m: MIDISections.Marker?) -> String {
    switch m { case .section(let s)?: return s; case .next?: return "(next section)"; case nil: return "(nothing)" }
}

/// A song's groups to show what each marker would put up (Tremble's slides in the test library, in play order).
let tremble = ["Intro", "Verse 1", "Chorus", "Verse 2", "Chorus", "Chorus", "Bridge 1", "Bridge 2", "Chorus 2", "Vamp", "Tag", "Chorus 3", "Chorus 4", "Ending"]

final class Box: @unchecked Sendable {
    let lock = NSLock()
    var programs: [(Int, Int, Int)] = []
    var tempo = MIDISections.ClockTempo()
    var clocks = 0, starts = 0, stops = 0
}

@main
struct Main {
    static func main() {
        // 1. In memory.
        print("== Notes on channel 16, decoded from a MIDI event list built here")
        var list = MIDIEventList()
        withUnsafeMutablePointer(to: &list) { lp in
            var pkt = MIDIEventListInit(lp, ._1_0)
            for n in [0, 1, 6, 2, 6, 9, 20, 30] {
                var w: UInt32 = (0x2 << 28) | (UInt32(0x90 | 15) << 16) | (UInt32(n) << 8) | 100
                pkt = MIDIEventListAdd(lp, MemoryLayout<MIDIEventList>.size, pkt, 0, 1, &w)
            }
            var other: UInt32 = (0x2 << 28) | (UInt32(0x90 | 1) << 16) | (6 << 8) | 100      // channel 2: not ours
            pkt = MIDIEventListAdd(lp, MemoryLayout<MIDIEventList>.size, pkt, 0, 1, &other)
            var off: UInt32 = (0x2 << 28) | (UInt32(0x90 | 15) << 16) | (6 << 8) | 0          // velocity 0 is note off
            _ = MIDIEventListAdd(lp, MemoryLayout<MIDIEventList>.size, pkt, 0, 1, &off)
            var at = -1
            for (st, ch, num, val) in voice(lp) {
                let m = MIDISections.marker(status: st, channel: ch, number: num, velocity: val, wantChannel: 16, names: MIDISections.defaultNames)
                var g = ""
                if case .section(let s)? = m, let hit = GuideCalls.group(for: s, in: tremble, after: at) { at = hit.index; g = " -> Tremble's \(hit.name) (slide group \(hit.index + 1))" }
                if case .next? = m, at + 1 < tremble.count { at += 1; g = " -> Tremble's \(tremble[at]) (slide group \(at + 1))" }
                print("   note \(num) ch \(ch) vel \(val): \(describe(m))\(g)")
            }
        }

        // 2. Over an IAC bus.
        let want = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "IAC Driver SuperRack In"
        let sources = (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }
        let dests = (0..<MIDIGetNumberOfDestinations()).map { MIDIGetDestination($0) }
        print("\n== CoreMIDI: sources \(sources.map(name)), destinations \(dests.map(name))")
        guard let src = sources.first(where: { name($0) == want }), let dst = dests.first(where: { name($0) == want }) else {
            print("no IAC bus named \(want)"); return
        }
        print("== Program changes on channel 16 and MIDI clock through \(want)")
        let box = Box()
        var client = MIDIClientRef(), inPort = MIDIPortRef(), outPort = MIDIPortRef()
        MIDIClientCreateWithBlock("CueScreens section test" as CFString, &client, nil)
        MIDIInputPortCreateWithProtocol(client, "in" as CFString, ._1_0, &inPort) { lp, _ in
            let sys = MIDISections.system(lp)
            let v = voice(lp)
            box.lock.withLock {
                for s in sys {
                    switch s.status {
                    case 0xF8: box.clocks += 1; box.tempo.tick(at: MIDISections.seconds(hostTime: s.time))
                    case 0xFA: box.starts += 1
                    case 0xFC: box.stops += 1
                    default: break
                    }
                }
                for (st, ch, num, _) in v where st == 0xC { box.programs.append((st, ch, num)) }
            }
        }
        MIDIOutputPortCreate(client, "out" as CFString, &outPort)
        MIDIPortConnectSource(inPort, src, nil)
        func send(_ word: UInt32) {
            var l = MIDIEventList()
            withUnsafeMutablePointer(to: &l) { lp in
                var w = word
                let p = MIDIEventListInit(lp, ._1_0)
                _ = MIDIEventListAdd(lp, MemoryLayout<MIDIEventList>.size, p, 0, 1, &w)
                MIDISendEventList(outPort, dst, lp)
            }
        }
        for prog in [0, 1, 6, 9, 20, 13] {
            send((0x2 << 28) | (UInt32(0xC0 | 15) << 16) | (UInt32(prog) << 8))
            usleep(50_000)
        }
        // Clock: 120 BPM for 3 s, then 90 BPM for 3 s, read back mid-way and at the end. No Start (FA) is sent, so
        // nothing that follows clock starts playing.
        func clock(bpm: Double, seconds: Double) -> Double? {
            let interval = 60 / bpm / 24
            let t0 = Date()
            var next = 0.0
            while Date().timeIntervalSince(t0) < seconds {
                send((0x1 << 28) | (0xF8 << 16))
                next += interval
                let wait = next - Date().timeIntervalSince(t0)
                if wait > 0 { usleep(useconds_t(wait * 1e6)) }
            }
            return box.lock.withLock { box.tempo.bpm(now: MIDISections.seconds(hostTime: 0)) }
        }
        let a = clock(bpm: 120, seconds: 3)
        let b = clock(bpm: 90, seconds: 3)
        usleep(800_000)
        let gone = box.lock.withLock { box.tempo.bpm(now: MIDISections.seconds(hostTime: 0)) }
        box.lock.withLock {
            var at = -1
            for (st, ch, num) in box.programs {
                let m = MIDISections.marker(status: st, channel: ch, number: num, velocity: 0, wantChannel: 16, names: MIDISections.defaultNames)
                var g = ""
                if case .section(let s)? = m, let hit = GuideCalls.group(for: s, in: tremble, after: at) { at = hit.index; g = " -> Tremble's \(hit.name)" }
                if case .next? = m, at + 1 < tremble.count { at += 1; g = " -> Tremble's \(tremble[at])" }
                print("   program \(num) ch \(ch): \(describe(m))\(g)")
            }
            print(String(format: "   clock: %d ticks heard; tempo at 120 BPM read %@, at 90 BPM read %@, 0.8 s after it stopped %@",
                         box.clocks, a.map { String(format: "%.2f", $0) } ?? "none", b.map { String(format: "%.2f", $0) } ?? "none",
                         gone.map { String(format: "%.2f", $0) } ?? "none (gone, as it should be)"))
        }
        MIDIClientDispose(client)
    }
}
