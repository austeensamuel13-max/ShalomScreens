import AppKit
import Darwin
import Foundation

// The screens engine. CueScreens started with `--screens-engine` draws every output:
// display windows, Blackmagic, NDI and the CueLights share, and plays the sound. It has no
// window of its own and no Dock icon. It loads the same library, never saves it, and
// mirrors what the app has live, so if the app crashes the screens hold: slides stay up,
// videos keep playing, timers keep counting, and the engine opens the app again, which
// picks up where the screens are. A guard (`--screens-guard`) starts the engine again if
// it ever stops on its own. Quit (Command-Q) stops both, as in CueLights; Relaunch
// (Option-Command-Q) restarts only the app while the screens hold.
//
// The app keeps everything else: remotes, Director, the assistant, slide actions, auto
// advance. Those pause for the few seconds the app takes to come back.

enum EnginePaths {
    /// CUESCREENS_ENGINE_DIR gives a test run its own engine, leaving one already running alone.
    static let dir: URL = {
        let u = ProcessInfo.processInfo.environment["CUESCREENS_ENGINE_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("CueScreens Engine")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static var socket: String { dir.appendingPathComponent("engine.sock").path }
    static var logFile: URL { dir.appendingPathComponent("engine.log") }
}

func engineLog(_ s: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) [\(getpid())] \(s)\n"
    if let h = try? FileHandle(forWritingTo: EnginePaths.logFile) {
        h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
    } else {
        try? Data(line.utf8).write(to: EnginePaths.logFile)
    }
}

/// Everything the screens draw from `Live`, as the app has it.
struct ScreensState: Codable, Equatable {
    var slide: Live.Cue?
    var announcement: Live.Cue?
    var media: MediaRef?
    var canvasMedia: [UUID: MediaRef] = [:]
    var audio: MediaRef?
    var props: [UUID] = []
    var message: Live.LiveMessage?
    var stageMessage: String?
    var logo = false
    var slideTransition = Transition(kind: .dissolve, duration: 0.4)
    var mediaTransition = Transition(kind: .dissolve, duration: 0.6)
    var announceTransition = Transition(kind: .dissolve, duration: 0.4)
    var timers: [UUID: Live.TimerRun] = [:]
    var showScreens = true
    var stageLayouts: [UUID: UUID] = [:]
    var focusPresentationID: UUID?
    var focusPlaylistID: UUID?
    var focusItemIndex: Int?
    var lookID: UUID?

    @MainActor init(_ live: Live) {
        slide = live.slide; announcement = live.announcement
        media = live.media; canvasMedia = live.canvasMedia; audio = live.audio
        props = live.props.sorted { $0.uuidString < $1.uuidString }
        message = live.message; stageMessage = live.stageMessage; logo = live.logo
        slideTransition = live.slideTransitionNow; mediaTransition = live.mediaTransitionNow; announceTransition = live.announceTransitionNow
        timers = live.timers; showScreens = live.showScreens; stageLayouts = live.stageLayouts
        focusPresentationID = live.focusPresentationID; focusPlaylistID = live.focusPlaylistID; focusItemIndex = live.focusItemIndex
        lookID = live.store.show.lookID
    }

    /// Something is on a layer.
    var showsAnything: Bool { slide != nil || announcement != nil || media != nil || !props.isEmpty || message != nil || logo || audio != nil }

