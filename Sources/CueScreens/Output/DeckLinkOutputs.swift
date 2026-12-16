import Foundation
import AVFoundation
import CoreVideo
import Observation
import DeckLinkBridge

/// One Blackmagic device that can output video.
struct DeckLinkDevice: Identifiable, Hashable {
    var index: Int
    var name: String
    var supportsKeying: Bool
    /// A profile this device could switch to that keys, when its own can't
    /// (a Duo 2 or Quad 2 out of the box). Nil when there is none.
    var keyingProfile: String? = nil
    var id: Int { index }
}

/// Every screen whose output is `.decklink` or `.decklinkFillKey` gets one output here, driven by
/// its own `FrameCompositor` at the mode's frame rate. `OutputWindows.sync`
/// calls `sync(screens:)` whenever screens change.
@MainActor
@Observable
final class DeckLinkOutputs {
    static let shared = DeckLinkOutputs()

    /// True when the app was built with the Desktop Video SDK.
    private(set) var builtWithSDK = dlb_built_with_sdk() != 0
    /// True when the SDK is built in and the Desktop Video driver answers.
    private(set) var available = false
    private(set) var devices: [DeckLinkDevice] = []
    /// The latest problem, in words, for the settings screen. Nil when fine.
    var lastError: String?
    /// Screens with a running output, and what each is doing ("DeckLink Duo 2 · 1080p2997 · fill and key").
    private(set) var running: [UUID: String] = [:]

    /// The device's name, or "Blackmagic <n>" when it isn't connected.
    func name(_ index: Int) -> String { devices.first { $0.index == index }?.name ?? "Blackmagic \(index + 1)" }

    /// True when the output sends anything to that device.
    static func uses(_ t: OutputTarget, _ index: Int) -> Bool {
        switch t {
        case .decklink(let d, _, _): d == index
        case .decklinkFillKey(let f, let k, _): f == index || k == index
        case .decklinkGroup(let tiles): tiles.contains { $0.device == index }
        default: false
        }
    }

    /// Mode strings the bridge knows, in picker order.
    static let modes = ["1080p2398", "1080p24", "1080p25", "1080p2997", "1080p30", "1080p50", "1080p5994", "1080p60",
                        "1080i50", "1080i5994", "1080i60", "720p50", "720p5994", "720p60",
                        "2160p2398", "2160p24", "2160p25", "2160p2997", "2160p30", "2160p50", "2160p5994", "2160p60"]

    static func modeTitle(_ mode: String) -> String {
        guard let info = modeInfo(mode) else { return mode }
        let scan = mode.contains("i") ? "i" : "p"
        let rate = String(format: info.rate.truncatingRemainder(dividingBy: 1) == 0 ? "%.0f" : "%.2f",
                          scan == "i" ? info.rate * 2 : info.rate)
        return "\(info.height)\(scan) \(rate)"
    }

    static func modeInfo(_ mode: String) -> (width: Int, height: Int, rate: Double)? {
        var w: Int32 = 0, h: Int32 = 0, r: Double = 0
        guard dlb_mode_info(mode, &w, &h, &r) != 0 else { return nil }
        return (Int(w), Int(h), r)
    }

    /// `keyDevice` set means fill on `device` and key on `keyDevice`, two
    /// plain outputs; `keyer` means the card's own keyer on one device.
    /// `placement` sends one region of the screen 1:1 in the frame's top left (a group's tile).
    private struct Config: Equatable {
        var device: Int, mode: String, keyer: Bool, keyDevice: Int? = nil
        var placement: FrameCompositor.Placement? = nil
        var keying: Bool { keyer || keyDevice != nil }
    }

    /// One running output: a screen's only output, or one tile of its group.
    private struct Key: Hashable {
        var screen: UUID
        var tile: Int = -1
    }

    private final class Output {
        let config: Config
        let compositor: FrameCompositor
        let sink: FrameSink & Closable
        init(config: Config, compositor: FrameCompositor, sink: FrameSink & Closable) {
            self.config = config; self.compositor = compositor; self.sink = sink
        }
    }

    private var outputs: [Key: Output] = [:]
    private var failed: [Key: Config] = [:]       // do not retry a failed open until the config changes
    private var status: [Key: String] = [:]       // what each output is doing, joined per screen into `running`

    init() {
        refreshDevices()
    }

    /// Re-reads the device list, for the settings screen.
    func refreshDevices() {
        available = dlb_available() != 0
        guard available else {
            devices = []
            return
        }
        var list: [DeckLinkDevice] = []
        let n = Int(dlb_device_count())
        for i in 0..<n {
            var buf = [CChar](repeating: 0, count: 256)
            let name = dlb_device_name(Int32(i), &buf, Int32(buf.count)) != 0
                ? String(cString: buf) : "DeckLink \(i + 1)"
            let keys = dlb_supports_keying(Int32(i)) != 0
            var pbuf = [CChar](repeating: 0, count: 128)
            let profile = !keys && dlb_keying_profile(Int32(i), &pbuf, Int32(pbuf.count)) != 0 ? String(cString: pbuf) : nil
            list.append(DeckLinkDevice(index: i, name: name, supportsKeying: keys, keyingProfile: profile))
        }
        devices = list
    }

