// Development self-tests: compiled into debug builds only, never into a release.
#if DEBUG
import AppKit

/// CUESCREENS_FULLSCREENTEST=<report.json> (the Front Screens window "jumps back and forth
/// constantly" in full screen, "almost impossible to quit"): puts each window named in
/// CUESCREENS_FULLSCREENWINDOWS (comma separated; default every screen shown in a window, then the operator
/// window) into macOS full screen, counts what happens for five seconds (resizes, full screen entries and
/// exits, Space switches, display changes, output window syncs, the distinct frames seen), takes it out again
/// and writes the counts. Library copy only; quits when done.
@MainActor
enum FullScreenSelfTest {
    final class Counts { var resize = 0, enter = 0, exit = 0, space = 0, screens = 0 }

    static func runIfAsked() {
        guard let out = ProcessInfo.processInfo.environment["CUESCREENS_FULLSCREENTEST"] else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            var names = ProcessInfo.processInfo.environment["CUESCREENS_FULLSCREENWINDOWS"]?
                .split(separator: ",").map(String.init) ?? []
            if names.isEmpty {
                names = Store.shared.show.screens.filter { $0.enabled && $0.output == .window }.map(\.name) + ["Churchfront Screens"]
            }
            var r: [String: Any] = [:]
            for name in names {
                guard let w = NSApp.windows.first(where: { $0.title == name && $0.isVisible }) else { r[name] = "no window"; continue }
                r[name] = await probe(w)
            }
            if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: URL(fileURLWithPath: out))
            }
            NSApp.terminate(nil)
        }
    }

    static func probe(_ w: NSWindow) async -> [String: Any] {
        try? await Task.sleep(nanoseconds: 2_000_000_000)      // let the last window's exit finish
        let c = Counts()
        let nc = NotificationCenter.default
        let tokens: [NSObjectProtocol] = [
            nc.addObserver(forName: NSWindow.didResizeNotification, object: w, queue: .main) { _ in c.resize += 1 },
            nc.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: w, queue: .main) { _ in c.enter += 1 },
            nc.addObserver(forName: NSWindow.didExitFullScreenNotification, object: w, queue: .main) { _ in c.exit += 1 },
            nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in c.screens += 1 },
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in c.space += 1 },
        ]
        defer { tokens.forEach { nc.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) } }
        let before = w.frame
        let syncs0 = OutputWindows.syncCount
        w.toggleFullScreen(nil)
        var frames: [String] = []
        for _ in 0..<25 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            frames.append("\(Int(w.frame.origin.x)),\(Int(w.frame.origin.y)) \(Int(w.frame.width))x\(Int(w.frame.height))")
        }
        let inFull = w.styleMask.contains(.fullScreen)
        let fullFrame = w.frame
        // Full screen sits below a MacBook's camera notch: the whole width, the height less the notch.
        let screenFrame = w.screen.map { s in NSRect(x: s.frame.minX, y: s.frame.minY, width: s.frame.width,
                                                     height: s.frame.height - s.safeAreaInsets.top) } ?? .zero
        let during = ["resizes": c.resize, "entered": c.enter, "exited": c.exit, "spaceSwitches": c.space,
                      "screenChanges": c.screens, "outputSyncs": OutputWindows.syncCount - syncs0]
        // Settled frames: the last three seconds.
        let settled = Array(frames.suffix(15))
        w.toggleFullScreen(nil)
        for _ in 0..<15 { try? await Task.sleep(nanoseconds: 200_000_000) }
        return [
            "during": during,
            "inFullScreenAfter5s": inFull,
            "fillsScreen": fullFrame.equalTo(screenFrame),
            "screenLessNotch": "\(Int(screenFrame.width))x\(Int(screenFrame.height))",
            "distinctFramesFirst5s": Set(frames).count,
            "distinctFramesSettled": Set(settled).count,
            "framesSeen": Array(Set(frames)).sorted(),
            "outAgain": !w.styleMask.contains(.fullScreen),
            "backWhereItWas": w.frame.equalTo(before),
            "after": ["resizes": c.resize, "entered": c.enter, "exited": c.exit, "spaceSwitches": c.space,
                      "screenChanges": c.screens, "outputSyncs": OutputWindows.syncCount - syncs0],
        ]
    }
}
#endif