    /// Makes `live` show this. Nothing a slide fires (macros, MIDI, Lightkey cues) runs
    /// again: only the layers change, each with the transition the app used.
    @MainActor func apply(to live: Live) {
        live.slideTransitionNow = slideTransition
        live.announceTransitionNow = announceTransition
        if live.slide != slide { live.slide = slide }
        if live.announcement != announcement { live.announcement = announcement }
        if let m = media {
            live.playMedia(m, transition: mediaTransition)     // the same file keeps playing
        } else if live.media != nil {
            live.mediaTransitionNow = mediaTransition
            live.stopMedia()
        }
        for (c, m) in canvasMedia where !(live.canvasMedia[c]?.showsSame(as: m) ?? false) {
            live.perform(.canvasMedia(canvas: c, media: m), source: "engine")
        }
        for c in live.canvasMedia.keys where canvasMedia[c] == nil {
            live.perform(.canvasMedia(canvas: c, media: nil), source: "engine")
        }
        if audio?.id != live.audio?.id || (audio == nil) != (live.audio == nil) {
            if let a = audio { live.playMedia(a) } else { live.stopAudio() }
        }
        let p = Set(props)
        if live.props != p { live.props = p }
        if live.message != message { live.message = message }
        if live.stageMessage != stageMessage { live.stageMessage = stageMessage }
        if live.logo != logo { live.logo = logo }
        if live.timers != timers { live.timers = timers }
        if live.stageLayouts != stageLayouts { live.stageLayouts = stageLayouts }
        live.focusPresentationID = focusPresentationID; live.focusPlaylistID = focusPlaylistID; live.focusItemIndex = focusItemIndex
        if let lookID, live.store.show.lookID != lookID, live.store.look(lookID) != nil {
            // The engine's copy of the show only: the app saves its own.
            var s = live.store.show; s.lookID = lookID; live.store.adoptShow(s)
        }
        if live.showScreens != showScreens { live.showScreens = showScreens; OutputWindows.shared.sync() }
    }
}

// MARK: - Lines over a local socket: one JSON object per line, one reply per line

private func socketAddress(_ path: String) -> sockaddr_un {
    var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &a.sun_path) { p in _ = path.utf8CString.withUnsafeBytes { memcpy(p.baseAddress!, $0.baseAddress!, min(p.count - 1, $0.count)) } }
    return a
}

/// This build: the executable's modification time. The engine is the same executable, so
/// an engine left running by an earlier build is told apart and replaced.
let engineBuildID: String = {
    let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
    let d = (try? FileManager.default.attributesOfItem(atPath: exe))?[.modificationDate] as? Date
    return String(Int(d?.timeIntervalSince1970 ?? 0))
}()

// MARK: - The engine

@MainActor
final class ScreensEngine: NSObject, NSApplicationDelegate {
    static let shared = ScreensEngine()
    private var listenFD: Int32 = -1
    private var received = false
    private var clients = 0
    private var appGone: DispatchWorkItem?
    /// Set by the app's "bye": it is restarting on purpose and comes back by itself.
    private var expectingReturn = false

