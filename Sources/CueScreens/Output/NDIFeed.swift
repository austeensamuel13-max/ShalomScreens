import AppKit
import CoreVideo
import NDIBridge
import SwiftUI

/// NDI in: any NDI source on the network (a camera,
/// vMix, OBS, another CueScreens, another presentation app) on the media layer, like a
/// camera. The shared NDI runtime is loaded when first needed (installed from
/// ndi.video; see NDIBridge.c for where it's looked for).
final class NDIFeed: @unchecked Sendable {
    static let shared = NDIFeed()

    private let lock = NSLock()
    private var last: CVPixelBuffer?
    private var pool: CVPixelBufferPool?
    private var poolSize = (0, 0)
    private var running = false
    private var generation = 0
    private(set) var sourceName: String?
    private var cachedSources: [String] = []
    private var lastScan = Date.distantPast

    /// Where the runtime came from, or nil when there is none on this Mac.
    static var runtime: String? { ndi_load().map { String(cString: $0) } }

    /// NDI sources seen on the network. Cheap to call often: it rescans at
    /// most every two seconds.
    func sources() -> [String] {
        lock.lock()
        let stale = Date().timeIntervalSince(lastScan) > 2
        if stale { lastScan = Date() }
        let cached = cachedSources
        lock.unlock()
        if stale {
            DispatchQueue.global(qos: .utility).async {
                var buf = [CChar](repeating: 0, count: 256 * 64)
                let n = Int(ndi_sources(&buf, 64, 1000))
                let names = (0..<n).map { i in buf.withUnsafeBufferPointer { String(cString: $0.baseAddress! + i * 256) } }
                self.lock.lock(); self.cachedSources = names; self.lock.unlock()
            }
        }
        return cached
    }

    static func ref(for name: String) -> MediaRef { MediaRef(path: "ndi:" + name, kind: .ndi, loop: true, muted: true) }
    static func name(of m: MediaRef) -> String { m.path.hasPrefix("ndi:") ? String(m.path.dropFirst(4)) : m.path }

    /// "STUDIO-MAC.LOCAL (Program Out)" reads as
    /// "Program Out · studio-mac": the source first, the
    /// machine after.
    static func shortName(_ full: String) -> String {
        guard let open = full.firstIndex(of: "("), full.hasSuffix(")") else { return full }
        let host = full[..<open].trimmingCharacters(in: .whitespaces)
        let source = full[full.index(after: open)..<full.index(before: full.endIndex)]
        let machine = host.lowercased().replacingOccurrences(of: ".local", with: "").replacingOccurrences(of: ".localdomain", with: "")
        return "\(source) · \(machine)"
    }

    func start(_ m: MediaRef) {
        let name = Self.name(of: m)
        lock.lock()
        if running && sourceName == name { lock.unlock(); return }
        generation += 1
        let gen = generation
        running = true
        sourceName = name
        last = nil
        lock.unlock()
        let thread = Thread { [weak self] in self?.receive(name, gen) }
        thread.name = "NDI receive"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        lock.lock(); generation += 1; running = false; sourceName = nil; last = nil; lock.unlock()
    }

    private func current(_ gen: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return running && generation == gen }

    private func receive(_ name: String, _ gen: Int) {
        guard let recv = name.withCString({ ndi_recv_open($0) }) else {
            Task { @MainActor in Live.shared.log("NDI isn't installed on this Mac. Install the free NDI runtime from ndi.video (it comes with the NDI SDK for Apple).") }
            return
        }
        defer { ndi_recv_close(recv) }
        while current(gen) {
            var data: UnsafePointer<UInt8>?
            var w: Int32 = 0, h: Int32 = 0, stride: Int32 = 0
            var frame: UnsafeMutableRawPointer?
            guard ndi_recv_frame(recv, 200, &data, &w, &h, &stride, &frame), let data else { continue }
            if let pb = copy(data, Int(w), Int(h), Int(stride)) { lock.lock(); last = pb; lock.unlock() }
            ndi_recv_release(recv, frame)
        }
    }

    /// The frame into an IOSurface pixel buffer, so a layer can show it as is
    /// and the compositor can read it.
    private func copy(_ src: UnsafePointer<UInt8>, _ w: Int, _ h: Int, _ stride: Int) -> CVPixelBuffer? {
        if pool == nil || poolSize != (w, h) {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
            var p: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &p)
            pool = p; poolSize = (w, h)
        }
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let pb = out else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        if let dst = CVPixelBufferGetBaseAddress(pb) {
            let dstStride = CVPixelBufferGetBytesPerRow(pb)
            let rowBytes = min(stride, dstStride)
            for y in 0..<h { memcpy(dst + y * dstStride, src + y * stride, rowBytes) }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        return pb
    }

    /// The newest frame, for screens and the Blackmagic outputs.
    func frame() -> CVPixelBuffer? {
        lock.lock(); defer { lock.unlock() }
        return last
    }
}

/// An NDI source on a screen: the newest frame drawn thirty times a second.
struct NDILayerView: NSViewRepresentable {
    final class FrameView: NSView {
        private var timer: Timer?
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.contentsGravity = .resizeAspectFill
            layer?.backgroundColor = NSColor.black.cgColor
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                guard let self, let pb = NDIFeed.shared.frame() else { return }
                self.layer?.contents = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue()
            }
        }
        required init?(coder: NSCoder) { nil }
        deinit { timer?.invalidate() }
    }
    func makeNSView(context: Context) -> FrameView { FrameView(frame: .zero) }
    func updateNSView(_ nsView: FrameView, context: Context) {}
}
