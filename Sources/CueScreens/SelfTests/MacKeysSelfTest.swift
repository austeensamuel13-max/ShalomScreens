// Development self-tests: compiled into debug builds only, never into a release.
#if DEBUG
import Foundation
import AppKit

/// Development check for the Mac keys and commands: CUESCREENS_MACKEYSTEST=<report.json> on a throwaway
/// library (CUESCREENS_LIBRARY). Opens no ports and no connector, so it can run beside the operator's own copy.
/// Library undo and redo, slide Delete, Cut and Paste with undo, undo never reopening an output, and a double
/// click on the toolbar zooming the window. Writes every check as true or false plus "failed", then quits.
@MainActor
enum MacKeysSelfTest {
    static func runIfAsked() {
        guard let out = ProcessInfo.processInfo.environment["CUESCREENS_MACKEYSTEST"] else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            var r: [String: Any] = [:]
            func check(_ name: String, _ ok: Bool) { r[name] = ok }
            let store = Store.shared, ui = UIState.shared
            Store.testActing = true
            func settle() async { try? await Task.sleep(nanoseconds: 1_000_000_000) }   // past the 0.8 s burst

            // A presentation deleted and brought back, with its playlist place.
            if let p = store.presentations.first(where: { pr in store.show.playlists.contains { pl in pl.items.contains { if case .presentation(pr.id) = $0.kind { return true }; return false } } }) {
                let inPlaylists = store.show.playlists.map { $0.items.count }
                store.delete(p.id)
                check("delete removes", store.presentation(p.id) == nil)
                await settle()
                store.undo()
                check("undo restores presentation", store.presentation(p.id)?.groups == p.groups)
                check("undo restores playlist items", store.show.playlists.map { $0.items.count } == inPlaylists)
                await settle()
                store.redo()
                check("redo deletes again", store.presentation(p.id) == nil)
                await settle()
                store.undo()
                await settle()
            } else { check("library has a playlist song", false) }

            // A show edit, with an output change in between that undo must leave alone.
            if !store.show.playlists.isEmpty {
                let name = store.show.playlists[0].name
                store.editShow { $0.playlists[0].name = "Renamed by test" }
                await settle()
                Store.testActing = false
                if !store.show.screens.isEmpty { store.editShow { $0.screens[0].enabled.toggle() } }
                let enabled = store.show.screens.first?.enabled
                Store.testActing = true
                store.undo()
                check("undo renames back", store.show.playlists[0].name == name)
                check("undo leaves screens alone", store.show.screens.first?.enabled == enabled)
                if !store.show.screens.isEmpty { Store.testActing = false; store.editShow { $0.screens[0].enabled.toggle() }; Store.testActing = true }
                await settle()
            }

            // Typing bursts are one step.
            if !store.show.playlists.isEmpty {
                let name = store.show.playlists[0].name
                for i in 1...5 { store.editShow { $0.playlists[0].name = name + String(repeating: "x", count: i) } }
                store.undo()
                check("a burst is one undo", store.show.playlists[0].name == name)
                await settle()
            }

            // Slide grid: Delete, undo, Cut, Paste.
            let window = NSApp.windows.first { $0.title == "Churchfront Screens" }
            if let p = store.presentations.first(where: { $0.groups.contains { $0.slides.count >= 2 } }), let window {
                ui.editing = false
                ui.presentationID = p.id
                let g = p.groups.first { $0.slides.count >= 2 }!
                let count = p.groups.flatMap(\.slides).count
                ui.selectedSlideID = g.slides[0].id
                let ok = KeyControl.shared.slideCommand("delete", in: window)
                check("delete slide", ok && store.presentation(p.id)?.groups.flatMap(\.slides).count == count - 1)
                check("next slide selected", ui.selectedSlideID == g.slides[1].id)
                await settle()
                store.undo()
                check("undo brings slide back", store.presentation(p.id)?.groups.flatMap(\.slides).count == count)
                await settle()
                ui.selectedSlideID = g.slides[0].id
                _ = KeyControl.shared.slideCommand("x", in: window)
                check("cut removes", store.presentation(p.id)?.groups.flatMap(\.slides).count == count - 1)
                await settle()
                _ = KeyControl.shared.slideCommand("v", in: window)
                check("paste puts it back", store.presentation(p.id)?.groups.flatMap(\.slides).count == count)
            } else { check("library has a two slide group", false) }

            // Double click on the toolbar: the window zooms (or does what System Settings says).
            if let window {
                window.setFrame(NSRect(x: 100, y: 100, width: 1200, height: 760), display: true)
                try? await Task.sleep(nanoseconds: 500_000_000)
                let before = window.frame
                let point = NSPoint(x: window.frame.width / 2 - 260, y: window.contentLayoutRect.maxY - 40)
                for n in 1...2 {
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        if let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1) {
                            if type == .leftMouseDown && n == 1 {
                                // The first press starts a window drag, which waits for the release.
                                NSApp.postEvent(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!, atStart: false)
                            }
                            window.sendEvent(e)
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 800_000_000)
                r["frame before"] = NSStringFromRect(before)
                r["frame after"] = NSStringFromRect(window.frame)
                check("double click zooms", window.frame != before)
            }

            r["failed"] = r.filter { ($0.value as? Bool) == false }.map(\.key).sorted()
            if let data = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: out))
            }
            NSApp.terminate(nil)
        }
    }
}
#endif