    func sync(screens: [ScreenConfig]) {
        var wanted: [Key: Config] = [:]
        var claimed = Set<Int>()                    // one picture per connector: the first screen to ask gets it
        func want(_ k: Key, _ c: Config, _ s: ScreenConfig) {
            let uses = [c.device] + (c.keyDevice.map { [$0] } ?? [])
            if let taken = uses.first(where: { claimed.contains($0) }) {
                lastError = "\(s.name): \(name(taken)) is already used by another screen."
                return
            }
            claimed.formUnion(uses)
            wanted[k] = c
        }
        for s in screens where s.enabled {
            switch s.output {
            case .decklink(let device, let mode, let keyer):
                want(Key(screen: s.id), Config(device: device, mode: mode, keyer: keyer), s)
            case .decklinkFillKey(let fill, let key, let mode):
                want(Key(screen: s.id), Config(device: fill, mode: mode, keyer: false, keyDevice: key), s)
            case .decklinkGroup(let tiles):
                let size = CGSize(width: s.width, height: s.height)
                for (i, t) in tiles.enumerated() {
                    want(Key(screen: s.id, tile: i),
                         Config(device: t.device, mode: t.mode, keyer: false,
                                placement: FrameCompositor.Placement(screen: size, region: t.region)), s)
                }
            default:
                break
            }
        }

        for (k, out) in outputs where wanted[k] != out.config {
            close(k, out)
        }
        failed = failed.filter { wanted[$0.key] == $0.value }
        guard !wanted.isEmpty else { publish(); return }

        refreshDevices()
        // Tiles open in order, so a group's parts start together.
        for (k, config) in wanted.sorted(by: { ($0.key.screen.uuidString, $0.key.tile) < ($1.key.screen.uuidString, $1.key.tile) })
        where outputs[k] == nil && failed[k] == nil {
            let screenName = screens.first { $0.id == k.screen }?.name ?? "Screen"
            open(k, config, name: k.tile >= 0 ? "\(screenName) part \(k.tile + 1)" : screenName)
        }
        publish()
    }

