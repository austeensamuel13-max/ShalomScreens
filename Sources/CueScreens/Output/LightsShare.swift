import AppKit
import Foundation
import CoreVideo
import Darwin

/// Share with CueLights: a screen's picture handed to CueLights on this Mac, frame by
/// frame, through shared memory: no network, no copy loss, well under a frame of delay. "Words only" is the
/// keyed picture (slides over transparency, no media); "full" is the whole screen, which CueLights shows on its LED
/// walls in the 3D room and follows with the lights' colour.
///
/// The file is the agreed Churchfront frame share format, read by CueLights's VideoIn.swift:
/// 64 byte header (magic "CFFS", version 1, width, height, stride, flags bit 0 = premultiplied alpha,
/// a sequence number that is odd while a frame is being written, the time, the writer's pid), then BGRA rows.
final class FrameShareWriter: FrameSink, @unchecked Sendable {
    static var folder: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Churchfront Frame Share")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func path(for name: String) -> URL {
        let safe = name.map { "/:\\".contains($0) ? "-" : $0 }
        return folder.appendingPathComponent(String(safe) + ".frame")
    }

    private let lock = NSLock()
    private let url: URL
    private let premultiplied: Bool
    private var fd: Int32 = -1
    private var map: UnsafeMutableRawPointer?
    private var mapSize = 0
    private var size = (0, 0, 0)
    private var seq: UInt64 = 0
    private var checked = Date.distantPast

    init(name: String, premultiplied: Bool) { url = Self.path(for: name); self.premultiplied = premultiplied }

    private func open(width: Int, height: Int, stride: Int) -> Bool {
        closeMap()
        fd = Darwin.open(url.path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { return false }
        mapSize = 64 + stride * height
        guard ftruncate(fd, off_t(mapSize)) == 0, let m = mmap(nil, mapSize, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), m != MAP_FAILED else { closeMap(); return false }
        map = m; size = (width, height, stride)
        let h = m.assumingMemoryBound(to: UInt32.self)
        h[0] = 0x53464643                                  // "CFFS"
        h[1] = 1; h[2] = UInt32(width); h[3] = UInt32(height); h[4] = UInt32(stride); h[5] = premultiplied ? 1 : 0
        m.storeBytes(of: getpid(), toByteOffset: 40, as: Int32.self)
        return true
    }

    func deliver(_ buffer: CVPixelBuffer) {
        lock.lock(); defer { lock.unlock() }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), stride = CVPixelBufferGetBytesPerRow(buffer)
        if map == nil || size != (w, h, stride) || !stillOurs() { guard open(width: w, height: h, stride: stride) else { return } }
        guard let map else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        // Sequence lock: odd while the pixels change, even once they are whole. A reader that sees the number change
        // underneath it reads again, so it never shows half of one frame and half of the next.
        let seqPtr = (map + 24).assumingMemoryBound(to: UInt64.self)
        seq = (seq | 1) &+ 2                          // odd
        seqPtr.pointee = seq
        OSMemoryBarrier()
        memcpy(map + 64, base, stride * h)
        (map + 32).storeBytes(of: Date().timeIntervalSince1970, as: Double.self)
        OSMemoryBarrier()
        seq &+= 1                                     // even
        seqPtr.pointee = seq
    }

    /// Once a second: is the file at our path still the one we write? If it was removed or replaced (another copy of
    /// the app quitting, someone clearing the folder), writing on would feed nobody, so the file is made again.
    private func stillOurs() -> Bool {
        guard Date().timeIntervalSince(checked) > 1 else { return true }
        checked = Date()
        var a = stat(), b = stat()
        guard fd >= 0, fstat(fd, &a) == 0, stat(url.path, &b) == 0 else { return false }
        return a.st_ino == b.st_ino && a.st_dev == b.st_dev
    }

    private func closeMap() {
        if let map { munmap(map, mapSize) }
        if fd >= 0 { Darwin.close(fd) }
        map = nil; fd = -1
    }
    private func stillOursNow() -> Bool {
        var a = stat(), b = stat()
        guard fd >= 0, fstat(fd, &a) == 0, stat(url.path, &b) == 0 else { return false }
        return a.st_ino == b.st_ino && a.st_dev == b.st_dev
    }
    func close() {
        lock.lock(); defer { lock.unlock() }
        // A missing file tells CueLights the share has stopped. Only our own file: another copy may have taken the name.
        let ours = stillOursNow()
        closeMap()
        if ours { try? FileManager.default.removeItem(at: url) }
    }
}

@MainActor
final class LightsShareOutputs {
    static let shared = LightsShareOutputs()
    private struct Config: Equatable { var name: String; var words: Bool }
    private final class Output {
        let config: Config, compositor: FrameCompositor, sink: FrameShareWriter
        init(config: Config, compositor: FrameCompositor, sink: FrameShareWriter) { self.config = config; self.compositor = compositor; self.sink = sink }
    }
    private var outputs: [UUID: Output] = [:]
    private(set) var running: [UUID: String] = [:]
    /// The screens last asked for, so CueLights opening or quitting can share them or stop.
    private var asked: [ScreenConfig] = []
    private var watching = false
    static let cueLightsBundleID = "com.churchfront.cuelights"

    /// Whether CueLights is open on this Mac. Only then is anything shared, to keep the load on the computer
    /// down: each shared screen is its own 30 fps render and a full-frame copy, which
    /// with seven screens cost about an eighth of a core and GPU time with no one reading.
    static var cueLightsRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == cueLightsBundleID && !$0.isTerminated }
    }

    private func watchCueLights() {
        guard !watching else { return }
        watching = true
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == Self.cueLightsBundleID else { return }
                MainActor.assumeIsolated {
                    let me = LightsShareOutputs.shared
                    me.sync(screens: me.asked)
                    if !Self.cueLightsRunning { Live.shared.log("Churchfront Lights closed: sharing stopped until it opens again") }
                }
            }
        }
    }

    func sync(screens: [ScreenConfig]) {
        asked = screens
        watchCueLights()
        var wanted: [UUID: Config] = [:]
        // Every screen, unless turned off. A test copy of the app never shares: its screens carry the operator's
        // names, and its files would take the place of the real ones (a test copy quitting removed them).
        let env = ProcessInfo.processInfo.environment
        let testCopy = env.keys.contains { $0.hasPrefix("CUESCREENS_") && $0.hasSuffix("TEST") } || env["CUESCREENS_NOSHARE"] != nil
        let reader = Self.cueLightsRunning
        for s in screens where s.enabled && !testCopy && reader && s.lightsShare != "off" {
            wanted[s.id] = Config(name: s.name, words: s.lightsShare == "words")
        }
        for (id, out) in outputs where wanted[id] != out.config {
            out.compositor.stop(); out.compositor.remove(out.sink); out.sink.close()
            outputs[id] = nil; running[id] = nil
        }
        for (id, config) in wanted where outputs[id] == nil {
            let sink = FrameShareWriter(name: config.name, premultiplied: config.words)
            let comp = FrameCompositor(screenID: id, width: 1920, height: 1080, frameRate: 30, keying: config.words)
            comp.add(sink); comp.start()
            outputs[id] = Output(config: config, compositor: comp, sink: sink)
            running[id] = "Shared with Churchfront Lights as \"\(config.name)\"" + (config.words ? ", words only" : "")
            Live.shared.log("Churchfront Lights: sharing \(config.name)")
        }
    }
    func closeAll() {
        for (_, out) in outputs { out.compositor.stop(); out.compositor.remove(out.sink); out.sink.close() }
        outputs = [:]; running = [:]
    }
}
