import AppKit
import Foundation
import Observation

/// CueScreens's side of CueStack's local control channel: reads the
/// show CueStack has open (its lists, cues, what is next and running) a few
/// times a second while the panel is open, and sends GO and the transport.
/// CueStack writes its port and token to
/// ~/Library/Application Support/Cuestack/companion.json while it runs.
@MainActor
@Observable
final class CueStackLink {
    static let shared = CueStackLink()

    struct Cue: Identifiable, Equatable {
        let id: UUID
        var number: String, name: String, depth: Int, group: Bool, armed: Bool, color: String?
    }
    struct Run: Equatable {
        var phase: String, progress: Double?, paused: Bool
        /// When the current part (pre-wait, action, post-wait) began, on this
        /// Mac's clock (`ProcessInfo.systemUptime`), and how long it lasts, so
        /// the bar can move every frame between polls. Nil when open ended.
        var startedAt: Double? = nil
        var length: Double? = nil

        func progress(at now: Double) -> Double? {
            guard !paused, let s = startedAt, let l = length, l > 0 else { return progress }
            return min(1, max(0, (now - s) / l))
        }
    }
    struct CueList: Identifiable, Equatable { let id: UUID; var name: String }

    enum Status: Equatable { case notRunning, starting, noShow, connected }

    private(set) var status: Status = .notRunning
    private(set) var show = ""
    private(set) var lists: [CueList] = []
    private(set) var listID: UUID?
    private(set) var cues: [Cue] = []
    private(set) var nextID: UUID?
    private(set) var currentID: UUID?
    private(set) var runs: [UUID: Run] = [:]
    private(set) var background = false
    private(set) var lastError: String?
    /// True for half a second after a GO, as CueStack's own GO button flashes;
    /// set at once for this panel's GO, and from CueStack's state for a GO
    /// from anywhere else (its window, OSC, MIDI, the web remote).
    private(set) var goFlashing = false
    @ObservationIgnored private var flashToken = 0
    @ObservationIgnored private var remoteFlash = false

    /// The list this panel shows and fires; nil follows CueStack's own.
    var chosenList: UUID? { didSet { rev = nil; Task { await poll() } } }

    @ObservationIgnored private var rev: String?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var users = 0
    @ObservationIgnored private var startedAt: Date?

    static var infoFile: URL {
        // Tests point at a test CueStack's own file, never the real one's.
        if let path = ProcessInfo.processInfo.environment["CUESCREENS_CUESTACK_FILE"] { return URL(fileURLWithPath: path) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cuestack/companion.json")
    }

    // MARK: Polling, only while a panel is on screen

    func attach() {
        users += 1
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            Task { @MainActor in await CueStackLink.shared.poll() }
        }
        Task { await poll() }
    }

    func detach() {
        users = max(0, users - 1)
        if users == 0 { timer?.invalidate(); timer = nil }
    }

    private struct Endpoint { var port: Int; var token: String }

    /// The CueStack this panel is connected to, from its connection file.
    private var runningApp: NSRunningApplication? {
        guard let d = try? Data(contentsOf: Self.infoFile),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let pid = o["pid"] as? Int else { return nil }
        return NSRunningApplication(processIdentifier: pid_t(pid))
    }

    /// Asks CueStack to quit the ordinary way: CueStack still asks first, and
    /// offers to save changes, so nothing is lost by a stray click.
    func quit() {
        guard let app = runningApp ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.churchfront.cuestack").first else { return }
        app.terminate()
    }

    private func endpoint() -> Endpoint? {
        guard let d = try? Data(contentsOf: Self.infoFile),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let port = o["port"] as? Int, let token = o["token"] as? String else { return nil }
        // A file left behind by a CueStack that has quit.
        if let pid = o["pid"] as? Int, kill(pid_t(pid), 0) != 0 { return nil }
        return Endpoint(port: port, token: token)
    }