    /// `--screens-engine`: no window, no Dock icon, the outputs only.
    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        signal(SIGTERM) { _ in _exit(0) }
        Store.readOnly = true
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = MainActor.assumeIsolated { ScreensEngine.shared }
        app.run()
        exit(0)
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        guard startServer() else { engineLog("the screens engine could not open its socket, or another is running; this one stops"); exit(0) }
        _ = Store.shared
        OutputWindows.shared.sync()
        engineLog("screens engine running for \(Store.shared.root.path)")
    }

    /// Someone opened CueScreens while only the engine runs (after a crash, before the app
    /// came back): macOS hands the open to this process, so it starts the app.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if clients == 0 { openApp(reason: "opened from the Dock or Finder") }
        return false
    }

    func applicationWillTerminate(_ note: Notification) {
        DeckLinkOutputs.shared.closeAll()
        LightsShareOutputs.shared.closeAll()
        unlink(EnginePaths.socket)
    }

    private func openApp(reason: String) {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else { engineLog("not in an app bundle; not reopening the app (\(reason))"); return }
        engineLog("opening Churchfront Screens again: \(reason)")
        let c = NSWorkspace.OpenConfiguration()
        c.createsNewApplicationInstance = true          // this process is CueScreens too; a plain open would only wake it
        c.activates = true
        // The same library and engine folder the app had (they came to the engine from it).
        c.environment = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("CUESCREENS_") }
        NSWorkspace.shared.openApplication(at: bundle, configuration: c) { _, e in
            if let e { engineLog("could not reopen Churchfront Screens: \(e.localizedDescription)") }
        }
    }

    private func startServer() -> Bool {
        let path = EnginePaths.socket
        if ScreensEngineLink.ping() { return false }
        guard path.utf8.count < 104 else { engineLog("socket path too long: \(path)"); return false }
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        var a = socketAddress(path)
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0, listen(fd, 8) == 0 else { engineLog("could not open the socket (errno \(errno))"); return false }
        chmod(path, 0o600)
        listenFD = fd
        Thread {
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { continue }
                Thread { ScreensEngine.serve(c) }.start()
            }
        }.start()
        return true
    }

    nonisolated private static func serve(_ c: Int32) {
        var buf = [UInt8](), chunk = [UInt8](repeating: 0, count: 1 << 20)
        var isApp = false
        defer {
            close(c)
            if isApp { DispatchQueue.main.async { MainActor.assumeIsolated { ScreensEngine.shared.appDisconnected() } } }
        }
        while true {
            let n = read(c, &chunk, chunk.count)
            if n <= 0 { return }
            buf += chunk[0..<n]
            while let nl = buf.firstIndex(of: 10) {
                let line = Data(buf[0..<nl]); buf.removeSubrange(0...nl)
                guard let req = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                if req["op"] as? String == "app" { isApp = true }
                var reply: [String: Any] = [:]
                DispatchQueue.main.sync { MainActor.assumeIsolated { reply = ScreensEngine.shared.handle(req) } }
                var out = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
                out.append(10)
                let w = out.withUnsafeBytes { write(c, $0.baseAddress!, out.count) }
                if w < 0 { return }
                if req["op"] as? String == "quit" {
                    DispatchQueue.main.async { engineLog("asked to stop"); exit(0) }
                }
            }
        }
    }

    private func appDisconnected() {
        clients = max(0, clients - 1)
        guard clients == 0 else { return }
        if expectingReturn { expectingReturn = false; engineLog("the app is restarting; the screens hold"); return }
        // A crash: the screens hold, and the app comes back in a moment.
        engineLog("the app went away without saying goodbye; the screens hold")
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { if self?.clients == 0 { self?.openApp(reason: "it stopped unexpectedly") } }
        }
        appGone = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)
    }

    private func decode<T: Decodable>(_ t: T.Type, _ any: Any?) -> T? {
        guard let s = any as? String, let d = s.data(using: .utf8) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(t, from: d)
    }

    func handle(_ r: [String: Any]) -> [String: Any] {
        let live = Live.shared
        switch r["op"] as? String {
        case "hello":
            return ["build": engineBuildID, "library": Store.shared.root.path, "pid": Int(getpid())]
        case "app":
            // The app, connecting. Its state follows, or it takes the engine's.
            clients += 1
            appGone?.cancel(); appGone = nil
            expectingReturn = false
            var reply: [String: Any] = ["build": engineBuildID, "received": received, "library": Store.shared.root.path]
            if received, let d = try? Self.encoder.encode(ScreensState(live)) { reply["state"] = String(decoding: d, as: UTF8.self) }
            return reply
        case "state":
            guard let s = decode(ScreensState.self, r["body"]) else { return ["ok": false] }
            received = true
            s.apply(to: live)
            return ["ok": true]
        case "presentation":
            if let p = decode(Presentation.self, r["body"]) { Store.shared.adopt(p) }
            return ["ok": true]
        case "deleted":
            if let s = r["id"] as? String, let id = UUID(uuidString: s) { Store.shared.adoptDelete(id) }
            return ["ok": true]
        case "show":
            if let s = decode(ShowConfig.self, r["body"]) {
                let screensChanged = s.screens != Store.shared.show.screens
                Store.shared.adoptShow(s)
                if screensChanged { OutputWindows.shared.sync() }
            }
            return ["ok": true]
        case "reload":
            Store.shared.load()
            OutputWindows.shared.sync()
            return ["ok": true]
        case "bye":
            expectingReturn = true                  // Relaunch: the app comes back by itself
            return ["ok": true]
        case "describe":
            // For tests and the support file: what the screens show.
            let p = live.presentation(for: live.slide)
            return ["slide": p.map { "\($0.name) #\((live.slide?.index ?? 0) + 1)" } ?? "", "text": live.currentSlide?.slide.plainText ?? "",
                    "media": live.media?.name ?? "", "outputs": OutputWindows.shared.activeCount, "showScreens": live.showScreens,
                    "received": received, "pid": Int(getpid())]
        case "quit":
            return ["ok": true]
        default:
            return ["error": "unknown"]
        }
    }

    static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
}

