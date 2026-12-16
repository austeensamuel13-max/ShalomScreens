// Development self-tests: compiled into debug builds only, never into a release.
#if DEBUG
import Foundation
import AppKit
import CoreImage
import SwiftUI

/// Development check: CUESCREENS_TOOLTEST=<calls.json> runs each [name, input]
/// through the assistant's tools, writes <calls.json>.out, and quits.
@MainActor
enum ToolSelfTest {
    /// CUESCREENS_CUESTACKTEST=<dir>, with CUESCREENS_CUESTACK_FILE pointing at a test
    /// CueStack's own connection file (never the real one): GO from the panel
    /// and from outside, the flash sampled over a second, the operator window
    /// mid-flash and after, and Clear current. Writes report.json, then quits.
    static func cueStackTestIfAsked() {
        guard let dir = ProcessInfo.processInfo.environment["CUESCREENS_CUESTACKTEST"],
              let file = ProcessInfo.processInfo.environment["CUESCREENS_CUESTACK_FILE"] else { return }
        Task { @MainActor in
            let link = CueStackLink.shared, ui = UIState.shared
            var r: [String: Any] = [:]
            ui.showMode = true
            ui.cueStackPanel = true
            for _ in 0..<60 where link.status != .connected { try? await Task.sleep(nanoseconds: 250_000_000) }
            r["connected"] = link.status == .connected
            r["show"] = link.show
            @MainActor func name(_ id: UUID?) -> String { link.cues.first { $0.id == id }?.name ?? "-" }
            @MainActor func capture(_ n: String) {
                guard let w = NSApp.windows.first(where: { $0.title == "Churchfront Screens" }), let v = w.contentView,
                      let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(n))
            }
            @MainActor func sample(_ times: [Double]) async -> [String] {
                var out: [String] = []; var t0 = 0.0
                for t in times {
                    try? await Task.sleep(nanoseconds: UInt64((t - t0) * 1e9)); t0 = t
                    out.append(String(format: "%.2fs %@", t, link.goFlashing ? "green" : "-"))
                    if t == 0.15 { capture("flash.png") }
                }
                return out
            }
            r["before"] = ["current": name(link.currentID), "next": name(link.nextID)]
            link.go()
            r["panelGO.flash"] = await sample([0.05, 0.15, 0.3, 0.45, 0.65, 0.9])
            try? await Task.sleep(nanoseconds: 400_000_000)
            r["afterPanelGO"] = ["current": name(link.currentID), "next": name(link.nextID)]
            capture("after.png")
            // A GO from outside the panel, straight to the test CueStack.
            if let d = try? Data(contentsOf: URL(fileURLWithPath: file)),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let port = o["port"] as? Int, let token = o["token"] as? String {
                var q = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/go")!)
                q.httpMethod = "POST"; q.setValue(token, forHTTPHeaderField: "x-token"); q.httpBody = Data("{}".utf8)
                _ = try? await URLSession.shared.data(for: q)
            }
            r["outsideGO.flash"] = await sample([0.1, 0.3, 0.5, 0.7, 1.0, 1.3])
            r["afterOutsideGO"] = ["current": name(link.currentID), "next": name(link.nextID)]
            link.clearCurrent()
            try? await Task.sleep(nanoseconds: 700_000_000)
            r["afterClearCurrent"] = ["current": name(link.currentID), "next": name(link.nextID)]
            capture("cleared.png")
            // Smoothness: the 30 s wait sampled 30 times a second for 2 s, the
            // animated bar against the polled value it used to draw.
            if let long = link.cues.first(where: { $0.name == "Long wait" }) {
                link.start(long.id)
                try? await Task.sleep(nanoseconds: 800_000_000)
                var drawn: [Double] = [], polled: [Double] = []
                for _ in 0..<60 {
                    if let run = link.runs[long.id] {
                        drawn.append(run.progress(at: ProcessInfo.processInfo.systemUptime) ?? -1)
                        polled.append(run.progress ?? -1)
                    }
                    try? await Task.sleep(nanoseconds: 33_333_333)
                }
                func stats(_ v: [Double]) -> [String: Any] {
                    let steps = zip(v.dropFirst(), v).map { $0 - $1 }
                    return ["samples": v.count, "frames that moved": steps.filter { $0 > 0.00001 }.count,
                            "largest jump %": (steps.max() ?? 0) * 100, "ever went back": steps.contains { $0 < -0.0001 }]
                }
                r["smooth.animated"] = stats(drawn)
                r["smooth.polledOnly"] = stats(polled)
                link.stop(long.id)
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: URL(fileURLWithPath: dir).appendingPathComponent("report.json"))
            }
            NSApp.terminate(nil)
        }
    }

    /// CUESCREENS_METERTEST=<report.json> with CUESCREENS_METERFILES=<audio>|<video>:
    /// plays each through the app as an operator would and samples the level
    /// meter ten times a second for two seconds. Library copy only.
    static func meterTestIfAsked() {
        guard let out = ProcessInfo.processInfo.environment["CUESCREENS_METERTEST"],
              let files = ProcessInfo.processInfo.environment["CUESCREENS_METERFILES"]?.split(separator: "|").map(String.init) else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            var r: [String: Any] = [:]
            for f in files {
                guard let m = MediaRef.from(url: URL(fileURLWithPath: f)) else { r[f] = "not media"; continue }
                Live.shared.perform(.playMedia(m), source: "test")
                var samples: [Int] = []
                for _ in 0..<20 {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    let l = AudioMeter.levels
                    samples.append(Int(max(l.0, l.1)))
                }
                r[(f as NSString).lastPathComponent] = ["kind": m.kind.rawValue, "dB": samples, "moved": samples.contains { $0 > -60 }]
                Live.shared.perform(.clear(.media), source: "test")
                Live.shared.perform(.stopAudio, source: "test")
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
            finish(r, out)
        }
    }

    /// CUESCREENS_CLIPTEST=<report.json>: copy, paste, plain text paste, duplicate,
    /// insert and delete on the first song, on a private pasteboard (never the
    /// clipboard), then quits. Library copy only.
    static func clipTestIfAsked() {
        guard let out = ProcessInfo.processInfo.environment["CUESCREENS_CLIPTEST"] else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            var r: [String: Any] = [:]
            let store = Store.shared
            let pb = NSPasteboard(name: NSPasteboard.Name("screens-cliptest-\(UUID().uuidString)"))
            func count(_ id: UUID) -> Int { store.presentation(id)?.groups.reduce(0) { $0 + $1.slides.count } ?? -1 }
            guard var p = store.presentations.first(where: { $0.kind == .song && ($0.groups.first?.slides.count ?? 0) >= 2 }) else {
                r["error"] = "no song with two slides"; finish(r, out); return
            }
            // Give the first slide audio and a transition, so the copy must carry them.
            p.groups[0].slides[0].audio = MediaRef(path: "/tmp/test.wav", kind: .audio)
            p.groups[0].slides[0].transition = Transition()
            store.update(p)
            let first = p.groups[0].slides[0], second = p.groups[0].slides[1]
            let before = count(p.id)
            r["copy"] = SlideClipboard.copy([first.id], from: p.id, pasteboard: pb)
            r["plainText"] = pb.string(forType: .string) == first.plainText
            let pasted = SlideClipboard.paste(into: p.id, after: first.id, pasteboard: pb)
            let q = store.presentation(p.id)!
            r["paste.count"] = count(p.id) == before + 1
            r["paste.position"] = q.groups[0].slides[1].id == pasted.first
            r["paste.newID"] = pasted.first != first.id
            r["paste.sameWords"] = q.groups[0].slides[1].plainText == first.plainText
            r["paste.keepsAudio"] = q.groups[0].slides[1].audio?.name == "test.wav"
            r["paste.keepsTransition"] = q.groups[0].slides[1].transition != nil
            r["original.next"] = q.groups[0].slides[2].id == second.id
            pb.clearContents(); pb.setString("Line one\nLine two\n\nSecond block", forType: .string)
            let textIDs = SlideClipboard.paste(into: p.id, after: nil, pasteboard: pb)
            let t = store.presentation(p.id)!
            r["text.slides"] = textIDs.count
            r["text.atEnd"] = t.groups.last?.slides.suffix(2).map(\.id) == textIDs
            r["text.words"] = t.groups.last?.slides.last?.plainText == "Second block"
            let dup = SlideClipboard.duplicate(second.id, in: p.id)
            let d = store.presentation(p.id)!
            r["duplicate.after"] = SlideClipboard.locate(dup!, in: d).map { $0.slide } == SlideClipboard.locate(second.id, in: d).map { $0.slide + 1 }
            let added = SlideClipboard.insert([SlideClipboard.newSlide("  New words \n")], into: p.id, after: first.id)
            r["new.words"] = store.presentation(p.id)!.groups[0].slides[1].plainText == "New words" && added.count == 1
            for id in pasted + textIDs + [dup!] + added { SlideClipboard.delete(id, in: p.id) }
            r["delete.backToStart"] = count(p.id) == before
            pb.clearContents(); pb.setString("   \n\n  ", forType: .string)
            r["blankPaste.nothing"] = SlideClipboard.paste(into: p.id, after: nil, pasteboard: pb).isEmpty
            // Round trip through JSON: the decoder must keep audio and transitions.
            let back = try? JSONDecoder().decode(Slide.self, from: JSONEncoder().encode(store.presentation(p.id)!.groups[0].slides[0]))
            r["decode.audio"] = back?.audio?.name == "test.wav"
            r["decode.transition"] = back?.transition != nil
            pb.releaseGlobally()
            finish(r, out)
        }
    }

    @MainActor private static func finish(_ r: [String: Any], _ out: String) {
        Store.shared.saveNow()
        if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: URL(fileURLWithPath: out))
        }
        NSApp.terminate(nil)
    }

    /// CUESCREENS_EDITORTEST=<presentation name>: the editor open on it in a window,
    /// main-thread lag logged to CUESCREENS_FREEZELOG.
    static func editorTestIfAsked() {
        guard let name = ProcessInfo.processInfo.environment["CUESCREENS_EDITORTEST"],
              let log = ProcessInfo.processInfo.environment["CUESCREENS_FREEZELOG"] else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let p = Store.shared.presentations.first(where: { $0.name == name }) else {
                try? "no presentation \(name)".write(toFile: log, atomically: true, encoding: .utf8); return
            }
            UIState.shared.presentationID = p.id
            UIState.shared.editing = true
            Thread.detachNewThread {
                var lines: [String] = []
                for t in 0..<40 {
                    let asked = Date()
                    let sem = DispatchSemaphore(value: 0)
                    DispatchQueue.main.async { sem.signal() }
                    let ok = sem.wait(timeout: .now() + 10) == .success
                    lines.append(String(format: "t=%d lag=%.2f %@", t, Date().timeIntervalSince(asked), ok ? "ok" : "NO ANSWER"))
                    try? lines.joined(separator: "\n").write(toFile: log, atomically: true, encoding: .utf8)
                    Thread.sleep(forTimeInterval: 0.5)
                }
            }
        }
    }

    /// CUESCREENS_VIEWTEST=1: each settings page and editor sheet in a window for
    /// six seconds; how late the main thread answers, per view, to CUESCREENS_FREEZELOG.
    static func viewTestIfAsked() {
        guard ProcessInfo.processInfo.environment["CUESCREENS_VIEWTEST"] != nil,
              let log = ProcessInfo.processInfo.environment["CUESCREENS_FREEZELOG"] else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let store = Store.shared
            let only = ProcessInfo.processInfo.environment["CUESCREENS_VIEWONLY"]
            var views: [(String, AnyView)] = only == "screens" ? [("screens", AnyView(ScreenSetupView()))]
                : only == "library" ? [("library-settings", AnyView(LibrarySettings())), ("settings-all", AnyView(SettingsView()))] : [
                ("library-settings", AnyView(LibrarySettings())),
                ("connections-settings", AnyView(ConnectionsSettings())), ("modes-settings", AnyView(LooksSettings())),
                ("themes", AnyView(ThemesSettings())), ("stage", AnyView(StageSettings())), ("macros-settings", AnyView(MacrosSettings())),
                ("items", AnyView(ItemsSettings())), ("general", AnyView(GeneralSettings())), ("screens", AnyView(ScreenSetupView())),
                ("modes-sheet", AnyView(ModesEditorSheet())), ("macros-tool", AnyView(ScrollView { MacrosTool() })),
                ("settings-all", AnyView(SettingsView())), ("main", AnyView(MainView())),
            ]
            if let m = store.show.macros.first { views.append(("macro-sheet", AnyView(MacroEditorSheet(macroID: m.id)))) }
            var lines: [String] = []
            // CUESCREENS_VIEWHEIGHTS=500,520,...: each view at each window height (a scroll bar loop shows near one).
            let heights = (ProcessInfo.processInfo.environment["CUESCREENS_VIEWHEIGHTS"] ?? "800").split(separator: ",").compactMap { Double($0) }
            for (name, v) in views.flatMap({ v in heights.map { (v.0 + "@\(Int($0))", v.1, $0) } }).map({ ($0.0, ($0.1, $0.2)) }) {
                let (v, height) = v
                lines.append("opening \(name)"); try? lines.joined(separator: "\n").write(toFile: log, atomically: true, encoding: .utf8)
                let w = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1120, height: height), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false
                w.contentView = NSHostingView(rootView: v.preferredColorScheme(.dark))
                w.makeKeyAndOrderFront(nil)
                // Let it settle, then measure for four seconds from another thread.
                try? await Task.sleep(nanoseconds: heights.count > 1 ? 600_000_000 : 2_000_000_000)
                let worst = heights.count > 1 ? 0 : await withCheckedContinuation { (cont: CheckedContinuation<Double, Never>) in
                    Thread.detachNewThread {
                        var worst = 0.0
                        for _ in 0..<8 {
                            let asked = Date(); let sem = DispatchSemaphore(value: 0)
                            DispatchQueue.main.async { sem.signal() }
                            if sem.wait(timeout: .now() + 8) == .timedOut { worst = 99; break }
                            worst = max(worst, Date().timeIntervalSince(asked))
                            Thread.sleep(forTimeInterval: 0.5)
                        }
                        cont.resume(returning: worst)
                    }
                }
                lines.append(String(format: "%@ worst lag %.2f", name, worst))
                try? lines.joined(separator: "\n").write(toFile: log, atomically: true, encoding: .utf8)
                w.close()
            }
            lines.append("done")
            try? lines.joined(separator: "\n").write(toFile: log, atomically: true, encoding: .utf8)
        }
    }

    static func runIfAsked() {
        guard let path = ProcessInfo.processInfo.environment["CUESCREENS_TOOLTEST"],
              let data = FileManager.default.contents(atPath: path),
              let calls = try? JSONSerialization.jsonObject(with: data) as? [[Any]] else { return }
        Task { @MainActor in
            var out: [[String: Any]] = []
            for c in calls {
                let name = c[0] as? String ?? ""
                let input = c.count > 1 ? (c[1] as? [String: Any] ?? [:]) : [:]
                // ["pause", {"s": 1}]: lets the run loop turn, as separate connector calls do (undo steps).
                if name == "pause" { try? await Task.sleep(nanoseconds: UInt64((input["s"] as? Double ?? 1) * 1e9)); continue }
                let r = await AssistantTools.run(name, input) { _ in true }
                out.append(["tool": name, "error": r.isError, "summary": r.summary ?? "", "result": r.text])
            }
            while LyricTiming.running > 0 { try? await Task.sleep(nanoseconds: 500_000_000) }
            out.append(["tools_json_valid": JSONSerialization.isValidJSONObject(AssistantTools.definitions)])
            Store.shared.saveNow()
            if ProcessInfo.processInfo.environment["CUESCREENS_SETUPSTRESS"] != nil {
                // Screen Setup open in a window for a while, with Identify and redraws.
                // Open it the way the toolbar does: SwiftUI's own Screen Setup window.
                func findItem(_ menu: NSMenu?) -> (NSMenu, Int)? {
                    guard let menu else { return nil }
                    for (i, item) in menu.items.enumerated() {
                        if item.title == "Screen Setup" { return (menu, i) }
                        if let r = findItem(item.submenu) { return r }
                    }
                    return nil
                }
                if let (menu, i) = findItem(NSApp.mainMenu) { menu.performActionForItem(at: i) }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let w = NSApp.windows.first(where: { $0.title == "Screen Setup" }) else {
                    out.append(["setupstress": "Screen Setup window did not open"]); return
                }
                for round in 0..<4 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if round == 1 { OutputWindows.shared.identify() }
                    Store.shared.editShow { $0.screens[0].name = "Front Screens \(round)" }
                    w.setContentSize(NSSize(width: 1040 - CGFloat(round) * 40, height: 820))
                }
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                w.close()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                out.append(["setupstress": "survived"])
            }
            if let dir = ProcessInfo.processInfo.environment["CUESCREENS_CHORDEDIT"],
               let p = Store.shared.presentations.first(where: { $0.groups.contains { $0.slides.contains { $0.chords != nil } } }),
               let gi = p.groups.firstIndex(where: { $0.slides.contains { $0.chords != nil } }),
               let si = p.groups[gi].slides.firstIndex(where: { $0.chords != nil }) {
                // The chord sheet for one slide, drawn on its own.
                let binding = Binding<Slide>(get: { Store.shared.presentation(p.id)!.groups[gi].slides[si] },
                                             set: { v in var q = Store.shared.presentation(p.id)!; q.groups[gi].slides[si] = v; Store.shared.update(q) })
                let w = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 760, height: 260), styleMask: [.titled], backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false
                w.contentView = NSHostingView(rootView: ChordEditor(slide: binding, presentation: Store.shared.presentation(p.id)!)
                    .padding(20).frame(width: 760, height: 260).background(Signal.bg).preferredColorScheme(.dark))
                w.orderFront(nil)
                try? await Task.sleep(nanoseconds: 800_000_000)
                if let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/chord-editor.png"))
                }
                w.close()
            }
            if ProcessInfo.processInfo.environment["CUESCREENS_SCREENTEST"] != nil { out.append(["screentest": await screenTest()]) }
            if ProcessInfo.processInfo.environment["CUESCREENS_COUNTDOWNTEST"] != nil, let p = Store.shared.presentations.first(where: { $0.name == "Countdown" }),
               let screen = Store.shared.show.screens.first(where: { $0.role == .audience }) {
                let comp = FrameCompositor(screenID: screen.id, width: 480, height: 270, frameRate: 30, keying: false)
                comp.start()
                Live.shared.trigger(Live.Cue(presentationID: p.id, index: 0, playlistID: nil, itemIndex: nil))
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                let deck = MediaDeck.shared
                var info: [String: Any] = ["live_media": Live.shared.media?.name ?? "none",
                                           "slots": deck.slots.map { ($0.media?.name ?? "-") + " rate \($0.player.rate) status \($0.player.currentItem?.status.rawValue ?? -1) err \($0.player.currentItem?.error?.localizedDescription ?? "")" },
                                           "look_layers": Store.shared.currentLook.look(for: screen.id).layers.map(\.rawValue).sorted()]
                var feedLog: [String] = []
                for k in 0..<6 {
                    let f = deck.current.feed.frame(hostTime: CACurrentMediaTime())
                    feedLog.append("t+\(k * 2)s: " + (f.map { "\(CVPixelBufferGetWidth($0))x\(CVPixelBufferGetHeight($0))" } ?? "no frame") + " at \(String(format: "%.1f", deck.current.player.currentTime().seconds))")
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
                info["feed"] = feedLog
                if let still = AdjustedImages.shared.image(Live.shared.media!, size: CGSize(width: 480, height: 270), scale: 1) { info["still_ok"] = still.size.width }
                if let pb = comp.renderFrame() {
                    CVPixelBufferLockBaseAddress(pb, .readOnly)
                    let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self); let row = CVPixelBufferGetBytesPerRow(pb)
                    var lit = 0
                    for y in stride(from: 0, to: 270, by: 10) { for x in stride(from: 0, to: 480, by: 10) { let q = base + y * row + x * 4; if Int(q[0]) + Int(q[1]) + Int(q[2]) > 60 { lit += 1 } } }
                    CVPixelBufferUnlockBaseAddress(pb, .readOnly)
                    info["output_lit_samples"] = lit
                }
                comp.stop()
                out.append(["countdown": info])
            }
            if ProcessInfo.processInfo.environment["CUESCREENS_FOLLOWTEST"] != nil {
                let live = Live.shared, ui = UIState.shared, store = Store.shared
                let songs = store.presentations.filter { $0.kind == .song && $0.ordered().count > 2 }.prefix(2)
                var pl = Playlist(name: "Follow test")
                pl.items = songs.map { PlaylistItem(kind: .presentation($0.id)) }
                store.editShow { $0.playlists.append(pl) }
                let a = songs.first!, b = songs.last!
                var r: [String: Any] = [:]
                for editing in [false, true] {
                    live.perform(.clearAll)
                    ui.editing = false
                    ui.presentationID = a.id; ui.playlistID = pl.id; ui.itemIndex = 0
                    live.perform(.triggerPlaylistItem(playlist: pl.id, item: 0, slide: a.ordered().count - 1))
                    ui.editing = editing
                    live.perform(.next)
                    r[editing ? "while_editing" : "watching_live"] = ["live": store.presentation(live.slide?.presentationID)?.name ?? "-",
                                                                     "center": store.presentation(ui.presentationID)?.name ?? "-", "item": ui.itemIndex ?? -1]
                }
                // Looking at another presentation: the center stays put.
                live.perform(.clearAll); ui.editing = false
                ui.presentationID = a.id; ui.playlistID = pl.id; ui.itemIndex = 0
                live.perform(.triggerPlaylistItem(playlist: pl.id, item: 0, slide: a.ordered().count - 1))
                let other = store.presentations.first { $0.id != a.id && $0.id != b.id }!
                ui.presentationID = other.id
                live.perform(.triggerPlaylistItem(playlist: pl.id, item: 1, slide: 0))
                r["looking_elsewhere"] = ["live": store.presentation(live.slide?.presentationID)?.name ?? "-", "center": store.presentation(ui.presentationID)?.name ?? "-"]
                r["a"] = a.name; r["b"] = b.name
                live.perform(.clearAll); ui.editing = false
                store.editShow { $0.playlists.removeAll { $0.id == pl.id } }
                out.append(["followtest": r])
            }
            if ProcessInfo.processInfo.environment["CUESCREENS_ARROWTEST"] != nil {
                let live = Live.shared, ui = UIState.shared, store = Store.shared
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let w = NSApp.windows.first(where: { $0.title == "Churchfront Screens" }) else { out.append(["arrowtest": "no main window"]); return }
                w.makeKeyAndOrderFront(nil)
                @MainActor func arrow(_ code: UInt16) -> Bool {
                    let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                             context: nil, characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}", isARepeat: false, keyCode: code)!
                    return KeyControl.shared.handle(e)
                }
                let songs = store.presentations.filter { $0.kind == .song && $0.ordered().count > 3 }
                guard songs.count >= 2 else { out.append(["arrowtest": "need two songs"]); return }
                var r: [String: Any] = [:]
                // 1. A song open and live; the Library search box has the cursor but is empty.
                live.perform(.clearAll)
                ui.presentationID = songs[0].id
                live.perform(.triggerSlide(presentation: songs[0].id, index: 0))
                ui.sidebar = .library
                try? await Task.sleep(nanoseconds: 500_000_000)
                func fields(_ v: NSView) -> [NSTextField] { (v as? NSTextField).map { [$0] } ?? [] + v.subviews.flatMap(fields) }
                let box = fields(w.contentView!).last { $0.isEditable }
                if let box { w.makeFirstResponder(box) }
                try? await Task.sleep(nanoseconds: 200_000_000)
                r["focus_is_text"] = w.firstResponder is NSTextView
                let took1 = arrow(124)
                r["empty_box_right"] = ["handled": took1, "live_index": live.slide?.index ?? -1]
                // 2. Something typed in the box: the arrows edit the text.
                (w.firstResponder as? NSTextView)?.insertText("hello")
                let took2 = arrow(124)
                r["typed_box_right"] = ["handled": took2, "live_index": live.slide?.index ?? -1]
                (w.firstResponder as? NSTextView)?.string = ""
                w.makeFirstResponder(nil)
                // 3. Another song opened while the first is live: Right starts it.
                ui.presentationID = songs[1].id
                let took3 = arrow(124)
                r["open_other_right"] = ["handled": took3, "live": store.presentation(live.slide?.presentationID)?.name ?? "-",
                                         "index": live.slide?.index ?? -1, "expected": songs[1].name]
                let took4 = arrow(123)
                r["then_left"] = ["handled": took4, "index": live.slide?.index ?? -1]
                live.perform(.clearAll)
                out.append(["arrowtest": r])
            }
            if ProcessInfo.processInfo.environment["CUESCREENS_DELETESHOWN"] != nil {
                let store = Store.shared
                let p = Presentation(name: "Deleted while shown", kind: .song, groups: [SlideGroup(name: "Verse", color: .black, slides: [Slide.text("Words")])])
                store.update(p)
                let w = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false
                w.contentView = NSHostingView(rootView: VStack { SlideGrid(presentationID: p.id); EditorView(presentationID: p.id) }.preferredColorScheme(.dark))
                w.orderFront(nil)
                try? await Task.sleep(nanoseconds: 800_000_000)
                store.delete(p.id)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                out.append(["deleteshown": ["survived": true, "came_back": store.presentation(p.id) != nil]])
                w.close()
            }
            if ProcessInfo.processInfo.environment["CUESCREENS_KEYTEST"] != nil { out.append(["keytest": await keyFieldTest()]) }
            if ProcessInfo.processInfo.environment["CUESCREENS_DROPTEST"] != nil { out.append(["droptest": await dropTest()]) }
            if let dir = ProcessInfo.processInfo.environment["CUESCREENS_TRANSITIONTEST"] { out.append(["transitiontest": await transitionTest(URL(fileURLWithPath: dir))]) }
            if let dir = ProcessInfo.processInfo.environment["CUESCREENS_DISPLAYTEST"] { out.append(["displaytest": await ScreensSelfTest.run(URL(fileURLWithPath: dir))]) }
            if let dir = ProcessInfo.processInfo.environment["CUESCREENS_TEXTTEST"] { out.append(["texttest": await TextSelfTest.run(URL(fileURLWithPath: dir))]) }
            if let dir = ProcessInfo.processInfo.environment["CUESCREENS_DESIGNTEST"] { out.append(["designtest": await DesignSelfTest.run(URL(fileURLWithPath: dir))]) }
            if ProcessInfo.processInfo.environment["CUESCREENS_LIVEFOLLOWTEST"] != nil { out.append(["livefollow": await followTest()]) }
            if let dir = ProcessInfo.processInfo.environment["CUESCREENS_SNAPSHOT"] { await snapshot(URL(fileURLWithPath: dir)) }
            if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted]) {
                try? d.write(to: URL(fileURLWithPath: path + ".out"))
            }
            NSApp.terminate(nil)
        }
    }

    /// CUESCREENS_SCREENTEST: takes over a display that is not the operator's for
    /// a moment, checks the window, and lets it go.
    static func screenTest() async -> [String: Any] {
        var out: [String: Any] = [:]
        let ds = DisplayInfo.all()
        out["displays"] = ds.map { "\($0.number) \($0.name) \(Int($0.pixels.width))x\(Int($0.pixels.height)) uuid \($0.id.prefix(8))" }
        out["operator"] = OutputWindows.operatorDisplay?.name ?? "?"
        out["windows_before"] = OutputWindows.shared.activeCount
        guard let target = ds.first(where: { $0.id != OutputWindows.operatorDisplay?.id }) ?? ds.first,
              let id = Store.shared.show.screens.first(where: { $0.role == .audience })?.id else { return out }
        Store.shared.editShow { s in if let i = s.screens.firstIndex(where: { $0.id == id }) { s.screens[i].output = target.target } }
        Live.shared.showScreens = true
        OutputWindows.shared.sync()
        try? await Task.sleep(nanoseconds: 700_000_000)
        if let w = NSApp.windows.first(where: { $0 is OutputWindow && $0.isVisible }), let ns = DisplayInfo.screen(for: target) {
            out["takeover_on"] = target.name
            out["covers_display"] = w.frame == ns.frame
            out["above_menu_bar"] = w.level.rawValue >= NSWindow.Level.screenSaver.rawValue
            out["borderless"] = w.styleMask == [.borderless]
            out["frame"] = "\(w.frame)"
        } else { out["takeover_on"] = "none opened" }
        Store.shared.editShow { s in if let i = s.screens.firstIndex(where: { $0.id == id }) { s.screens[i].output = .none } }
        OutputWindows.shared.sync()
        try? await Task.sleep(nanoseconds: 300_000_000)
        out["windows_after_release"] = NSApp.windows.filter { $0 is OutputWindow && $0.isVisible }.count
        return out
    }

    /// Every screen's frame, and the operator window, as PNGs.
    static func snapshot(_ dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = (ProcessInfo.processInfo.environment["CUESCREENS_SNAPSIZE"] ?? "1560x940").split(separator: "x").compactMap { Double($0) }
        for w in NSApp.windows where w.title == "Churchfront Screens" && size.count == 2 {
            w.setContentSize(NSSize(width: size[0], height: size[1]))
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        for s in Store.shared.show.screens {
            let c = FrameCompositor(screenID: s.id, width: 1920, height: 1080, frameRate: 30, keying: false)
            c.refreshOverlay()
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if let buf = c.renderFrame() {
                let ci = CIImage(cvPixelBuffer: buf)
                let rep = NSBitmapImageRep(ciImage: ci)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("screen-\(s.name).png"))
            }
        }
        // Each part of a group as its 1080p output sends it.
        for s in Store.shared.show.screens {
            guard case .decklinkGroup(let tiles) = s.output else { continue }
            for (i, t) in tiles.enumerated() {
                let c = FrameCompositor(screenID: s.id, width: 1920, height: 1080, frameRate: 30, keying: false,
                                        placement: .init(screen: CGSize(width: s.width, height: s.height), region: t.region))
                c.refreshOverlay()
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if let buf = c.renderFrame() {
                    try? NSBitmapImageRep(ciImage: CIImage(cvPixelBuffer: buf)).representation(using: .png, properties: [:])?
                        .write(to: dir.appendingPathComponent("output-\(s.name)-part\(i + 1).png"))
                }
            }
        }
        // Shaped screens as their display windows draw them, at a 16:10 laptop size.
        for s in Store.shared.show.screens where s.shape != nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1470, height: 956), styleMask: [.borderless], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false       // close must not free it under ARC (snapshot crashed)
            win.contentView = NSHostingView(rootView: ShapedScreen(screenID: s.id).frame(width: 1470, height: 956))
            win.orderFront(nil)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if let v = win.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("window-\(s.name).png"))
            }
            win.close()
        }
        // Screens that aren't 16:9 (a 2:1 LED wall) as their display windows draw them, at half their own size,
        // so the media layer's cover fill shows.
        for s in Store.shared.show.screens where (s.shape?.isPlain ?? true) && s.role != .stage && s.width * 9 != s.height * 16 {
            let w = CGFloat(s.width) / 2, h = CGFloat(s.height) / 2
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.contentView = NSHostingView(rootView: ScreenComposite(screenID: s.id).frame(width: w, height: h))
            win.orderFront(nil)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if let v = win.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("window-\(s.name).png"))
            }
            win.close()
        }
        // Screen Setup, in its own window for the picture.
        let setup = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1040, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        setup.isReleasedWhenClosed = false
        setup.contentView = NSHostingView(rootView: ScreenSetupView().preferredColorScheme(.dark))
        setup.orderFront(nil)
        try? await Task.sleep(nanoseconds: 800_000_000)
        if let v = setup.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("screen-setup.png"))
        }
        setup.close()

        // Transitions and media editing.
        func capture(_ view: some View, _ size: CGSize, _ name: String) async {
            let w = NSWindow(contentRect: NSRect(origin: CGPoint(x: 80, y: 80), size: size), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.animationBehavior = .none
            w.contentView = NSHostingView(rootView: view.preferredColorScheme(.dark).background(Signal.surface))
            w.orderFront(nil)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
            }
            w.close()
        }
        await capture(ShowTransitions().padding(20), CGSize(width: 460, height: 260), "transitions")
        await capture(TransitionBar(), CGSize(width: 900, height: 36), "transition-bar")
        await capture(TransitionBar(), CGSize(width: 440, height: 36), "transition-bar-narrow")
        // Type into the bar's boxes and pick Cut, as an operator would.
        do {
            let st = Store.shared
            let before = st.show
            let w = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 900, height: 36), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: TransitionBar())
            w.orderFront(nil)
            try? await Task.sleep(nanoseconds: 800_000_000)
            func fields(_ v: NSView) -> [NSTextField] { v.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? fields($0) }.filter { $0.isEditable } }
            func segs(_ v: NSView) -> [NSSegmentedControl] { v.subviews.flatMap { ($0 as? NSSegmentedControl).map { [$0] } ?? segs($0) } }
            let fs = fields(w.contentView!)
            var r: [String: Any] = ["fields": fs.count]
            func type(_ f: NSTextField, _ text: String) async {
                w.makeFirstResponder(f)
                if let ed = f.currentEditor() { ed.selectAll(nil); ed.insertText(text) }
                f.sendAction(f.action, to: f.target)
                w.makeFirstResponder(nil)
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            if fs.count == 2 {
                await type(fs[0], "1.25"); r["words_typed"] = st.show.slideTransition.duration
                await type(fs[1], "2"); r["media_typed"] = st.show.mediaTransition.duration
                await type(fs[1], "40"); r["media_clamped"] = st.show.mediaTransition.duration
            }
            let sg = segs(w.contentView!)
            r["segments"] = sg.count
            if let first = sg.first {
                first.selectedSegment = 0; first.sendAction(first.action, to: first.target)
                try? await Task.sleep(nanoseconds: 300_000_000)
                r["words_cut"] = st.show.slideTransition.kind.rawValue
                r["words_cut_keeps_time"] = st.show.slideTransition.duration
                first.selectedSegment = 1; first.sendAction(first.action, to: first.target)
                try? await Task.sleep(nanoseconds: 300_000_000)
                r["words_fade"] = st.show.slideTransition.kind.rawValue
            }
            w.close()
            st.editShow { $0.slideTransition = before.slideTransition; $0.mediaTransition = before.mediaTransition }
            if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted]) { try? d.write(to: dir.appendingPathComponent("transition-bar.json")) }
        }
        let store = Store.shared
        if let img = store.show.media.first(where: { $0.kind == .image }) {
            var m = img; var a = MediaAdjust(); a.zoom = 1.3; a.blur = 8; a.brightness = -0.2; m.adjust = a
            await capture(MediaEditorSheet(media: .constant(m)), CGSize(width: 900, height: 620), "media-editor-image")
        }
        await capture(ScreenSetupView(), CGSize(width: 1040, height: 1500), "screen-setup")
        let motion = store.root.appendingPathComponent("Media/Motion")
        if let file = ((try? FileManager.default.contentsOfDirectory(atPath: motion.path)) ?? []).filter({ $0.hasSuffix(".mov") }).sorted().first {
            await capture(MediaEditorSheet(media: .constant(MediaRef(path: motion.appendingPathComponent(file).path, kind: .video))),
                          CGSize(width: 900, height: 620), "media-editor-video")
        }
        if let p = store.presentations.first(where: { $0.name == "Jireh" }) ?? store.presentations.first(where: { $0.kind == .song }) {
            await capture(EditorView(presentationID: p.id), CGSize(width: 1300, height: 900), "editor")
            await capture(ArrangementSheet(presentationID: p.id), CGSize(width: 920, height: 260), "arrangement-sheet")
        }
        if let p = store.presentations.first(where: { $0.name.hasPrefix("Sample Song") }) {
            await capture(SlideGrid(presentationID: p.id), CGSize(width: 1000, height: 520), "slide-grid")
        }
        await capture(ScrollView { MacrosTool().padding(12) }, CGSize(width: 380, height: 900), "commands")
        if let p = store.presentations.first(where: { $0.name == "Countdown" }) {
            await capture(SlideGrid(presentationID: p.id), CGSize(width: 700, height: 300), "countdown-grid")
        }
        if let p = store.presentations.first(where: { $0.kind == .message }) {
            await capture(SlideGrid(presentationID: p.id), CGSize(width: 1000, height: 520), "message-grid")
        }
        for w in NSApp.windows where w.title == "Churchfront Screens" {
            guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("operator.png"))
        }
    }

    // MARK: Following the live slide

    /// Steps through a playlist, then a lone presentation, with Next and
    /// Previous as the arrow keys do, and records where the slide view sits
    /// after each step: it should move only when the live slide leaves the
    /// view, never back and forth, and the live slide should always show.
    static func followTest() async -> [String: Any] {
        let store = Store.shared, live = Live.shared, ui = UIState.shared
        var r: [String: Any] = [:]
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func scrollView(_ v: NSView) -> NSScrollView? {
            if let s = v as? NSScrollView, s.documentView != nil, (s.documentView?.frame.height ?? 0) > s.contentView.bounds.height { return s }
            for c in v.subviews { if let s = scrollView(c) { return s } }
            return nil
        }
        // Independent of the follow code: the live cell's red outline must be in
        // the window's picture (the live tally color, sampled).
        var shot = 0
        func liveShows(_ w: NSWindow) -> Bool {
            guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return false }
            v.cacheDisplay(in: v.bounds, to: rep)
            if let dir = ProcessInfo.processInfo.environment["CUESCREENS_LIVEFOLLOWTEST"], dir.hasPrefix("/") {
                shot += 1
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(String(format: "step-%02d.png", shot)))
            }
            // The live outline and ON AIR are the only strong reds in the slide view.
            var hits = 0
            for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if c.redComponent > 0.7 && c.greenComponent < 0.45 && c.blueComponent < 0.45 { hits += 1 }
                }
            }
            return hits > 40
        }
        func run(_ name: String, _ view: some View, steps: [Action], first: Action) async {
            let w = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 1000, height: 520), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: view.frame(width: 1000, height: 520).preferredColorScheme(.dark))
            w.orderFront(nil)
            await wait(1.0)
            live.perform(first); await wait(0.8)
            var ys: [Double] = [], fits: [Bool] = [], labels: [String] = []
            for a in steps {
                live.perform(a); await wait(0.6)
                let y = Double(w.contentView.flatMap(scrollView)?.contentView.bounds.origin.y ?? -1)
                ys.append((y * 10).rounded() / 10)
                fits.append(liveShows(w))
                labels.append("\(live.slide?.itemIndex.map(String.init) ?? "-"):\(live.slide?.index ?? -1)")
            }
            // Moving forward, the view should never scroll back up, and should hold still most steps.
            let forward = zip(steps, zip(ys, ys.dropFirst())).filter { $0.0 == .next }
            r[name] = ["steps": steps.count, "moves": zip(ys, ys.dropFirst()).filter { $0 != $1 }.count + (ys.first.map { _ in 0 } ?? 0),
                       "upWhileForward": forward.filter { $0.1.1 < $0.1.0 - 1 }.count,
                       "liveHidden": fits.enumerated().filter { !$0.element }.map { labels[$0.offset] },
                       "y": ys, "at": labels] as [String: Any]
            w.close()
            await wait(0.3)
        }
        if let pl = store.show.playlists.first(where: { $0.items.contains { if case .presentation = $0.kind { true } else { false } } }),
           // The first song or message: an announcement loop plays on its own layer.
           let firstItem = pl.items.firstIndex(where: { if case .presentation(let id) = $0.kind { store.presentation(id)?.kind != .announcement } else { false } }) {
            live.perform(.clearAll); await wait(0.3)
            ui.playlistID = pl.id; ui.itemIndex = firstItem
            await run("playlist", PlaylistSlides(playlistID: pl.id),
                      steps: Array(repeating: Action.next, count: 24) + Array(repeating: Action.previous, count: 8),
                      first: .triggerPlaylistItem(playlist: pl.id, item: firstItem, slide: 0))
        }
        live.perform(.clearAll); await wait(0.3)
        if let p = store.presentations.filter({ $0.kind != .announcement }).max(by: { $0.ordered().count < $1.ordered().count }) {
            ui.playlistID = nil
            await run("presentation", SlideGrid(presentationID: p.id),
                      steps: Array(repeating: Action.next, count: max(1, p.ordered().count - 1)) + Array(repeating: Action.previous, count: 4),
                      first: .triggerSlide(presentation: p.id, index: 0))
            r["presentationSlides"] = p.ordered().count
        }
        live.perform(.clearAll)
        return r
    }

    // MARK: Transitions

    /// Renders frames part way through each kind of change on a 480 by 270
    /// output and reports the color at the centre and edges, so a dissolve
    /// that dips toward black (or doesn't move) shows up as numbers. Writes
    /// the middle frame of each as a PNG into `dir`.
    static func transitionTest(_ dir: URL) async -> [String: Any] {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let live = Live.shared, store = Store.shared
        guard let screen = store.show.screens.first(where: { $0.role == .audience }) else { return ["error": "no presentation screen"] }
        // Media on, slides on, for this screen.
        let comp = FrameCompositor(screenID: screen.id, width: 480, height: 270, frameRate: 30, keying: false)
        comp.start()
        defer { comp.stop() }
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func sample(_ pb: CVPixelBuffer, _ x: Int, _ y: Int) -> [Int] {
            CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
            let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(pb)
            let p = base + y * row + x * 4
            return [Int(p[2]), Int(p[1]), Int(p[0])]      // r, g, b
        }
        func save(_ pb: CVPixelBuffer, _ name: String) {
            let ci = CIImage(cvPixelBuffer: pb)
            if let cg = FrameCompositor.context.createCGImage(ci, from: ci.extent) {
                let rep = NSBitmapImageRep(cgImage: cg)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
            }
        }
        var results: [String: Any] = [:]
        let red = MediaRef(path: "#FF0000", kind: .color), blue = MediaRef(path: "#0000FF", kind: .color)

        func run(_ name: String, _ t: Transition, from a: MediaRef, to b: MediaRef) async {
            live.perform(.clearAll)
            await wait(0.4)
            live.playMedia(a, transition: .cut)
            await wait(0.6)
            live.playMedia(b, transition: t)
            await wait(0.15)
            let start = comp.debugLayers.mediaStart
            var frames: [[String: Any]] = []
            for f in [0.25, 0.5, 0.75, 1.05] {
                guard let pb = comp.renderFrame(hostTime: start + f * t.seconds) else { continue }
                frames.append(["at": f, "center": sample(pb, 240, 135), "left": sample(pb, 20, 135), "right": sample(pb, 460, 135)])
                if f == 0.5 { save(pb, name) }
            }
            results[name] = frames
        }

        await run("dissolve", Transition(kind: .dissolve, duration: 1), from: red, to: blue)
        await run("dip", Transition(kind: .dip, duration: 1), from: red, to: blue)
        await run("push_left", Transition(kind: .push, duration: 1, direction: .left), from: red, to: blue)
        await run("wipe_right", Transition(kind: .wipe, duration: 1, direction: .right), from: red, to: blue)
        await run("zoom", Transition(kind: .zoom, duration: 1), from: red, to: blue)

        // Two videos: the old one keeps playing under the new one.
        let motion = store.root.appendingPathComponent("Media/Motion")
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: motion.path)) ?? []).filter { $0.hasSuffix(".mov") }.sorted()
        if files.count >= 2 {
            let a = MediaRef(path: motion.appendingPathComponent(files[0]).path, kind: .video)
            let b = MediaRef(path: motion.appendingPathComponent(files[1]).path, kind: .video)
            live.perform(.clearAll); await wait(0.4)
            live.playMedia(a, transition: .cut); await wait(1.5)
            live.playMedia(b, transition: Transition(kind: .dissolve, duration: 1.5)); await wait(0.75)
            let both = MediaDeck.shared.slots.map { $0.media?.name ?? "-" }
            if let pb = comp.renderFrame() { save(pb, "video_dissolve_mid"); results["video_mid_center"] = sample(pb, 240, 135) }
            results["video_players_during"] = both
            await wait(1.5)
            results["video_players_after"] = MediaDeck.shared.slots.map { $0.media?.name ?? "-" }
            // The same file fired again by the next slide: nothing restarts.
            let before = comp.debugLayers.mediaCount
            let again = MediaRef(path: b.path, kind: .video)
            live.playMedia(again, transition: Transition(kind: .dissolve, duration: 1)); await wait(0.3)
            results["same_video_again"] = ["entries_before": before, "entries_after": comp.debugLayers.mediaCount,
                                           "still_showing": live.media?.id == again.id ? "restarted" : "kept"]
            if let pb = comp.renderFrame() { save(pb, "video_after") }
        }
        // Deleting a live presentation, then drawing the overlay fresh.
        do {
            func count(_ v: some View) -> Int {
                let r = ImageRenderer(content: v.frame(width: 1920, height: 1080)); r.scale = 0.25
                guard let cg = r.cgImage else { return -1 }
                let rep = NSBitmapImageRep(cgImage: cg)
                var n = 0
                for y in stride(from: 120, to: 150, by: 1) { for x in stride(from: 90, to: 390, by: 2) { if let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 { n += 1 } } }
                return n
            }
            var x = Presentation(name: "Delete probe", kind: .other, groups: [SlideGroup(name: "Test", color: .black, slides: [Slide()])])
            x.groups[0].slides[0].elements = [SlideElement(text: "PROBE WORDS WORDS WORDS")]
            store.update(x)
            live.trigger(Live.Cue(presentationID: x.id, index: 0, playlistID: nil, itemIndex: nil))
            await wait(0.3)
            let live1 = count(CompositeOverlay(screenID: screen.id, includeMedia: false))
            store.delete(x.id)
            let afterDelete = count(CompositeOverlay(screenID: screen.id, includeMedia: false))
            let plain = count(Text(live.currentSlide?.slide.plainText ?? "").font(.system(size: 120)))
            await wait(0.3)
            let afterWait = count(CompositeOverlay(screenID: screen.id, includeMedia: false))
            live.perform(.clearAll)
            let afterClear = count(CompositeOverlay(screenID: screen.id, includeMedia: false))
            results["delete_probe"] = ["live": live1, "after_delete": afterDelete, "plain_text_after_delete": plain, "after_wait": afterWait, "after_clear": afterClear,
                                       "slide_set": live.slide != nil]
        }

        // Twenty times: words on, then cleared; the output must come back empty.
        do {
            var stale: [Int] = []
            var pres = Presentation(name: "Clear loop test", kind: .other, groups: [SlideGroup(name: "Test", color: .black, slides: [Slide()])])
            for n in 0..<20 {
                pres.groups[0].slides[0].elements = [SlideElement(text: "CYCLE \(n) WORDS WORDS")]
                store.update(pres)
                live.trigger(Live.Cue(presentationID: pres.id, index: 0, playlistID: nil, itemIndex: nil))
                await wait(0.25)
                live.perform(.clearAll)
                await wait(Double(n % 4) * 0.15 + 0.5)
                if let pb = comp.renderFrame() {
                    var lit = 0
                    for x in stride(from: 100, to: 380, by: 4) { if sample(pb, x, 135)[0] > 128 { lit += 1 } }
                    if lit > 0 { stale.append(n); save(pb, "stale_\(n)") }
                }
            }
            store.delete(pres.id)
            results["clear_loop_stale_cycles"] = stale
            // Words, then a blank slide: the blank must come out blank.
            var staleBlank: [Int] = []
            var b = Presentation(name: "Blank test", kind: .other, groups: [SlideGroup(name: "Test", color: .black, slides: [Slide(), Slide()])])
            for n in 0..<6 {
                b.groups[0].slides[0].elements = [SlideElement(text: "BEFORE BLANK \(n) WORDS")]
                store.update(b)
                live.trigger(Live.Cue(presentationID: b.id, index: 0, playlistID: nil, itemIndex: nil)); await wait(0.6)
                live.trigger(Live.Cue(presentationID: b.id, index: 1, playlistID: nil, itemIndex: nil)); await wait(0.7)
                if let pb = comp.renderFrame() {
                    var lit = 0
                    for x in stride(from: 100, to: 380, by: 4) { if sample(pb, x, 135)[0] > 128 { lit += 1 } }
                    if lit > 0 { staleBlank.append(n); save(pb, "stale_blank_\(n)") }
                }
            }
            store.delete(b.id)
            results["blank_slide_stale_cycles"] = staleBlank
            // Deleted while live, then cleared.
            var stale2: [Int] = []
            for n in 0..<8 {
                var q = Presentation(name: "Delete loop \(n)", kind: .other, groups: [SlideGroup(name: "Test", color: .black, slides: [Slide()])])
                q.groups[0].slides[0].elements = [SlideElement(text: "DELETED \(n) WORDS WORDS")]
                store.update(q)
                live.trigger(Live.Cue(presentationID: q.id, index: 0, playlistID: nil, itemIndex: nil))
                await wait(0.4)
                store.delete(q.id)
                await wait(0.2)
                live.perform(.clearAll)
                await wait(0.6)
                if let pb = comp.renderFrame() {
                    var lit = 0
                    for x in stride(from: 100, to: 380, by: 4) { if sample(pb, x, 135)[0] > 128 { lit += 1 } }
                    if lit > 0 { stale2.append(n); save(pb, "stale_deleted_\(n)") }
                }
            }
            results["deleted_live_stale_cycles"] = stale2
        }

        // A video placed on a slide plays on the output (two frames differ inside its box).
        if let file = files.first {
            var pres = Presentation(name: "Placed video test", kind: .other, groups: [SlideGroup(name: "Test", color: .black, slides: [Slide()])])
            var m = MediaRef(path: motion.appendingPathComponent(file).path, kind: .video)
            m.muted = true
            var e = PlacedMedia.element(for: m)
            e.box = Box(x: 1200, y: 100, w: 640, h: 360)
            pres.groups[0].slides[0].elements = [SlideElement(text: "Placed"), e]
            store.update(pres)
            live.perform(.clearAll); await wait(0.4)
            live.trigger(Live.Cue(presentationID: pres.id, index: 0, playlistID: nil, itemIndex: nil))
            await wait(1.2)
            let a = comp.renderFrame().map { sample($0, 380, 30) }
            await wait(0.6)
            let pb = comp.renderFrame()
            let b = pb.map { sample($0, 380, 30) }
            if let pb { save(pb, "placed_video") }
            results["placed_video"] = ["first": a ?? [], "later": b ?? [], "outside": pb.map { sample($0, 60, 240) } ?? []]
            store.delete(pres.id)
        }
        // An adjusted picture: blurred and darkened.
        if let still = store.show.media.first(where: { $0.kind == .image }) {
            var m = still
            m.id = UUID()
            var adj = MediaAdjust(); adj.blur = 20; adj.brightness = -0.3; adj.zoom = 1.2
            m.adjust = adj
            live.perform(.clearAll); await wait(0.6)
            if let pb = comp.renderFrame() { save(pb, "after_clear_only") }
            func png0(_ v: some View, _ name: String) {
                let r = ImageRenderer(content: v.frame(width: 1920, height: 1080)); r.scale = 0.25
                if let cg = r.cgImage { try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png")) }
            }
            png0(StaleProbeState(), "stale_state_first")
            png0(StaleProbePlain(), "stale_plain")
            png0(StaleProbeState(), "stale_state_second")
            let r = ImageRenderer(content: CompositeOverlay(screenID: screen.id, includeMedia: false).id(UUID()).frame(width: 1920, height: 1080))
            r.scale = 0.25
            if let cg = r.cgImage { try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("overlay_now.png")) }
            func png(_ v: some View, _ name: String) {
                let r = ImageRenderer(content: v.frame(width: 1920, height: 1080)); r.scale = 0.25
                if let cg = r.cgImage { try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png")) }
            }
            png(Text(live.currentSlide?.slide.plainText ?? "NO SLIDE").font(.system(size: 120)).foregroundStyle(.red), "probe_text")
            png(CompositeOverlay(screenID: screen.id, includeMedia: true), "probe_overlay_media")
            png(ZStack { Color.blue; CompositeOverlay(screenID: screen.id, includeMedia: false) }, "probe_overlay_blue")
            results["probe"] = ["currentSlide": live.currentSlide?.slide.plainText ?? "nil", "lookLayers": store.currentLook.look(for: screen.id).layers.map(\.rawValue).sorted(),
                                "screenRole": screen.role.rawValue, "propsLive": store.show.props.filter { live.props.contains($0.id) }.map(\.name)]
            results["live_after_clear"] = ["slide": String(describing: live.slide), "announcement": String(describing: live.announcement), "props": live.props.count, "message": live.message?.text ?? "none"]
            live.playMedia(m, transition: .cut); await wait(0.5)
            if let pb = comp.renderFrame() { save(pb, "adjusted_still"); results["adjusted_still"] = still.name }
            let d = comp.debugLayers
            results["after_clear"] = ["slide": live.slide == nil ? "none" : "still set", "media": live.media?.name ?? "none",
                                      "media_entries": d.mediaCount, "upper_entries": d.upperCount,
                                      "upper_age": CACurrentMediaTime() - d.upperStart, "media_age": CACurrentMediaTime() - d.mediaStart]
        }
        live.perform(.clearAll)
        return results
    }

    /// Drops a timer, a macro, a clear and a picture onto a slide, the
    /// way the slide grid does, then fires the slide.
    static func dropTest() async -> [String: Any] {
        let store = Store.shared, live = Live.shared
        var r: [String: Any] = [:]
        if store.show.timers.isEmpty { store.editShow { $0.timers.append(TimerDef(name: "Drop test timer")) } }
        let timer = store.show.timers[0]
        var p = Presentation(name: "Drop test", kind: .other, groups: [SlideGroup(name: "Test", color: .black, slides: [Slide.text("One"), Slide.text("Two")])])
        store.update(p)
        let slideID = p.groups[0].slides[0].id
        var items = [SlideCommand(title: "Start", actions: [.startTimer(timer.id)]), SlideCommand(title: "Clear media", actions: [.clear(.media)])]
        if let m = store.show.macros.first { items.append(SlideCommand(title: m.name, actions: [.macro(m.id)])) }
        if let img = store.show.media.first(where: { $0.kind == .image }) { items.append(SlideCommand(title: img.name, media: img)) }
        r["dropped"] = store.drop(items, onSlide: slideID, in: p.id)
        _ = store.drop([SlideCommand(title: "Start again", actions: [.startTimer(timer.id)])], onSlide: slideID, in: p.id)   // not added twice
        p = store.presentation(p.id)!
        let s = p.groups[0].slides[0]
        r["actions"] = s.actions.map(\.named)
        r["background"] = s.media?.name ?? "none"
        live.perform(.resetTimer(timer.id)); live.perform(.stopTimer(timer.id))
        live.trigger(Live.Cue(presentationID: p.id, index: 0, playlistID: nil, itemIndex: nil))
        try? await Task.sleep(nanoseconds: 400_000_000)
        r["timer_running_after_slide"] = live.timers[timer.id]?.running ?? false
        // The badge list switches Start to Stop in place.
        store.editSlide(slideID, in: p.id) { $0.actions[0] = .stopTimer(timer.id) }
        r["after_switch"] = store.presentation(p.id)!.groups[0].slides[0].actions.first?.named ?? "-"
        live.perform(.stopTimer(timer.id))
        live.perform(.clearAll)
        store.delete(p.id)
        r["finder"] = await finderDropTest()
        return r
    }

    /// Files dragged from Finder go through the same drop type as the panels, read the way a drop reads
    /// them (an item provider holding the file), onto the second slide of a fresh presentation.
    static func finderDropTest() async -> [String: Any] {
        let store = Store.shared
        var r: [String: Any] = [:]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cuescreens-finderdrop-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let still = dir.appendingPathComponent("Worship Still.png"), notes = dir.appendingPathComponent("notes.txt")
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 9, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try? rep.representation(using: .png, properties: [:])?.write(to: still)
        try? "not media".write(to: notes, atomically: true, encoding: .utf8)
        let motion = ProcessInfo.processInfo.environment["CUESCREENS_DROPVIDEO"].map { URL(fileURLWithPath: $0) }
            ?? store.show.media.first { $0.kind == .video && FileManager.default.fileExists(atPath: $0.path) }?.url
        func fromFinder(_ url: URL) async -> SlideCommand? {
            guard let provider = NSItemProvider(contentsOf: url) else { return nil }
            return await withCheckedContinuation { c in _ = provider.loadTransferable(type: SlideCommand.self) { c.resume(returning: try? $0.get()) } }
        }
        let p = Presentation(name: "Finder drop test", kind: .song, groups: [SlideGroup(name: "Verse", color: .black, slides: [Slide.text("One"), Slide.text("Two")])])
        store.update(p)
        let slideID = p.groups[0].slides[1].id
        let picture = await fromFinder(still)
        r["picture read as a background"] = picture?.media?.kind == .image && picture?.media?.path == still.path
        r["picture dropped"] = picture.map { store.drop([$0], onSlide: slideID, in: p.id) } ?? false
        var s = store.presentation(p.id)?.groups[0].slides[1]
        r["slide shows the picture"] = s?.media?.path == still.path && s?.elements.first?.text == "Two"
        r["other slide untouched"] = store.presentation(p.id)?.groups[0].slides[0].media == nil
        r["picture in the media bin once"] = store.show.media.filter { $0.path == still.path }.count == 1
        _ = picture.map { store.drop([$0], onSlide: slideID, in: p.id) }
        r["dropped again, still once in the bin"] = store.show.media.filter { $0.path == still.path }.count == 1
        if let motion {
            let video = await fromFinder(motion)
            r["video read as a looping background"] = video?.media?.kind == .video && video?.media?.loop == true
            _ = video.map { store.drop([$0], onSlide: slideID, in: p.id) }
            s = store.presentation(p.id)?.groups[0].slides[1]
            r["video replaces the picture"] = s?.media?.path == motion.path
        }
        r["text file refused"] = await fromFinder(notes) == nil
        store.editShow { $0.media.removeAll { $0.path == still.path } }
        store.delete(p.id)
        return r
    }


    /// Types into and pastes into the Claude key field, in Settings'
    /// card and in Settings, the way a person would.
    static func keyFieldTest() async -> [String: Any] {
        var r: [String: Any] = [:]
        func fields(_ v: NSView) -> [NSTextField] { (v as? NSTextField).map { [$0] } ?? [] + v.subviews.flatMap(fields) }
        func trial(_ name: String, _ view: some View) async {
            let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 700, height: 600), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: view.preferredColorScheme(.dark))
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let all = fields(w.contentView!)
            guard let f = all.first(where: { $0 is NSSecureTextField }) else { r[name] = "no secure field among \(all.count) fields"; w.close(); return }
            let focused = w.makeFirstResponder(f)
            try? await Task.sleep(nanoseconds: 200_000_000)
            let responder = String(describing: type(of: w.firstResponder as Any))
            func key(_ chars: String, code: UInt16, mods: NSEvent.ModifierFlags = []) {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                                isARepeat: false, keyCode: code) { NSApp.sendEvent(e) }
                }
            }
            key("s", code: 1); key("k", code: 40)
            try? await Task.sleep(nanoseconds: 300_000_000)
            let typed = f.stringValue
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("-ant-PASTED", forType: .string)
            key("v", code: 9, mods: .command)
            try? await Task.sleep(nanoseconds: 300_000_000)
            r[name] = ["became_first_responder": focused, "first_responder": responder, "after_typing": typed, "after_paste": f.stringValue,
                       "editable": f.isEditable, "enabled": f.isEnabled]
            w.close()
        }
        await trial("claude_key_card", ClaudeKeyCard().padding(20))
        await trial("settings", ConnectionsSettings())
        NSPasteboard.general.clearContents()
        return r
    }

}

private struct StaleProbeState: View {
    @State private var live = Live.shared
    var body: some View { Text(live.currentSlide?.slide.plainText ?? "NONE").font(.system(size: 150)).foregroundStyle(.red) }
}
private struct StaleProbePlain: View {
    var live = Live.shared
    var body: some View { Text(live.currentSlide?.slide.plainText ?? "NONE").font(.system(size: 150)).foregroundStyle(.red) }
}
#endif
