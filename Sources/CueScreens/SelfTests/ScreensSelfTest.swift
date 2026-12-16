// Development self-tests: compiled into debug builds only, never into a release.
#if DEBUG
import AppKit
import CoreImage
import SwiftUI

/// CUESCREENS_DISPLAYTEST=<dir> (with CUESCREENS_TOOLTEST, on a library copy):
/// display matching and app window capture. Never asks for Screen
/// Recording: when it isn't granted, the capture part says so and stops.
@MainActor
enum ScreensSelfTest {
    static func run(_ dir: URL) async -> [String: Any] {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var r: [String: Any] = [:]
        let all = DisplayInfo.all()
        r["displays"] = all.map { "\($0.number). \($0.name) \($0.id)" }
        if let d = all.first {
            let saved = DisplayInfo.savedIDs
            DisplayInfo.savedIDs = []
            r["by_id"] = DisplayInfo.find("\(d.id)|Some Other Name")?.id == d.id
            r["gone_id_unique_name_falls_back"] = DisplayInfo.find("00000000-0000-0000-0000-000000000000|\(d.name)")?.id == d.id
            r["legacy_name_only"] = DisplayInfo.find(d.name)?.id == d.id
            DisplayInfo.savedIDs = [d.id]
            r["name_never_takes_a_saved_display"] = DisplayInfo.find("00000000-0000-0000-0000-000000000000|\(d.name)") == nil
            DisplayInfo.savedIDs = saved
        }
        r["twins"] = DisplayInfo.twins().map { $0.map(\.name) }
        r["missing"] = DisplayCheck.missing.map(\.name)

        // Window capture.
        r["parser_window"] = CommandParser.parse("window Finder").first.map { a -> Bool in
            if case .playMedia(let m) = a { return m.kind == .window && WindowFeed.target(of: m).app.lowercased() == "finder" }
            return false
        } ?? false
        let m = WindowFeed.ref(bundleID: "com.example.app", app: "Example", title: "Main | Window")
        r["ref_round_trip"] = WindowFeed.target(of: m) == WindowFeed.Target(bundleID: "com.example.app", app: "Example", title: "Main | Window")
        r["ref_name"] = m.name
        r["screen_recording_permitted"] = WindowFeed.permitted
        guard WindowFeed.permitted else { return r }
        do {
            let windows = try await WindowFeed.windows()
            r["windows"] = windows.prefix(12).map { "\($0.owningApplication?.applicationName ?? "?") · \($0.title ?? "")" }
            guard let w = windows.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { return r }
            let ref = WindowFeed.ref(w)
            r["picked"] = ref.name
            r["found_again_by_name"] = WindowFeed.find(WindowFeed.target(of: ref), in: windows)?.windowID == w.windowID
            Live.shared.perform(.playMedia(ref))
            var got: CVPixelBuffer?
            for _ in 0..<40 { if let f = WindowFeed.shared.frame() { got = f; break }; try? await Task.sleep(nanoseconds: 100_000_000) }
            r["frame"] = got.map { "\(CVPixelBufferGetWidth($0)) × \(CVPixelBufferGetHeight($0))" } ?? "none in 4 s"
            if let pb = got {
                let ci = CIImage(cvPixelBuffer: pb)
                try? NSBitmapImageRep(ciImage: ci).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("window-frame.png"))
            }
            // The Blackmagic and NDI path: a full output frame with the window on it.
            if let s = Store.shared.show.screens.first(where: { $0.role == .audience }) {
                let c = FrameCompositor(screenID: s.id, width: 1920, height: 1080, frameRate: 30, keying: false)
                c.refreshOverlay()
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if let buf = c.renderFrame() {
                    try? NSBitmapImageRep(ciImage: CIImage(cvPixelBuffer: buf)).representation(using: .png, properties: [:])?
                        .write(to: dir.appendingPathComponent("output-\(s.name).png"))
                    r["output_frame"] = true
                }
            }
            Live.shared.perform(.clear(.media))
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            r["stopped_after_clear"] = WindowFeed.shared.frame() == nil
        } catch {
            r["error"] = error.localizedDescription
        }
        return r
    }
}
#endif
