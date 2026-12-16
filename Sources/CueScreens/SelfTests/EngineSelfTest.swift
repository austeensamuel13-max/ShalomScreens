// Development self-tests: compiled into debug builds only, never into a release.
#if DEBUG
import AppKit
import Foundation

/// CUESCREENS_ENGINETEST=<dir> with CUESCREENS_ENGINE=1, CUESCREENS_ENGINE_DIR=<scratch> and a
/// library copy. CUESCREENS_ENGINEPHASE: "crash" puts a slide up, edits it, checks the
/// engine shows both, writes <dir>/crash.json and kills this process as a crash would;
/// "adopt" (a second run, engine still up) checks the app took the engine's slide, writes
/// <dir>/adopt.json and quits normally, which must stop the engine and its guard.
@MainActor
enum EngineSelfTest {
    static func runIfAsked() {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["CUESCREENS_ENGINETEST"] else { return }
        let phase = env["CUESCREENS_ENGINEPHASE"] ?? "crash"
        Task { @MainActor in await run(URL(fileURLWithPath: dir), phase) }
    }

    private static func write(_ r: [String: Any], _ url: URL) {
        if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: url) }
    }

    static func run(_ dir: URL, _ phase: String) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let link = ScreensEngineLink.shared
        var r: [String: Any] = ["phase": phase]
        for _ in 0..<80 where !link.connected { try? await Task.sleep(nanoseconds: 100_000_000) }
        r["connected"] = link.connected
        r["app_outputs_closed"] = ScreensEngineLink.outputsElsewhere && OutputWindows.shared.activeCount == 0
        let live = Live.shared, store = Store.shared
        if phase == "crash" {
            guard let p = store.presentations.first(where: { $0.kind == .song && $0.ordered().count > 2 }) else {
                r["error"] = "no song"; write(r, dir.appendingPathComponent("crash.json")); exit(1)
            }
            live.perform(.triggerSlide(presentation: p.id, index: 1))
            try? await Task.sleep(nanoseconds: 800_000_000)
            r["app_slide"] = "\(p.name) #2"
            let words = "ENGINE TEST \(Int(Date().timeIntervalSince1970) % 100000)"
            r["edit_words"] = words
            r["engine_after_trigger"] = link.describe()
            // An edit to the live slide reaches the screens before it is saved.
            var q = p
            let target = q.ordered()[1]
            if let gi = q.groups.firstIndex(where: { $0.id == target.group.id }) {
                q.groups[gi].slides[target.slideIndex] = .text(words)
                store.update(q)
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
            r["engine_after_edit"] = link.describe()
            live.perform(.stageMessage("Engine test"))
            try? await Task.sleep(nanoseconds: 400_000_000)
            r["app_pid"] = Int(getpid())
            write(r, dir.appendingPathComponent("crash.json"))
            kill(getpid(), SIGKILL)               // as a crash would: no goodbye
        } else if phase == "enginecrash" {
            // The engine dies with the app up: the guard starts it again and the app puts the slide back.
            guard let p = store.presentations.first(where: { $0.kind == .song && $0.ordered().count > 3 }) else { exit(1) }
            live.perform(.triggerSlide(presentation: p.id, index: 2))
            try? await Task.sleep(nanoseconds: 800_000_000)
            let before = link.describe()
            r["before"] = before
            if let pid = before["pid"] as? Int { kill(pid_t(pid), SIGKILL) }
            for _ in 0..<60 { try? await Task.sleep(nanoseconds: 100_000_000); if let n = link.describe()["pid"] as? Int, n != before["pid"] as? Int, link.connected { break } }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            r["after"] = link.describe()
            write(r, dir.appendingPathComponent("enginecrash.json"))
            NSApp.terminate(nil)
        } else {
            try? await Task.sleep(nanoseconds: 500_000_000)
            r["adopted_slide"] = live.presentation(for: live.slide).map { "\($0.name) #\((live.slide?.index ?? 0) + 1)" } ?? ""
            r["adopted_text"] = live.currentSlide?.slide.plainText ?? ""
            r["adopted_stage_message"] = live.stageMessage ?? ""
            r["engine"] = link.describe()
            write(r, dir.appendingPathComponent("adopt.json"))
            NSApp.terminate(nil)                  // Quit: the engine and its guard must stop
        }
    }
}
#endif