/// `--screens-guard`: starts the engine and starts it again at once if it ever stops on its
/// own. A clean stop (the app's Quit) ends the guard too. A crash loop backs off.
func runScreensGuard() -> Never {
    signal(SIGPIPE, SIG_IGN)
    let exe = CommandLine.arguments[0]
    let argv = [exe, "--screens-engine"]
    var quick = 0
    while true {
        let started = Date()
        var fa = posix_spawn_file_actions_t(nil as OpaquePointer?)
        posix_spawn_file_actions_init(&fa)
        posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0)
        var pid: pid_t = 0
        let cargs = argv.map { strdup($0) } + [nil]
        let rc = posix_spawn(&pid, exe, &fa, nil, cargs, environ)
        cargs.forEach { free($0) }; posix_spawn_file_actions_destroy(&fa)
        if rc != 0 { engineLog("guard could not start the engine (\(rc))"); sleep(1); continue }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        let code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : -1
        if code == 0 { exit(0) }
        engineLog("screens engine stopped unexpectedly (\((status & 0x7f) != 0 ? "signal \(status & 0x7f)" : "exit \(code)")); starting it again")
        quick = Date().timeIntervalSince(started) < 5 ? quick + 1 : 0
        usleep(quick > 3 ? 2_000_000 : 100_000)
    }
}

// MARK: - The app's side

@MainActor
final class ScreensEngineLink {
    static let shared = ScreensEngineLink()

    /// True while the engine draws the outputs: the app's own outputs stay closed and its
    /// previews make no sound. Read from any thread.
    nonisolated(unsafe) static var outputsElsewhere = false

    /// Off for test runs (CUESCREENS_*TEST, CUESCREENS_TOOLTEST) and CUESCREENS_NO_ENGINE,
    /// unless CUESCREENS_ENGINE asks for it.
    static var enabled: Bool {
        // Off: the engine held the operator's only display and Command-1 could not take the
        // screens down. The app draws its own outputs again; the engine runs only when asked for by name.
        ProcessInfo.processInfo.environment["CUESCREENS_ENGINE"] != nil
    }

    private(set) var connected = false
    nonisolated(unsafe) private var fd: Int32 = -1        // guarded by ioLock
    private let ioLock = NSLock()
    private let io = DispatchQueue(label: "cuescreens.engine.link")
    private var lastSent: ScreensState?
    private var everConnected = false
    private var pending = Set<UUID>(), pendingDeleted = Set<UUID>(), pendingShow = false, flushQueued = false
    private var failures = 0, lastSpawn = Date.distantPast
    /// Set when the app is only restarting (Relaunch): quitting then leaves the screens up.
    static var keepOnQuit = false

    static func ping() -> Bool {
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        defer { close(s) }
        var a = socketAddress(EnginePaths.socket)
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0 else { return false }
        return Self.exchange(s, ["op": "hello"]) != nil
    }

    nonisolated private static func exchange(_ fd: Int32, _ r: [String: Any]) -> [String: Any]? {
        guard var d = try? JSONSerialization.data(withJSONObject: r) else { return nil }
        d.append(10)
        let w = d.withUnsafeBytes { write(fd, $0.baseAddress!, d.count) }
        guard w == d.count else { return nil }
        var buf = [UInt8](), chunk = [UInt8](repeating: 0, count: 65536)
        while !buf.contains(10) {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { return nil }
            buf += chunk[0..<n]
        }
        return (try? JSONSerialization.jsonObject(with: Data(buf[0..<buf.firstIndex(of: 10)!]))) as? [String: Any]
    }

    /// One request, one reply, off the main thread. Nil when the engine isn't there.
    nonisolated private func request(_ r: [String: Any]) -> [String: Any]? {
        ioLock.lock(); defer { ioLock.unlock() }
        guard fd >= 0 else { return nil }
        if let reply = Self.exchange(fd, r) { return reply }
        close(fd); fd = -1
        return nil
    }

    private func connectSocket() -> Bool {
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        var a = socketAddress(EnginePaths.socket)
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        if ok != 0 { close(s); return false }
        ioLock.lock(); fd = s; ioLock.unlock()
        return true
    }

