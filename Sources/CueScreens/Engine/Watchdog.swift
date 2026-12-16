import AppKit

/// Notices when the app stops responding. A background thread checks
/// the main thread every two seconds; if it hasn't answered for eight, it
/// records what every thread is doing with `sample`, once per freeze, to
/// ~/Library/Logs/CueScreens, with what was on screen just before.
final class Watchdog: @unchecked Sendable {
    static let shared = Watchdog()
    private let lock = NSLock()
    private var lastSeen = "starting"

    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/CueScreens")
    }

    func start() {
        Thread.detachNewThread { [self] in
            Thread.current.name = "CueScreens watchdog"
            var reported = false
            while true {
                Thread.sleep(forTimeInterval: 2)
                let sem = DispatchSemaphore(value: 0)
                DispatchQueue.main.async {
                    let state = MainActor.assumeIsolated { Watchdog.describe() }
                    self.lock.lock(); self.lastSeen = state; self.lock.unlock()
                    sem.signal()
                }
                if sem.wait(timeout: .now() + 8) == .timedOut {
                    if !reported { reported = true; self.report() }
                    sem.wait()                      // until it answers again
                } else {
                    reported = false
                }
            }
        }
    }

    @MainActor private static func describe() -> String {
        let ui = UIState.shared
        let p = Store.shared.presentation(ui.presentationID)?.name ?? "none"
        let windows = NSApplication.shared.windows.filter(\.isVisible).map(\.title).joined(separator: ", ")
        return "sidebar \(ui.sidebar.rawValue), presentation \(p), editing \(ui.editing), windows: \(windows)"
    }

    private func report() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = Self.folder.appendingPathComponent("Freeze \(f.string(from: Date()))")
        lock.lock(); let state = lastSeen; lock.unlock()
        try? "Not answering for 8 seconds.\nLast seen: \(state)\n".write(to: base.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        p.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "5", "-file", base.path + " sample.txt"]
        try? p.run()
    }
}
