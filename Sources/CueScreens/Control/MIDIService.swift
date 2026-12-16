import Foundation
import CoreMIDI
import Observation

/// MIDI in: one CoreMIDI client, one input port connected to every source
/// (or only the ones named in the control settings), reconnected whenever
/// sources come and go. Messages go to the control router, or to `learn`.
@MainActor
@Observable
final class MIDIService {
    static let shared = MIDIService()

    /// A received channel voice message.
    struct Message: Sendable, Hashable {
        var kind: MIDIMessageKind
        var channel: Int          // 1 to 16
        var number: Int           // note, controller or program
        var value: Int            // velocity or controller value, 0 for program

        var trigger: ControlTrigger? {
            switch kind {
            case .noteOn: return value > 0 ? .midiNote(channel: channel, note: number) : nil
            case .noteOff: return nil
            case .controlChange: return .midiCC(channel: channel, cc: number, value: value)
            case .programChange: return .midiProgram(channel: channel, program: number)
            }
        }

        var text: String {
            switch kind {
            case .noteOn where value == 0: return "Note off  ch \(channel)  note \(number)"
            case .noteOn: return "Note on  ch \(channel)  note \(number)  vel \(value)"
            case .noteOff: return "Note off  ch \(channel)  note \(number)"
            case .controlChange: return "CC  ch \(channel)  cc \(number)  value \(value)"
            case .programChange: return "Program  ch \(channel)  program \(number)"
            }
        }
    }

    var sourceNames: [String] = []
    var destinationNames: [String] = []
    var connectedNames: [String] = []
    /// The last messages received, newest last, for a monitor.
    var recent: [String] = []
    /// When set, the next message is handed here instead of acting on it.
    var learn: ((ControlTrigger) -> Void)? = nil
    var status = "Off"

    @ObservationIgnored private var client = MIDIClientRef()
    @ObservationIgnored private var inPort = MIDIPortRef()
    @ObservationIgnored private var outPort = MIDIPortRef()
    @ObservationIgnored private var connected: [MIDIEndpointRef] = []
    @ObservationIgnored private var refconNames: [Int: String] = [:]
    @ObservationIgnored private var listening = false
    @ObservationIgnored private var pendingRefresh = false

    // MARK: Lifecycle

    /// Starts listening (or reconnects with the current settings).
    func start() {
        guard makeClient() else { return }
        listening = true
        reconnect()
    }

    func stop() {
        listening = false
        disconnectAll()
        refreshNames()
        status = "Off"
    }

    /// The output port Outbound sends through.
    func outputPort() -> MIDIPortRef? {
        guard makeClient() else { return nil }
        return outPort
    }

    private func makeClient() -> Bool {
        if client != 0 { return true }
        var c = MIDIClientRef()
        var err = MIDIClientCreateWithBlock("CueScreens" as CFString, &c, MIDIService.notifyBlock())
        guard err == noErr else {
            status = "CoreMIDI error \(err)"
            Live.shared.log("MIDI: could not start CoreMIDI (\(err))")
            return false
        }
        client = c
        var ip = MIDIPortRef()
        err = MIDIInputPortCreateWithProtocol(c, "CueScreens In" as CFString, ._1_0, &ip, MIDIService.receiveBlock())
        if err == noErr { inPort = ip } else { Live.shared.log("MIDI: could not open an input port (\(err))") }
        var op = MIDIPortRef()
        err = MIDIOutputPortCreate(c, "CueScreens Out" as CFString, &op)
        if err == noErr { outPort = op } else { Live.shared.log("MIDI: could not open an output port (\(err))") }
        return true
    }

    // MARK: Connecting sources

    private func disconnectAll() {
        for src in connected where inPort != 0 { MIDIPortDisconnectSource(inPort, src) }
        connected = []
        refconNames = [:]
        connectedNames = []
    }

    func reconnect() {
        refreshNames()
        disconnectAll()
        guard listening, inPort != 0 else { return }
        let wanted = Store.shared.show.control.midiSources
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var names: [String] = []
        for (i, src) in MIDIService.sources().enumerated() {
            if !wanted.isEmpty && !wanted.contains(where: { MIDIService.endpoint(src, isNamed: $0) }) { continue }
            let name = MIDIService.displayName(src)
            let refcon = UnsafeMutableRawPointer(bitPattern: i + 1)
            let err = MIDIPortConnectSource(inPort, src, refcon)
            if err == noErr {
                connected.append(src)
                refconNames[i + 1] = name
                names.append(name)
            } else {
                Live.shared.log("MIDI: could not connect to \(name) (\(err))")
            }
        }
        connectedNames = names
        status = names.isEmpty ? "No MIDI sources" : "Listening to \(names.count) source\(names.count == 1 ? "" : "s")"
        ControlServices.shared.setStatus("MIDI", status)
    }

    func refreshNames() {
        sourceNames = MIDIService.sources().map(MIDIService.displayName)
        destinationNames = MIDIService.destinations().map(MIDIService.displayName)
    }

