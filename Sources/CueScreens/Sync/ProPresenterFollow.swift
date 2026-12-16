import Foundation
import Observation

/// Follow ProPresenter: four times a second, ask ProPresenter's API which slide is live (GETs only, nothing
/// in ProPresenter is changed) and put the same song and slide up here when this library has the song. ProPresenter
/// keeps the room; this app's looks decide which of its screens show the slide (a stream output, a stage display).
/// When ProPresenter clears its slide, the slide this app put up for it comes down. See `ProPresenterMirror` for
/// the endpoints and how a slide is chosen.
@MainActor
@Observable
final class ProPresenterFollow {
    static let shared = ProPresenterFollow()

    var status = "Off"
    var following: String?               // "Found In You, slide 3"

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var base: URL?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var last: ProPresenterMirror.Live?
    @ObservationIgnored private var lastText: String?
    @ObservationIgnored private var cache: [String: (p: ProPresenterMirror.Presentation, at: Date)] = [:]
    @ObservationIgnored private var shown: Live.Cue?
    @ObservationIgnored private var warned: String?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var runningWith: String?

    private var settings: ControlSettings { Store.shared.show.control }

    /// Starts or stops to match the settings. Safe to call on every edit.
    func apply() {
        let sig = settings.proPresenterFollow ? settings.proPresenterFollowAddress : nil
        guard sig != runningWith else { return }
        stop()
        guard let sig else { return }
        runningWith = sig
        status = "Looking for ProPresenter"
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated { ProPresenterFollow.shared.poll() }
        }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        base = nil; last = nil; lastText = nil; cache = [:]; shown = nil; runningWith = nil; following = nil
        status = "Off"
    }

    // MARK: Finding ProPresenter

    /// The address to ask: the one set, else ProPresenter on this Mac at the port its own settings name, else any
    /// port its network helper listens on (the port moves between launches). Never this app's own API (that would
    /// follow itself).
    nonisolated static func find(_ address: String) async -> URL? {
        var tries: [URL] = []
        let a = address.trimmingCharacters(in: .whitespaces)
        if !a.isEmpty {
            // Another Mac: host:port, the port ProPresenter shows in its Network settings.
            guard a.contains(":"), let u = URL(string: a.contains("://") ? a : "http://" + a) else { return nil }
            tries.append(u)
        } else {
            if let port = CFPreferencesCopyAppValue("networkPort" as CFString, "com.renewedvision.propresenter" as CFString) as? Int {
                tries.append(URL(string: "http://127.0.0.1:\(port)")!)
            }
            for port in listeningPorts() { tries.append(URL(string: "http://127.0.0.1:\(port)")!) }
        }
        for u in tries {
            if let (d, _) = try? await get(u.appendingPathComponent("version")), let host = ProPresenterMirror.version(d),
               host.contains("ProPresenter"), !host.contains("CueScreens"), !host.contains("Churchfront Screens") { return u }
        }
        return nil
    }

    /// TCP ports ProPresenter's processes listen on (lsof, read only).
    nonisolated static func listeningPorts() -> [Int] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        p.arguments = ["-nP", "-iTCP", "-sTCP:LISTEN", "-c", "ProPresen"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return out.split(separator: "\n").compactMap { line in
            guard let r = line.range(of: #":(\d+) \(LISTEN\)"#, options: .regularExpression) else { return nil }
            return Int(line[r].dropFirst().split(separator: " ")[0])
        }
    }

    nonisolated static func get(_ url: URL) async throws -> (Data, Int) {
        var req = URLRequest(url: url, timeoutInterval: 1.5)
        req.httpMethod = "GET"
        let (d, r) = try await URLSession.shared.data(for: req)
        return (d, (r as? HTTPURLResponse)?.statusCode ?? 0)
    }

    // MARK: Following

    private func poll() {
        guard !busy else { return }
        busy = true
        let address = settings.proPresenterFollowAddress
        Task { @MainActor in
            defer { self.busy = false }
            if self.base == nil {
                guard let b = await Self.find(address) else {
                    self.status = address.isEmpty ? "ProPresenter isn't answering on this Mac (its Settings, Network: Enable Network)"
                        : (address.contains(":") ? "ProPresenter isn't answering at \(address)" : "Add ProPresenter's port: \(address):<port>, from its Network settings")
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    return
                }
                self.base = b
                self.status = "Following ProPresenter at \(b.host ?? ""):\(b.port ?? 0)"
                Live.shared.log("ProPresenter: following \(b.absoluteString)")
            }
            guard let b = self.base else { return }
            do {
                let (d, _) = try await Self.get(b.appendingPathComponent("v1/presentation/slide_index"))
                let (sd, scode) = try await Self.get(b.appendingPathComponent("v1/status/slide"))
                self.failures = 0
                let live = ProPresenterMirror.live(d)
                let text = scode == 204 ? nil : ProPresenterMirror.currentText(sd)
                guard live != self.last || text != self.lastText else { return }
                self.last = live; self.lastText = text
                guard let live else { self.cleared(); return }
                var pres = self.cache[live.uuid].flatMap { Date().timeIntervalSince($0.at) < 30 ? $0.p : nil }
                if pres == nil {
                    let (pd, _) = try await Self.get(b.appendingPathComponent("v1/presentation/\(live.uuid)"))
                    pres = ProPresenterMirror.presentation(pd)
                    if let p = pres { self.cache[live.uuid] = (p, Date()) }
                }
                guard let pp = pres else { return }
                self.show(live, text: text, pp)
            } catch {
                self.failures += 1
                if self.failures >= 8 { self.base = nil; self.status = "Lost ProPresenter; looking again" }
            }
        }
    }

    /// ProPresenter has nothing live: the slide put up for it comes down (anything the operator put up since stays).
    private func cleared() {
        following = nil
        if let s = shown, Live.shared.slide == s { Live.shared.perform(.clear(.slide), source: "ProPresenter") }
        shown = nil
    }

    private func show(_ live: ProPresenterMirror.Live, text: String?, _ pp: ProPresenterMirror.Presentation) {
        let store = Store.shared
        let want = ProPresenterMirror.looseName(pp.name.isEmpty ? live.name : pp.name)
        let inService: [Presentation] = (store.currentPlaylist?.items ?? []).compactMap {
            if case .presentation(let id) = $0.kind { return store.presentation(id) } else { return nil }
        }
        guard let p = (inService + store.presentations).first(where: { ProPresenterMirror.looseName($0.name) == want }) else {
            if warned != pp.name { warned = pp.name; Live.shared.log("ProPresenter: \(pp.name) isn't in this library, so nothing follows it") }
            following = "\(pp.name) (not in this library)"
            return
        }
        guard let slide = ProPresenterMirror.liveSlide(pp, index: live.index, text: text) else { return }
        let list = pp.arrangementChosen ? pp.arranged : pp.flat
        let o = p.ordered()
        let ours = o.map { (group: $0.group.name, slideInGroup: $0.slideIndex, text: $0.slide.plainText) }
        guard let i = ProPresenterMirror.pick(slide, at: min(live.index, max(0, list.count - 1)), of: list.count, in: ours) else {
            following = "\(p.name): no slide like ProPresenter's \(slide.group) \(slide.slideInGroup + 1)"
            return
        }
        following = "\(p.name), \(o[i].group.name) slide \(o[i].slideIndex + 1)"
        let cue = Live.Cue(presentationID: p.id, index: i)
        if Live.shared.slide?.presentationID == p.id && Live.shared.slide?.index == i { shown = Live.shared.slide; return }
        Live.shared.perform(.triggerSlide(presentation: p.id, index: i), source: "ProPresenter")
        shown = Live.shared.slide ?? cue
    }
}
