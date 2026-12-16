import AppKit
import CoreMedia
import CoreVideo
@preconcurrency import ScreenCaptureKit
import SwiftUI

/// Any app's window as a video source on the media layer: a Zoom call, a
/// browser, a countdown app, a remote guest. Like a camera or NDI: the screens
/// draw its newest frame and the Blackmagic and NDI outputs take it too.
///
/// A window is saved by its app and title, "window:<bundle id>|<app>|<title>",
/// because window numbers change every time an app opens. When it goes live,
/// the app's window with that title is used, else one whose title contains it,
/// else the app's largest window. If the window closes, it is looked for again
/// every two seconds while it is still the live media.
final class WindowFeed: NSObject, @unchecked Sendable, SCStreamOutput, SCStreamDelegate {
    static let shared = WindowFeed()

    struct Target: Equatable {
        var bundleID: String
        var app: String
        var title: String
    }

    private let lock = NSLock()
    private var last: CVPixelBuffer?
    private var stream: SCStream?
    private var target: Target?
    private var generation = 0
    private let queue = DispatchQueue(label: "cuescreens.window", qos: .userInteractive)

    // MARK: Refs

    static func ref(bundleID: String, app: String, title: String) -> MediaRef {
        MediaRef(path: "window:\(bundleID)|\(app)|\(title)", kind: .window, loop: true, muted: true)
    }

    static func ref(_ w: SCWindow) -> MediaRef {
        ref(bundleID: w.owningApplication?.bundleIdentifier ?? "", app: w.owningApplication?.applicationName ?? "App", title: w.title ?? "")
    }

    static func target(of m: MediaRef) -> Target {
        let body = m.path.hasPrefix("window:") ? String(m.path.dropFirst(7)) : m.path
        let p = body.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        return Target(bundleID: p.first ?? "", app: p.count > 1 ? p[1] : (p.first ?? ""), title: p.count > 2 ? p[2] : "")
    }

    static func name(of m: MediaRef) -> String {
        let t = target(of: m)
        return t.title.isEmpty || t.title == t.app ? t.app : "\(t.app) · \(t.title)"
    }

    // MARK: Windows on this Mac