    /// CoreMIDI setup changed: coalesce and reconnect.
    fileprivate func setupChanged() {
        guard !pendingRefresh else { return }
        pendingRefresh = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainActor.assumeIsolated {
                let s = MIDIService.shared
                s.pendingRefresh = false
                if s.listening { s.reconnect() } else { s.refreshNames() }
            }
        }
    }

    // MARK: Receiving

    fileprivate func received(_ messages: [Message], from refcon: Int) {
        let source = refconNames[refcon] ?? "MIDI"
        for m in messages {
            recent.append("\(m.text)  (\(source))")
            if recent.count > 20 { recent.removeFirst(recent.count - 20) }
            // Section markers from a track app, unless a mapping is being learned.
            if learn == nil, MIDISections.handle(m, source: source) { continue }
            if learn == nil, MIDIMapRunner.handle(m, source: source) { continue }   // the MIDI note map
            guard let trigger = m.trigger else { continue }
            if case .midiCC(_, _, let v) = trigger, v == 0, learn != nil { continue }   // a button release
            if let learn {
                self.learn = nil
                learn(trigger)
                continue
            }
            ControlRouter.handle(trigger, source: "MIDI \(source)")
        }
    }

    // MARK: CoreMIDI callbacks (not on the main thread)

    nonisolated private static func notifyBlock() -> MIDINotifyBlock {
        return { note in
            switch note.pointee.messageID {
            case .msgSetupChanged, .msgObjectAdded, .msgObjectRemoved, .msgPropertyChanged:
                onMain { MIDIService.shared.setupChanged() }
            default:
                break
            }
        }
    }

    nonisolated private static func receiveBlock() -> MIDIReceiveBlock {
        return { list, refcon in
            // MIDI clock: timed here, on CoreMIDI's thread, from each packet's own timestamp.
            for m in MIDISections.system(list) { MIDIClock.shared.handle(m) }
            let messages = parse(list)
            guard !messages.isEmpty else { return }
            let key = Int(bitPattern: refcon)
            onMain { MIDIService.shared.received(messages, from: key) }
        }
    }

    /// MIDI 1.0 channel voice messages (UMP type 2) in an event list.
    nonisolated static func parse(_ list: UnsafePointer<MIDIEventList>) -> [Message] {
        var out: [Message] = []
        let wordsOffset = MemoryLayout<MIDIEventPacket>.offset(of: \MIDIEventPacket.words) ?? 12
        for packet in list.unsafeSequence() {
            let count = Int(packet.pointee.wordCount)
            guard count > 0 else { continue }
            let base = UnsafeRawPointer(packet).advanced(by: wordsOffset).assumingMemoryBound(to: UInt32.self)
            var i = 0
            while i < count {
                let w = base[i]
                let type = w >> 28
                if type == 0x2, let m = message(w) { out.append(m) }
                i += umpWords(type)
            }
        }
        return out
    }

    nonisolated static func message(_ w: UInt32) -> Message? {
        let status = Int((w >> 16) & 0xFF)
        let channel = (status & 0x0F) + 1
        let d1 = Int((w >> 8) & 0x7F)
        let d2 = Int(w & 0x7F)
        switch status >> 4 {
        case 0x9: return Message(kind: .noteOn, channel: channel, number: d1, value: d2)
        case 0x8: return Message(kind: .noteOff, channel: channel, number: d1, value: d2)
        case 0xB: return Message(kind: .controlChange, channel: channel, number: d1, value: d2)
        case 0xC: return Message(kind: .programChange, channel: channel, number: d1, value: 0)
        default: return nil
        }
    }

    /// Words in a UMP message of this type.
    nonisolated static func umpWords(_ type: UInt32) -> Int {
        switch type {
        case 0x0, 0x1, 0x2, 0x6, 0x7: return 1
        case 0x3, 0x4, 0x8, 0x9, 0xA: return 2
        case 0xB, 0xC: return 3
        default: return 4
        }
    }

    // MARK: Endpoints

    nonisolated static func sources() -> [MIDIEndpointRef] {
        (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.filter { $0 != 0 }
    }

    nonisolated static func destinations() -> [MIDIEndpointRef] {
        (0..<MIDIGetNumberOfDestinations()).map { MIDIGetDestination($0) }.filter { $0 != 0 }
    }

    nonisolated static func string(_ obj: MIDIObjectRef, _ prop: CFString) -> String? {
        var s: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(obj, prop, &s) == noErr, let s else { return nil }
        return s.takeRetainedValue() as String
    }

    nonisolated static func displayName(_ e: MIDIEndpointRef) -> String {
        string(e, kMIDIPropertyDisplayName) ?? string(e, kMIDIPropertyName) ?? "MIDI \(e)"
    }

    /// Matches either the display name ("IAC Driver Bus 1") or the
    /// endpoint's own name ("Bus 1"), ignoring case.
    nonisolated static func endpoint(_ e: MIDIEndpointRef, isNamed name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        for candidate in [string(e, kMIDIPropertyDisplayName), string(e, kMIDIPropertyName)] {
            if let c = candidate, c.caseInsensitiveCompare(n) == .orderedSame { return true }
        }
        return false
    }
}