    /// Called once at launch, before the outputs open: the app's outputs stay closed while
    /// it finds (or starts) the engine. If no engine answers within four seconds, the app
    /// draws the outputs itself, as before.
    func start() {
        // An engine left running by an earlier copy would keep the screens: stop it (guards first).
        guard Self.enabled else { DispatchQueue.global(qos: .userInitiated).async { Self.stopStragglers() }; return }
        Self.outputsElsewhere = true
        AudioDeck.shared.silenced = true
        Store.changed = { [weak self] c in MainActor.assumeIsolated { self?.note(c) } }
        tick()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.connected else { return }
                Live.shared.log("The screens engine didn't start, so this window draws the screens itself.")
                self.useOwnOutputs(true)
            }
        }
    }

    private func useOwnOutputs(_ own: Bool) {
        guard Self.outputsElsewhere == own else { return }
        Self.outputsElsewhere = !own
        AudioDeck.shared.silenced = !own
        OutputWindows.shared.sync(force: true)
    }

    /// Keeps the connection: every half second while disconnected, starting the engine when
    /// it isn't there.
    private func tick() {
        if !connected { attach() } else {
            // A heartbeat: an engine that died (and was started again by its guard) is noticed
            // within a second, and the new one gets the live state.
            io.async { [weak self] in
                guard let self else { return }
                if self.request(["op": "hello"]) == nil { DispatchQueue.main.async { MainActor.assumeIsolated { self.lost() } } }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (connected ? 1 : 0.5)) { [weak self] in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func attach() {
        guard connectSocket(), let hello = request(["op": "app"]) else {
            failures += 1
            if failures >= 2, Date().timeIntervalSince(lastSpawn) > 4 { lastSpawn = Date(); Self.launch() }
            return
        }
        // An engine still on another library (the library was moved or another opened) is replaced too.
        let otherLibrary = (hello["library"] as? String).map { $0 != Store.shared.root.path } ?? false
        if hello["build"] as? String != engineBuildID || otherLibrary {
            engineLog(otherLibrary ? "the running engine has another library; replacing it" : "the running engine is from another build; replacing it")
            _ = request(["op": "quit"])
            ioLock.lock(); if fd >= 0 { close(fd) }; fd = -1; ioLock.unlock()
            return
        }
        failures = 0
        connected = true
        // A fresh app takes what the screens show (after a crash or a Relaunch). Otherwise
        // (the engine restarted) the engine takes the app's.
        if !everConnected, hello["received"] as? Bool == true, let st = hello["state"] as? String,
           let d = st.data(using: .utf8), let s = try? { let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601; return dec }().decode(ScreensState.self, from: d) {
            s.apply(to: Live.shared)
            Live.shared.log("Picked up where the screens are")
        }
        everConnected = true
        Store.shared.saveNow()
        _ = request(["op": "reload"])
        lastSent = nil
        useOwnOutputs(false)
        watch()
    }

    private func lost() {
        guard connected else { return }
        connected = false
        Live.shared.log("Lost the screens engine; starting it again")
    }

    /// Sends the live state whenever anything the screens draw changes.
    private func watch() {
        guard connected else { return }
        let s = withObservationTracking { ScreensState(Live.shared) } onChange: {
            DispatchQueue.main.async { MainActor.assumeIsolated { ScreensEngineLink.shared.watch() } }
        }
        guard s != lastSent, let d = try? ScreensEngine.encoder.encode(s) else { return }
        lastSent = s
        send(["op": "state", "body": String(decoding: d, as: UTF8.self)])
    }

    private func send(_ r: [String: Any]) {
        io.async { [weak self] in
            guard let self else { return }
            if self.request(r) == nil { DispatchQueue.main.async { MainActor.assumeIsolated { self.lost() } } }
        }
    }

    /// Library edits go across as they happen, gathered once per pass of the run loop.
    private func note(_ c: Store.Change) {
        switch c {
        case .presentation(let id): pending.insert(id)
        case .deleted(let id): pendingDeleted.insert(id)
        case .show: pendingShow = true
        }
        guard !flushQueued else { return }
        flushQueued = true
        DispatchQueue.main.async { MainActor.assumeIsolated { self.flush() } }
    }

    private func flush() {
        flushQueued = false
        guard connected else { pending = []; pendingDeleted = []; pendingShow = false; return }
        let store = Store.shared
        for id in pending { if let p = store.presentation(id), let d = try? ScreensEngine.encoder.encode(p) { send(["op": "presentation", "body": String(decoding: d, as: UTF8.self)]) } }
        for id in pendingDeleted { send(["op": "deleted", "id": id.uuidString]) }
        if pendingShow, let d = try? ScreensEngine.encoder.encode(store.show) { send(["op": "show", "body": String(decoding: d, as: UTF8.self)]) }
        pending = []; pendingDeleted = []; pendingShow = false
    }

    /// What the engine shows, for tests.
    func describe() -> [String: Any] { request(["op": "describe"]) ?? ["error": "no engine"] }

    // MARK: Starting and stopping

    /// Starts the guard (which starts the engine) in its own session, so both outlive the app.
    static func launch() {
        let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let argv = [exe, "--screens-guard"]
        var attr = posix_spawnattr_t(nil as OpaquePointer?)
        posix_spawnattr_init(&attr)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
        var fa = posix_spawn_file_actions_t(nil as OpaquePointer?)
        posix_spawn_file_actions_init(&fa)
        posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0)
        var pid: pid_t = 0
        let cargs = argv.map { strdup($0) } + [nil]
        let rc = posix_spawn(&pid, exe, &fa, &attr, cargs, environ)
        cargs.forEach { free($0) }
        posix_spawn_file_actions_destroy(&fa); posix_spawnattr_destroy(&attr)
        engineLog(rc == 0 ? "app started the screens guard (pid \(pid))" : "app could not start the screens guard (\(rc))")
    }

    /// Quit (Command-Q): the engine and its guard stop too, so the screens go dark and
    /// nothing is left holding the displays or the Blackmagic card. Relaunch skips this.
    func quitAll() {
        guard Self.enabled else { return }
        if Self.keepOnQuit {
            _ = request(["op": "bye"])
            return
        }
        _ = request(["op": "quit"])
        ioLock.lock(); if fd >= 0 { close(fd) }; fd = -1; ioLock.unlock()
        Self.stopStragglers()
    }

    /// Any guard or engine of this executable still running (one from an earlier build, or
    /// one that didn't answer): guards first, so nothing starts the engine again. Up to 3 s.
    static func stopStragglers() {
        let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
        func running() -> [(pid_t, Bool)] {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-axww", "-o", "pid=,command="]
            let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return [] }
            let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            return String(decoding: d, as: UTF8.self).split(separator: "\n").compactMap { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                guard let sp = t.firstIndex(of: " "), let pid = pid_t(t[..<sp]) else { return nil }
                let cmd = String(t[sp...]).trimmingCharacters(in: .whitespaces)
                guard cmd.hasPrefix(exe + " ") else { return nil }
                if cmd.hasSuffix(" --screens-guard") { return (pid, true) }
                if cmd.hasSuffix(" --screens-engine") { return (pid, false) }
                return nil
            }
        }
        let until = Date().addingTimeInterval(3)
        Thread.sleep(forTimeInterval: 0.3)
        while true {
            let left = running()
            if left.isEmpty { engineLog("screens engine stopped"); return }
            if Date() > until { engineLog("screens engine still running after quit: \(left.map { $0.0 })"); return }
            let guards = left.filter { $0.1 }
            for (pid, _) in guards.isEmpty ? left : guards { kill(pid, SIGTERM) }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    /// Relaunch (Option-Command-Q): restarts the app; the screens hold through it. A shell
    /// in its own session opens the new copy a moment after this one has gone.
    static func relaunch() {
        let bundle = Bundle.main.bundleURL
        let envArgs = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("CUESCREENS_") }
            .map { "--env '\($0.key)=\($0.value)'" }.joined(separator: " ")
        let target = bundle.pathExtension == "app" ? "/usr/bin/open -n \(envArgs) '\(bundle.path)'" : "'\(CommandLine.arguments[0])'"
        let argv = ["/bin/sh", "-c", "sleep 1; \(target)"]
        var attr = posix_spawnattr_t(nil as OpaquePointer?)
        posix_spawnattr_init(&attr)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
        var pid: pid_t = 0
        let cargs = argv.map { strdup($0) } + [nil]
        posix_spawn(&pid, "/bin/sh", nil, &attr, cargs, environ)
        cargs.forEach { free($0) }
        posix_spawnattr_destroy(&attr)
        keepOnQuit = true
        relaunching = true
        NSApp.terminate(nil)
    }
    nonisolated(unsafe) static var relaunching = false
}