    /// Windows that can be shown: on screen, normal level, a real size, not this app's own.
    static func windows() async throws -> [SCWindow] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let me = Bundle.main.bundleIdentifier
        return content.windows.filter { w in
            w.windowLayer == 0 && w.frame.width >= 160 && w.frame.height >= 120
                && w.owningApplication != nil && w.owningApplication?.bundleIdentifier != me
        }
        .sorted { ($0.owningApplication?.applicationName ?? "", $0.title ?? "") < ($1.owningApplication?.applicationName ?? "", $1.title ?? "") }
    }

    /// The window a saved target means now.
    static func find(_ t: Target, in all: [SCWindow]) -> SCWindow? {
        let mine = all.filter { w in
            let app = w.owningApplication
            return (!t.bundleID.isEmpty && app?.bundleIdentifier == t.bundleID)
                || (t.bundleID.isEmpty && app?.applicationName.localizedCaseInsensitiveContains(t.app) == true)
        }
        if let w = mine.first(where: { ($0.title ?? "") == t.title }) { return w }
        if !t.title.isEmpty, let w = mine.first(where: { ($0.title ?? "").localizedCaseInsensitiveContains(t.title) }) { return w }
        return mine.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// Screen Recording permission, which macOS asks for the first time.
    static var permitted: Bool { CGPreflightScreenCaptureAccess() }

    // MARK: Running

    @MainActor
    func start(_ m: MediaRef) {
        let t = Self.target(of: m)
        lock.lock()
        if target == t, stream != nil { lock.unlock(); return }
        generation += 1
        let gen = generation
        target = t
        last = nil
        let old = stream
        stream = nil
        lock.unlock()
        old?.stopCapture { _ in }
        if !Self.permitted {
            CGRequestScreenCaptureAccess()
            Live.shared.log("To show another app's window, turn on Churchfront Screens in System Settings, Privacy and Security, Screen and System Audio Recording, then quit and reopen Churchfront Screens.")
        }
        Task { await self.open(t, gen) }
    }

    func stop() {
        lock.lock()
        generation += 1
        target = nil
        last = nil
        let old = stream
        stream = nil
        lock.unlock()
        old?.stopCapture { _ in }
    }

    private func current(_ gen: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return generation == gen }

    private func open(_ t: Target, _ gen: Int) async {
        var told = false
        while current(gen) {
            do {
                let all = try await Self.windows()
                if let w = Self.find(t, in: all) {
                    try await capture(w, gen)
                    return
                }
                if !told {
                    told = true
                    await MainActor.run { Live.shared.log("\(t.app) has no window open. Churchfront Screens shows it as soon as one opens.") }
                }
            } catch {
                if !told {
                    told = true
                    await MainActor.run { Live.shared.log("Can't see other apps' windows yet: \(error.localizedDescription)") }
                }
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    private func capture(_ w: SCWindow, _ gen: Int) async throws {
        let filter = SCContentFilter(desktopIndependentWindow: w)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        let fit = min(1, 3840 / max(1, w.frame.width * scale))     // at most 4K wide
        config.width = Int(w.frame.width * scale * fit)
        config.height = Int(w.frame.height * scale * fit)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.showsCursor = false
        config.queueDepth = 5
        let s = SCStream(filter: filter, configuration: config, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        lock.lock()
        let stillWanted = generation == gen
        if stillWanted { stream = s }
        lock.unlock()
        if !stillWanted { try? await s.stopCapture() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lock.lock(); last = pb; lock.unlock()
    }

    /// The window closed or its app quit: look for it again while it is still wanted.
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock()
        guard self.stream === stream, let t = target else { lock.unlock(); return }
        self.stream = nil
        generation += 1
        let gen = generation
        lock.unlock()
        Task { @MainActor in Live.shared.log("\(t.app)'s window closed. Churchfront Screens shows it again when it reopens.") }
        Task { await self.open(t, gen) }
    }

    /// The newest frame, for screens and the Blackmagic and NDI outputs.
    func frame() -> CVPixelBuffer? {
        lock.lock(); defer { lock.unlock() }
        return last
    }
}

/// A window on a screen: its newest frame drawn thirty times a second, fitted
/// inside the canvas (a window is rarely 16:9, so nothing is cut off).
struct WindowLayerView: NSViewRepresentable {
    final class FrameView: NSView {
        private var timer: Timer?
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.contentsGravity = .resizeAspect
            layer?.backgroundColor = NSColor.black.cgColor
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                guard let self, let pb = WindowFeed.shared.frame() else { return }
                self.layer?.contents = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue()
            }
        }
        required init?(coder: NSCoder) { nil }
        deinit { timer?.invalidate() }
    }
    func makeNSView(context: Context) -> FrameView { FrameView(frame: .zero) }
    func updateNSView(_ nsView: FrameView, context: Context) {}
}

/// Picks an open window to add to the media bin.
struct WindowPickerSheet: View {
    var add: (MediaRef) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var windows: [SCWindow] = []
    @State private var problem: String?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Show an app's window").font(Signal.sans(17, .bold))
            Text("Pick a window to add to the media bin. It plays like a camera: tap it, or drag it onto a slide. Open the app first; Churchfront Screens finds the window again each time the app opens.")
                .font(Signal.bodySm).foregroundStyle(Signal.inkMuted).fixedSize(horizontal: false, vertical: true)
            if let problem {
                Notice(tone: .warning, title: "Churchfront Screens can't see other windows yet", text: problem)
                PillButton(title: "Open Privacy settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                }
            } else if loading {
                ProgressView().frame(maxWidth: .infinity)
            } else if windows.isEmpty {
                Text("No windows are open in other apps.").foregroundStyle(Signal.inkMuted)
            } else {
                List(windows, id: \.windowID) { w in
                    Button {
                        add(WindowFeed.ref(w)); dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            if let id = w.owningApplication?.bundleIdentifier, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 24, height: 24)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(w.owningApplication?.applicationName ?? "App").font(Signal.sans(13, .semibold))
                                Text(w.title?.isEmpty == false ? w.title! : "Untitled window").font(Signal.bodySm).foregroundStyle(Signal.inkMuted).lineLimit(1)
                            }
                            Spacer()
                            Text(verbatim: "\(Int(w.frame.width)) × \(Int(w.frame.height))").font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .frame(minHeight: 260)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
            }
        }
        .padding(20)
        .frame(width: 520)
        .task { await load() }
    }

    private func load() async {
        if !WindowFeed.permitted {
            CGRequestScreenCaptureAccess()
            problem = "Turn on Churchfront Screens in System Settings, Privacy and Security, Screen and System Audio Recording. Then quit and reopen Churchfront Screens."
            loading = false
            return
        }
        do { windows = try await WindowFeed.windows() } catch { problem = error.localizedDescription }
        loading = false
    }
}
