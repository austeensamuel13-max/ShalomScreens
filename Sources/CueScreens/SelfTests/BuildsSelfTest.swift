// Development self-tests: compiled into debug builds only, never into a release.
#if DEBUG
import Foundation
import AppKit
import SwiftUI

/// Development check for builds apart from style: CUESCREENS_BUILDSTEST=<folder> on a throwaway library.
/// Gives a box its own build, leaves the editor and comes back, and writes report.json and PNGs of the operator
/// window to the folder. Opens no ports (see `AppLaunch`), then quits.
@MainActor
enum BuildsSelfTest {
    static func runIfAsked() {
        guard let dir = ProcessInfo.processInfo.environment["CUESCREENS_BUILDSTEST"] else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            var r: [String: Any] = [:]
            func check(_ name: String, _ ok: Bool) { r[name] = ok }
            let store = Store.shared, ui = UIState.shared
            let window = NSApp.windows.first { $0.title == "Churchfront Screens" }
            func shot(_ name: String) async {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard let v = window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
            }

            // Resolution: theme, none, own, and a box saved by an older version with the build in its style.
            var theme = TextStyle(); theme.animation = TextAnimation(unit: .word, effect: .fade)
            var e = SlideElement(text: "Grace")
            check("follows theme by default", e.textStyle(theme).animation == theme.animation)
            e.build = .off
            check("none", e.textStyle(theme).animation == nil)
            let own = TextAnimation(unit: .line, effect: .pop)
            e.build = .own(own)
            check("own", e.textStyle(theme).animation == own)
            var legacy = SlideElement(text: "Old"); var st = TextStyle(); st.animation = own; legacy.style = st
            check("old box keeps its build", legacy.textStyle(theme).animation == own && legacy.buildChoice == .own(own))
            var ownStyleThemeBuild = legacy; ownStyleThemeBuild.build = .theme
            check("own style, theme's build", ownStyleThemeBuild.textStyle(theme).animation == theme.animation)
            if let data = try? JSONEncoder().encode(e), let back = try? JSONDecoder().decode(SlideElement.self, from: data) {
                check("saves and reads back", back.build == .own(own))
            }
            check("sentence", TextAnimation(unit: .word, effect: .rise).sentence == "Rises in word by word as the slide goes live.")
            r["sentence each next"] = TextAnimation.presets.first { $0.0 == "A line each Next" }!.1.sentence

            // The operator's way: a build on the second slide, out of the editor, back in.
            guard var p = store.presentations.first(where: { pr in pr.groups.flatMap(\.slides).count >= 2 && pr.groups.flatMap(\.slides)[1].elements.contains { $0.kind == .text } }) else {
                check("library has a song", false); return finish(r, dir)
            }
            let target = p.groups.flatMap(\.slides)[1]
            if let gi = p.groups.firstIndex(where: { $0.slides.contains { $0.id == target.id } }),
               let si = p.groups[gi].slides.firstIndex(where: { $0.id == target.id }),
               let ei = p.groups[gi].slides[si].elements.firstIndex(where: { $0.kind == .text }) {
                p.groups[gi].slides[si].elements[ei].build = .own(TextAnimation(unit: .word, effect: .rise))
                store.update(p)
            }
            // The whole song: every slide follows it unless it has its own; Make every slide follow clears those.
            let songBuild = TextAnimation(unit: .line, effect: .slideLeft)
            var whole = p; whole.build = .own(songBuild)
            let followers = whole.groups.flatMap(\.slides).flatMap(\.elements).filter { $0.kind == .text && $0.build == nil && $0.style == nil }
            check("song build reaches slides", !followers.isEmpty && followers.allSatisfy { $0.textStyle(store.theme(for: whole).text).animation == songBuild })
            let ownBox = whole.groups.flatMap(\.slides)[1].elements.first { $0.kind == .text }!
            check("slide's own build wins", ownBox.textStyle(store.theme(for: whole).text).animation == TextAnimation(unit: .word, effect: .rise))
            if let lookTheme = store.show.themes.first {
                check("look theme gets song build", store.withBuild(lookTheme, of: whole).text.animation == songBuild)
            }
            var b = whole
            PresentationBuildButton.everySlideFollows(Binding(get: { b }, set: { b = $0 }))
            check("every slide follows", b.groups.flatMap(\.slides).flatMap(\.elements).filter { $0.kind == .text }
                    .allSatisfy { $0.textStyle(store.theme(for: b).text).animation == songBuild })
            whole.build = .off
            check("song none", store.theme(for: whole).text.animation == nil)
            if let data = try? JSONEncoder().encode(b), let back = try? JSONDecoder().decode(Presentation.self, from: data) {
                check("song build saves", back.build == .own(songBuild))
            }

            ui.presentationID = p.id
            ui.selectedSlideID = target.id
            ui.editing = true
            await shot("1-editor")
            ui.editing = false
            await shot("2-left")
            ui.selectedSlideID = nil
            ui.editing = true
            await shot("3-back")
            // The inspector on its own, wide and narrow, with a box that has its own build.
            var box = SlideElement(text: "Could AI become\nour next pastor?"); box.build = .own(TextAnimation(unit: .word, effect: .rise))
            let themeObj = store.theme(for: p)
            for (name, width) in [("5-inspector-wide", 900.0), ("6-inspector-narrow", 560.0)] {
                let host = NSHostingView(rootView: ObjectInspector(element: .constant(box), theme: themeObj, onDelete: {}, onEditMedia: {}, previewBuild: {})
                    .frame(width: width).preferredColorScheme(.dark).background(Signal.bg))
                let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 1400), styleMask: [.titled], backing: .buffered, defer: false)
                w.contentView = host
                w.orderFront(nil)
                try? await Task.sleep(nanoseconds: 800_000_000)
                host.frame.size = host.fittingSize
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
                }
                w.orderOut(nil)
            }
            finish(r, dir)
        }
    }

    private static func finish(_ r: [String: Any], _ dir: String) {
        var r = r
        r["failed"] = r.filter { ($0.value as? Bool) == false }.map(\.key).sorted()
        if let data = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("report.json"))
        }
        NSApp.terminate(nil)
    }
}
#endif