    /// `running`, one line per screen: a group's parts joined.
    private func publish() {
        var byScreen: [UUID: [(Int, String)]] = [:]
        for (k, s) in status { byScreen[k.screen, default: []].append((k.tile, s)) }
        running = byScreen.mapValues { $0.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: "  |  ") }
    }

    /// Switches a Duo 2 or Quad 2 to a profile with a hardware keyer. Every
    /// output on the card is closed first (the driver won't change a profile
    /// in use) and reopened by the next sync, on the new device numbers.
    @discardableResult
    func useKeyingProfile(_ device: Int) -> Bool {
        closeAll()
        let ok = dlb_activate_keying_profile(Int32(device)) != 0
        if ok {
            Live.shared.log("DeckLink: switched to its keying profile. Its connectors are numbered again; check each screen's output.")
            lastError = nil
        } else {
            lastError = Self.bridgeError()
        }
        // The driver finishes the change on its own; read the list again once it has.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            MainActor.assumeIsolated {
                DeckLinkOutputs.shared.refreshDevices()
                OutputWindows.shared.sync()
            }
        }
        return ok
    }

    /// Closes every output, for quitting.
    func closeAll() {
        for (k, out) in outputs { close(k, out) }
        failed = [:]
        publish()
    }

    private func open(_ k: Key, _ config: Config, name: String) {
        guard builtWithSDK else {
            lastError = "\(name): DeckLink output is not built into this copy of Churchfront Screens. See Vendor/DeckLinkSDK/README.md."
            failed[k] = config
            return
        }
        guard available else {
            lastError = "\(name): the Blackmagic Desktop Video driver is not installed or no device is connected."
            failed[k] = config
            return
        }
        func openOne(_ device: Int, keyer: Bool) -> (dlb_handle, Int, Int)? {
            var w: Int32 = 0, h: Int32 = 0
            guard let handle = dlb_open(Int32(device), config.mode, keyer ? 1 : 0, &w, &h) else {
                var why = Self.bridgeError()
                if keyer, let p = devices.first(where: { $0.index == device })?.keyingProfile {
                    why += " Its \(p) profile can key: use Keying profile in Screens, or send fill and key to two outputs."
                }
                lastError = "\(name): \(why)"
                Live.shared.log("DeckLink: \(name) did not open: \(why)")
                return nil
            }
            return (handle, Int(w), Int(h))
        }
        let sink: FrameSink & Closable
        let w: Int, h: Int
        if let keyDevice = config.keyDevice {
            guard keyDevice != config.device else {
                lastError = "\(name): fill and key need two different outputs."
                failed[k] = config
                return
            }
            guard let fill = openOne(config.device, keyer: false) else { failed[k] = config; return }
            guard let key = openOne(keyDevice, keyer: false) else { dlb_close(fill.0); failed[k] = config; return }
            sink = FillKeySink(fill: fill.0, key: key.0, screenName: name)
            (w, h) = (fill.1, fill.2)
        } else {
            guard let one = openOne(config.device, keyer: config.keyer) else { failed[k] = config; return }
            sink = DeckLinkSink(handle: one.0, screenName: name)
            (w, h) = (one.1, one.2)
        }
        if let p = config.placement, FrameCompositor.usable(p, frameWidth: CGFloat(w), frameHeight: CGFloat(h)) == nil {
            Live.shared.log("DeckLink: \(name): the part \(Int(p.region.width)) × \(Int(p.region.height)) doesn't fit a \(w) × \(h) signal or its screen; sending the whole screen scaled instead.")
        }
        let rate = Self.modeInfo(config.mode)?.rate ?? 30
        let comp = FrameCompositor(screenID: k.screen, width: w, height: h, frameRate: rate, keying: config.keying, placement: config.placement)
        comp.add(sink)
        comp.start()
        outputs[k] = Output(config: config, compositor: comp, sink: sink)
        func label(_ i: Int) -> String { devices.first { $0.index == i }?.name ?? "DeckLink \(i + 1)" }
        if let keyDevice = config.keyDevice {
            status[k] = "fill \(label(config.device)) · key \(label(keyDevice)) · \(Self.modeTitle(config.mode))"
        } else if let p = config.placement {
            let r = p.region
            status[k] = "\(label(config.device)) · \(Self.modeTitle(config.mode)) · \(Int(r.width)) × \(Int(r.height)) from \(Int(r.minX)), \(Int(r.minY))"
        } else {
            status[k] = "\(label(config.device)) · \(Self.modeTitle(config.mode))" + (config.keyer ? " · fill and key" : "")
        }
        lastError = nil
        Live.shared.log("DeckLink: \(name) on \(status[k] ?? label(config.device))")
    }

    private func close(_ k: Key, _ out: Output) {
        out.compositor.stop()
        out.compositor.remove(out.sink)
        out.sink.close()
        outputs[k] = nil
        status[k] = nil
    }

    nonisolated static func bridgeError() -> String {
        var buf = [CChar](repeating: 0, count: 512)
        dlb_last_error(&buf, Int32(buf.count))
        let s = String(cString: buf)
        return s.isEmpty ? "unknown DeckLink error" : s
    }
}

/// A sink that owns DeckLink handles and must let them go.
protocol Closable: AnyObject { func close() }

/// Sends compositor frames to an open DeckLink handle.
final class DeckLinkSink: FrameSink, Closable, @unchecked Sendable {
    private let lock = NSLock()
    private var handle: dlb_handle?
    private let screenName: String
    private var failures = 0

    init(handle: dlb_handle, screenName: String) {
        self.handle = handle
        self.screenName = screenName
    }

    func deliver(_ buffer: CVPixelBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard let handle else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        if dlb_display_bgra(handle, base, Int32(CVPixelBufferGetBytesPerRow(buffer))) == 0 {
            failures += 1
            if failures == 1 || failures % 300 == 0 {
                let msg = "\(screenName): \(DeckLinkOutputs.bridgeError())"
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        DeckLinkOutputs.shared.lastError = msg
                        Live.shared.log("DeckLink: \(msg)")
                    }
                }
            }
        } else {
            failures = 0
        }
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        if let handle { dlb_close(handle) }
        handle = nil
    }
}

/// Fill and key on two outputs: the color to one, the alpha as greyscale to
/// the other, written together so they leave on the same frame.
final class FillKeySink: FrameSink, Closable, @unchecked Sendable {
    private let lock = NSLock()
    private var fill: dlb_handle?
    private var key: dlb_handle?
    private let screenName: String
    private var failures = 0

    init(fill: dlb_handle, key: dlb_handle, screenName: String) {
        self.fill = fill
        self.key = key
        self.screenName = screenName
    }

    func deliver(_ buffer: CVPixelBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard let fill, let key else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        if dlb_display_fill_key(fill, key, base, Int32(CVPixelBufferGetBytesPerRow(buffer))) == 0 {
            failures += 1
            if failures == 1 || failures % 300 == 0 {
                let msg = "\(screenName): \(DeckLinkOutputs.bridgeError())"
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        DeckLinkOutputs.shared.lastError = msg
                        Live.shared.log("DeckLink: \(msg)")
                    }
                }
            }
        } else {
            failures = 0
        }
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        if let fill { dlb_close(fill) }
        if let key { dlb_close(key) }
        fill = nil
        key = nil
    }
}