    private func request(_ method: String, _ path: String, _ body: [String: Any]? = nil, query: [String: String] = [:]) async -> [String: Any]? {
        guard let e = endpoint() else { return nil }
        var comps = URLComponents(string: "http://127.0.0.1:\(e.port)\(path)")!
        if !query.isEmpty { comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var r = URLRequest(url: comps.url!, timeoutInterval: 1.5)
        r.httpMethod = method
        r.setValue(e.token, forHTTPHeaderField: "x-token")
        if let body { r.httpBody = try? JSONSerialization.data(withJSONObject: body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        guard let (data, _) = try? await URLSession.shared.data(for: r) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    func poll() async {
        var q: [String: String] = [:]
        if let l = chosenList { q["list"] = l.uuidString }
        if let rev { q["rev"] = rev }
        guard let s = await request("GET", "/api/state", query: q) else {
            if status == .starting, let t = startedAt, Date().timeIntervalSince(t) < 15 { return }
            if status != .notRunning { reset() }
            return
        }
        apply(s)
    }

    private func reset() {
        status = .notRunning; show = ""; lists = []; cues = []; runs = [:]
        nextID = nil; currentID = nil; rev = nil; background = false
    }

    private func apply(_ s: [String: Any]) {
        let open = s["open"] as? Bool ?? false
        status = open ? .connected : .noShow
        show = s["show"] as? String ?? ""
        background = s["background"] as? Bool ?? false
        let newLists = (s["lists"] as? [[String: Any]] ?? []).compactMap { d -> CueList? in
            guard let id = (d["id"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
            return CueList(id: id, name: d["name"] as? String ?? "")
        }
        if newLists != lists { lists = newLists }
        let l = (s["list"] as? String).flatMap(UUID.init(uuidString:))
        if l != listID { listID = l }
        // A chosen list that has gone away (another show opened): follow CueStack again.
        if let c = chosenList, !lists.contains(where: { $0.id == c }) { chosenList = nil }
        nextID = (s["nextID"] as? String).flatMap(UUID.init(uuidString:))
        currentID = (s["currentID"] as? String).flatMap(UUID.init(uuidString:))
        if let rows = s["rows"] as? [[String: Any]] {
            cues = rows.compactMap { d in
                guard let id = (d["id"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
                return Cue(id: id, number: d["number"] as? String ?? "", name: d["name"] as? String ?? "",
                           depth: d["depth"] as? Int ?? 0, group: d["group"] as? Bool ?? false,
                           armed: d["armed"] as? Bool ?? true, color: d["color"] as? String)
            }
        }
        if !open { cues = [] }
        rev = s["rev"] as? String
        var r: [UUID: Run] = [:]
        let now = ProcessInfo.processInfo.systemUptime
        for d in s["runs"] as? [[String: Any]] ?? [] {
            guard let id = (d["cue"] as? String).flatMap(UUID.init(uuidString:)) else { continue }
            var run = Run(phase: d["phase"] as? String ?? "", progress: d["progress"] as? Double, paused: d["paused"] as? Bool ?? false)
            if let e = d["elapsed"] as? Double, let l = d["length"] as? Double {
                run.length = l
                run.startedAt = now - e
                // Keep the running clock when this poll only differs by network
                // jitter, so the bar never steps back.
                if let old = runs[id], old.phase == run.phase, old.length == l, !old.paused, !run.paused,
                   let o = old.startedAt, abs(o - (now - e)) < 0.08 { run.startedAt = o }
            }
            r[id] = run
        }
        if r != runs { runs = r }
        let remote = s["goFlash"] as? Bool ?? false
        if remote && !remoteFlash && !goFlashing { flash() }
        remoteFlash = remote
    }

    private func flash() {
        flashToken += 1
        let token = flashToken
        goFlashing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if CueStackLink.shared.flashToken == token { CueStackLink.shared.goFlashing = false }
        }
    }

    // MARK: Commands

    private func send(_ path: String, _ body: [String: Any] = [:]) {
        Task {
            var b = body
            if let l = chosenList ?? listID, b["list"] == nil { b["list"] = l.uuidString }
            let result = await request("POST", path, b)
            lastError = result?["error"] as? String
            await poll()
        }
    }

    func go() {
        guard nextID != nil else { return }
        flash()
        remoteFlash = true          // CueStack will report this GO's flash too; don't flash twice
        send("/api/go")
    }
    func clearCurrent() { send("/api/clear-current") }
    func setNext(_ id: UUID) { send("/api/playhead", ["cue": id.uuidString]) }
    func start(_ id: UUID) { send("/api/start", ["cue": id.uuidString]) }
    func stop(_ id: UUID) { send("/api/stop", ["cue": id.uuidString]) }
    func stopAll() { send("/api/stop-all") }
    func pauseAll() { send("/api/pause-all") }
    func resumeAll() { send("/api/resume-all") }
    func reveal() { send("/api/reveal") }
    func runInBackground() { send("/api/background") }

    // MARK: Starting CueStack

    /// CueStack, preferring the copy in Applications when there is more than one.
    static var appURL: URL? {
        let all = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: "com.churchfront.cuestack")
        return all.first { $0.path.hasPrefix("/Applications/") } ?? all.first
    }

    /// Opens CueStack with its last show, in the background, for this panel.
    func launch() {
        guard let url = Self.appURL else { lastError = "Churchfront Cues isn't installed on this Mac."; return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.arguments = ["--background"]
        status = .starting
        startedAt = Date()
        lastError = nil
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            if let error { Task { @MainActor in CueStackLink.shared.lastError = error.localizedDescription; CueStackLink.shared.status = .notRunning } }
        }
    }
}
