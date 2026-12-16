import Foundation
import Observation

/// Starts and restarts every way in: MIDI, RossTalk, TCP, UDP, OSC and HTTP,
/// per the show's control settings.
@MainActor
@Observable
final class ControlServices {
    static let shared = ControlServices()

    /// Service name ("MIDI", "RossTalk", "TCP", "UDP", "OSC", "HTTP") to
    /// "Listening on 7788", "Off" or the error.
    var status: [String: String] = [:]
    static let serviceNames = ["MIDI", "RossTalk", "TCP", "UDP", "OSC", "HTTP", "Presentation API", "Merlin"]
    /// The last text commands in from any service, newest last, for Setup's Network page.
    struct Command: Identifiable { let id = UUID(); let at: Date; let source: String; let text: String; let ok: Bool }
    var recent: [Command] = []
    func note(_ text: String, source: String, ok: Bool) {
        recent.append(Command(at: Date(), source: source, text: text, ok: ok))
        if recent.count > 60 { recent.removeFirst(recent.count - 60) }
    }

    @ObservationIgnored private let rossTalk = RossTalk.makeServer()
    @ObservationIgnored private let tcp = NetworkControl.makeTCPServer()
    @ObservationIgnored private let udp = NetworkControl.makeUDPServer()
    @ObservationIgnored private let osc = NetworkControl.makeOSCServer()
    @ObservationIgnored private let http = HTTPServer(name: "HTTP")
    @ObservationIgnored private let presentationAPI: HTTPServer = { let s = HTTPServer(name: "Presentation API"); s.compatAPI = true; return s }()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var running: ControlSettings? = nil

    /// Starts everything enabled. Safe to call more than once.
    func start() {
        guard !started else { return }
        started = true
        apply(Store.shared.show.control)
    }

    /// Stops everything and starts it again with the current settings.
    func restart() {
        started = true
        stopAll()
        apply(Store.shared.show.control)
    }

    /// Restarts only what changed since the last start. For a settings UI
    /// that calls it on every edit.
    func settingsChanged() {
        guard started else { return }
        let new = Store.shared.show.control
        guard let old = running else { apply(new); return }
        NetAccess.update(new)
        if old.allowRemoteControl != new.allowRemoteControl || old.allowedHosts != new.allowedHosts {
            // Narrowing who may connect also ends sessions that are already open.
            for s in [rossTalk, tcp, udp, osc, http, presentationAPI] as [NetServer] { s.revalidate() }
            PlaybackSync.shared.revalidate()
            DirectorFeed.shared.revalidate()
        }
        if old.midiEnabled != new.midiEnabled || old.midiSources != new.midiSources {
            new.midiEnabled ? startMIDI() : stopMIDI()
        }
        if old.rossTalkEnabled != new.rossTalkEnabled || old.rossTalkPort != new.rossTalkPort {
            toggle(rossTalk, new.rossTalkEnabled, new.rossTalkPort, udp: false)
        }
        if old.tcpEnabled != new.tcpEnabled || old.tcpPort != new.tcpPort {
            toggle(tcp, new.tcpEnabled, new.tcpPort, udp: false)
        }
        if old.udpEnabled != new.udpEnabled || old.udpPort != new.udpPort {
            toggle(udp, new.udpEnabled, new.udpPort, udp: true)
        }
        if old.oscEnabled != new.oscEnabled || old.oscPort != new.oscPort {
            toggle(osc, new.oscEnabled, new.oscPort, udp: true)
        }
        if old.httpEnabled != new.httpEnabled || old.httpPort != new.httpPort {
            toggle(http, new.httpEnabled, new.httpPort, udp: false)
        }
        if old.proPresenterAPIEnabled != new.proPresenterAPIEnabled || old.proPresenterAPIPort != new.proPresenterAPIPort {
            toggle(presentationAPI, new.proPresenterAPIEnabled, new.proPresenterAPIPort, udp: false)
        }
        if old.syncEnabled != new.syncEnabled || old.syncPort != new.syncPort { PlaybackSync.shared.start() }
        MerlinBridge.shared.apply(new)   // cheap when unchanged; also re-judges open Merlin lines
        GuideInput.shared.apply()
        VocalFollow.shared.apply()
        ProPresenterFollow.shared.apply()
        running = new
    }

    func stopAll() {
        for s in [rossTalk, tcp, udp, osc, http, presentationAPI] as [NetServer] { s.stop() }
        stopMIDI()
        PlaybackSync.shared.stop()
        MerlinBridge.shared.stop()
        GuideInput.shared.stop()
        VocalFollow.shared.stop()
        ProPresenterFollow.shared.stop()
        running = nil
    }

    private func apply(_ c: ControlSettings) {
        NetAccess.update(c)
        if c.midiEnabled { startMIDI() } else { stopMIDI() }
        toggle(rossTalk, c.rossTalkEnabled, c.rossTalkPort, udp: false)
        toggle(tcp, c.tcpEnabled, c.tcpPort, udp: false)
        toggle(udp, c.udpEnabled, c.udpPort, udp: true)
        toggle(osc, c.oscEnabled, c.oscPort, udp: true)
        toggle(http, c.httpEnabled, c.httpPort, udp: false)
        toggle(presentationAPI, c.proPresenterAPIEnabled, c.proPresenterAPIPort, udp: false)
        MerlinBridge.shared.apply(c)
        PlaybackSync.shared.start()
        GuideInput.shared.apply()
        VocalFollow.shared.apply()
        ProPresenterFollow.shared.apply()
        running = c
    }

    private func toggle(_ s: NetServer, _ enabled: Bool, _ port: Int, udp: Bool) {
        if enabled {
            status[s.name] = "Starting on \(port)"
            s.start(port: port, udp: udp)
        } else {
            s.stop()
        }
    }

    private func startMIDI() {
        let m = MIDIService.shared
        m.start()
        status["MIDI"] = m.status
        if m.status.hasPrefix("Listening") { Live.shared.log("MIDI: \(m.status.lowercased())") }
    }

    private func stopMIDI() {
        MIDIService.shared.stop()
        status["MIDI"] = "Off"
    }

    func setStatus(_ name: String, _ value: String) {
        status[name] = value
    }

    /// The remote's address, for showing in settings.
    var remoteURL: String? {
        let c = Store.shared.show.control
        guard c.httpEnabled else { return nil }
        let host = ProcessInfo.processInfo.hostName
        return "http://\(host):\(c.httpPort)/"
    }
}
