// Development self-tests: compiled into debug builds only, never into a release.
#if DEBUG
import AppKit
import SwiftUI

/// CUESCREENS_TEXTTEST=<dir> (with CUESCREENS_TOOLTEST, on a library copy): text effects, text
/// builds drawn the way the video outputs draw them (fixed times through `buildNow`), shapes and
/// object settings, and the timing maths. Writes PNGs for a person to look at and a result dict.
@MainActor
enum TextSelfTest {
    static func run(_ dir: URL) async -> [String: Any] {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var r: [String: Any] = [:]
        let start = Date(timeIntervalSince1970: 1_000_000)

        func png(_ v: some View, _ name: String, scale: CGFloat = 0.4) -> CGImage? {
            let ren = ImageRenderer(content: v.frame(width: 1920, height: 1080))
            ren.scale = scale
            guard let cg = ren.cgImage else { return nil }
            try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
            return cg
        }
        /// How much of the picture is not black: a cheap "how much text is showing".
        func ink(_ cg: CGImage?) -> Double {
            guard let cg, let data = cg.dataProvider?.data, let p = CFDataGetBytePtr(data) else { return -1 }
            let bpr = cg.bytesPerRow, bpp = cg.bitsPerPixel / 8
            var lit = 0, n = 0
            for y in stride(from: 0, to: cg.height, by: 2) {
                for x in stride(from: 0, to: cg.width, by: 2) {
                    let o = y * bpr + x * bpp
                    if Int(p[o]) + Int(p[o + 1]) + Int(p[o + 2]) > 200 { lit += 1 }
                    n += 1
                }
            }
            return n == 0 ? 0 : Double(lit) / Double(n)
        }

        var theme = Theme(name: "Test", text: TextStyle(), background: .black)
        theme.text.size = 96
        let words = "Amazing grace how sweet the sound\nThat saved a wretch like me"
        let slide = Slide.text(words)

        // 1. Effects, still.
        var fx = theme
        fx.text.tracking = 6
        fx.text.gradient = TextGradient()
        fx.text.glow = TextGlow()
        var sh = TextShadow(); sh.color = RGBA(r: 1, g: 0, b: 0, a: 1); sh.x = 12; sh.y = 12; sh.blur = 0
        fx.text.shadowStyle = sh
        fx.text.outline = 6
        fx.text.outlineColor = RGBA(r: 0.1, g: 0.2, b: 0.9)
        _ = png(SlideCanvas(slide: slide, theme: fx), "effects")
        var boxed = theme
        boxed.text.lineBox = LineBox()
        boxed.text.shadow = false
        boxed.textBox = .lowerThird
        boxed.background = RGBA(r: 0.2, g: 0.35, b: 0.5)
        _ = png(SlideCanvas(slide: slide, theme: boxed), "line_box")

        // 2. Builds at fixed times, as the outputs draw them.
        var builds: [String: [Double]] = [:]
        for (name, a) in TextAnimation.presets where a.start == .withSlide {
            var t = theme; t.text.animation = a
            var series: [Double] = []
            for (i, s) in [0.0, 0.3, 0.8, 1.6, 6.0].enumerated() {
                let v = SlideCanvas(slide: slide, theme: t)
                    .environment(\.buildStart, start)
                    .environment(\.buildNow, start.addingTimeInterval(s))
                let safe = name.replacingOccurrences(of: " ", with: "_").lowercased()
                series.append((ink(png(v, "build_\(safe)_\(i)", scale: 0.25)) * 1000).rounded() / 1000)
            }
            builds[name] = series
        }
        r["ink_by_time"] = builds
        // Every build starts emptier than it ends, and ends with the words fully up.
        let finished = ink(png(SlideCanvas(slide: slide, theme: theme), "finished_reference", scale: 0.25))
        r["finished_ink"] = finished
        r["every_build_grows"] = builds.values.allSatisfy { ($0.first ?? 0) < ($0.last ?? 0) }
        r["every_build_ends_full"] = builds.filter { name, v in
            if name == "Wipe on" || name == "Zoom and focus" { return abs((v.last ?? 0) - finished) > 0.01 }
            let motion = TextAnimation.presets.first { $0.0 == name }?.1.motion ?? .none
            return motion == .none && abs((v.last ?? 0) - finished) > 0.01
        }.map(\.key)
        // No start (thumbnails, the editor) is the finished slide.
        var anim = theme; anim.text.animation = TextAnimation.presets[0].1
        r["thumbnail_is_finished"] = abs(ink(png(SlideCanvas(slide: slide, theme: anim), "thumbnail_with_build", scale: 0.25)) - finished) < 0.005

        // 3. Timing maths.
        var a = TextAnimation(unit: .word, effect: .rise, order: .forward, duration: 0.5, stagger: 0.1)
        r["length_10_words"] = a.buildLength(units: 10)
        a.order = .reverse; r["reverse_ranks"] = (0..<4).map { a.rank($0, of: 4) }
        a.order = .center; r["center_ranks"] = (0..<5).map { a.rank($0, of: 5) }
        a.order = .random
        let ranks = (0..<12).map { a.rank($0, of: 12) }
        r["random_is_permutation"] = Set(ranks) == Set(0..<12)
        r["random_is_stable"] = ranks == (0..<12).map { a.rank($0, of: 12) }
        let tw = TextAnimation(unit: .character, effect: .typewriter, duration: 0.01, stagger: 0.05)
        r["typewriter_steps"] = [tw.progress(rank: 3, t: 0.149), tw.progress(rank: 3, t: 0.151)]

        // 4. Shapes, rotation, opacity, stroke.
        var shapes = Slide(elements: [])
        var rect = SlideElement(kind: .shape, box: Box(x: 100, y: 100, w: 500, h: 300)); rect.shape = .rectangle; rect.fill = RGBA(r: 0.9, g: 0.3, b: 0.2); rect.cornerRadius = 40
        var ell = SlideElement(kind: .shape, box: Box(x: 700, y: 100, w: 400, h: 400)); ell.shape = .ellipse; ell.fill = RGBA(r: 0.2, g: 0.6, b: 0.9); ell.stroke = .white; ell.strokeWidth = 12
        var tri = SlideElement(kind: .shape, box: Box(x: 1250, y: 100, w: 450, h: 400)); tri.shape = .triangle; tri.fill = RGBA(r: 0.3, g: 0.8, b: 0.4); tri.rotation = 15
        var line = SlideElement(kind: .shape, box: Box(x: 100, y: 650, w: 1700, h: 40)); line.shape = .line; line.stroke = .white; line.strokeWidth = 8; line.rotation = -5
        var ghost = SlideElement(text: "Half seen", box: Box(x: 300, y: 750, w: 1300, h: 250)); ghost.opacity = 0.5
        shapes.elements = [rect, ell, tri, line, ghost]
        _ = png(SlideCanvas(slide: shapes, theme: theme), "shapes")

        // 5. Old elements and themes without the new keys still load.
        let oldElement = #"{"id":"9B0F7C55-2F55-4F1B-8C4E-1F9D1D9E0A11","kind":"text","text":"Hi","box":{"x":1,"y":2,"w":3,"h":4}}"#
        let oldTheme = #"{"id":"9B0F7C55-2F55-4F1B-8C4E-1F9D1D9E0A12","name":"Old","text":{"size":70}}"#
        let e = try? JSONDecoder().decode(SlideElement.self, from: Data(oldElement.utf8))
        let th = try? JSONDecoder().decode(Theme.self, from: Data(oldTheme.utf8))
        r["old_element_loads"] = e?.text == "Hi" && e?.opacity == 1 && e?.rotation == 0
        r["old_theme_loads"] = th?.name == "Old" && th?.text.size == 70 && th?.textBox == .safe
        // And a styled one round trips.
        var round = theme.text; round.animation = TextAnimation.presets[3].1; round.lineBox = LineBox(); round.tracking = 3
        let back = (try? JSONEncoder().encode(round)).flatMap { try? JSONDecoder().decode(TextStyle.self, from: $0) }
        r["style_round_trips"] = back == round

        // 6. Canvas editing maths.
        var es = [SlideElement(text: "a", box: Box(x: 100, y: 100, w: 200, h: 100)),
                  SlideElement(text: "b", box: Box(x: 500, y: 300, w: 200, h: 100)),
                  SlideElement(text: "c", box: Box(x: 1400, y: 700, w: 300, h: 100))]
        let ids = Set(es.map(\.id))
        Arrange.align(&es, ids: [es[0].id], to: .hCenter)
        r["align_one_to_slide_center"] = es[0].box.x == 860
        Arrange.align(&es, ids: ids, to: .top)
        r["align_many_tops"] = Set(es.map(\.box.y)) == [100]
        Arrange.distribute(&es, ids: ids, across: true)
        let sorted = es.sorted { $0.box.x < $1.box.x }
        r["distribute_even_gaps"] = abs((sorted[1].box.x - (sorted[0].box.x + sorted[0].box.w)) - (sorted[2].box.x - (sorted[1].box.x + sorted[1].box.w))) <= 1
        var order = es
        Arrange.order(&order, ids: [es[0].id], .front)
        r["bring_to_front"] = order.last?.id == es[0].id
        Arrange.order(&order, ids: [es[0].id], .backward)
        r["send_backward"] = order[order.count - 2].id == es[0].id
        let grown = SlideCanvasEditor.Handle.bottomRight.resize(Box(x: 0, y: 0, w: 400, h: 200), dx: 200, dy: 10, keepShape: true)
        r["corner_keeps_shape"] = abs(grown.w / grown.h - 2) < 0.01 && grown.w == 600
        let tiny = SlideCanvasEditor.Handle.left.resize(Box(x: 100, y: 0, w: 100, h: 100), dx: 500, dy: 0, keepShape: false)
        r["never_smaller_than_20"] = tiny.w == 20 && tiny.x == 180
        let snap = Snapper.nearest([955, 1100], Snapper(others: []).xs, within: 7)
        r["snaps_to_middle"] = snap?.guide == 960 && snap?.delta == 5

        // 7. Edit as text keeps everything but the words (audit bug 6).
        var song = Presentation(name: "Edit test", kind: .song, groups: [])
        var s1 = Slide.text("Line one\nLine two"); s1.chords = "[G]Line one\nLine [C]two"; s1.autoAdvance = 5
        s1.elements.append(SlideElement(kind: .shape, box: Box(x: 0, y: 0, w: 10, h: 10)))
        let blank = Slide(elements: [])
        var s3 = Slide.text("Chorus words"); s3.enabled = false
        song.groups = [SlideGroup(name: "Intro", color: .black, slides: [blank]),
                       SlideGroup(name: "Verse 1", color: .white, slides: [s1]),
                       SlideGroup(name: "Chorus", color: .white, slides: [s3]),
                       SlideGroup(name: "Chorus", color: .white, slides: [Slide.text("Second chorus, other words")])]
        let unchanged = EditorView.merge(text: EditorView.asLyrics(song), linesPerSlide: 0, into: song)
        r["edit_as_text_no_change_is_identical"] = unchanged == song
        r["edit_as_text_group_ids_unique"] = Set(unchanged.groups.map(\.id)).count == unchanged.groups.count
        let edited = EditorView.merge(text: EditorView.asLyrics(song).replacingOccurrences(of: "Line two", with: "Line 2"), linesPerSlide: 0, into: song)
        let v = edited.groups.first { $0.name == "Verse 1" }?.slides.first
        r["edit_as_text_changes_words_keeps_rest"] = v?.plainText == "Line one\nLine 2" && v?.chords == s1.chords && v?.autoAdvance == 5 && v?.elements.count == 2 && v?.id == s1.id
        r["edit_as_text_keeps_blank_intro"] = edited.groups.first?.slides.count == 1 && edited.groups.first?.slides.first?.elements.isEmpty == true

        // 8. The editor, drawn in a window that is never shown.
        Store.shared.update(song)
        let host = NSHostingView(rootView: EditorView(presentationID: song.id).frame(width: 1400, height: 1100).environment(\.colorScheme, .dark))
        host.frame = NSRect(x: 0, y: 0, width: 1400, height: 1100)
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(nanoseconds: 600_000_000)
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("editor_window.png"))
            r["editor_drawn"] = true
        }
        // The canvas with two objects selected, and the inspector for a text box with its own style.
        var demo = Slide.text("Grace changes everything")
        demo.elements[0].box = Box(x: 260, y: 300, w: 1400, h: 300)
        var st = TextStyle(); st.animation = TextAnimation.presets[0].1; st.lineBox = LineBox(); st.size = 110
        demo.elements[0].style = st
        var bar = SlideElement(kind: .shape, box: Box(x: 260, y: 650, w: 1400, h: 20)); bar.shape = .rectangle; bar.fill = RGBA(r: 0.79, g: 0.9, b: 0.98)
        demo.elements.append(bar)
        func hosted(_ v: some View, _ size: CGSize, _ name: String) async {
            let host = NSHostingView(rootView: AnyView(v.frame(width: size.width, height: size.height).background(Signal.surface)))
            host.appearance = NSAppearance(named: .darkAqua)
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(nanoseconds: 400_000_000)
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
            }
        }
        await hosted(SlideCanvasEditor(slide: .constant(demo), theme: theme, selection: .constant(Set(demo.elements.map(\.id)))), CGSize(width: 960, height: 540), "canvas_selected")
        await hosted(SlideCanvasEditor(slide: .constant(demo), theme: theme, selection: .constant([demo.elements[0].id])), CGSize(width: 960, height: 540), "canvas_one_selected")
        await hosted(ScrollView { ObjectInspector(element: .constant(demo.elements[0]), theme: theme, onDelete: {}, onEditMedia: {}, previewBuild: {}) }, CGSize(width: 900, height: 1300), "inspector_text")
        await hosted(ObjectList(slide: .constant(demo), selection: .constant([demo.elements[1].id])).padding(), CGSize(width: 600, height: 140), "object_list")
        Store.shared.delete(song.id)

        // 9. Multiview, live tokens and test patterns, as windows and as video outputs draw them.
        let store = Store.shared, live = Live.shared
        if let front = store.show.screens.first(where: { $0.role == .audience }),
           let other = store.show.screens.first(where: { $0.role == .audience && $0.id != front.id }) {
            var words = Presentation(name: "Multiview test", kind: .other, groups: [SlideGroup(name: "A", color: .white, slides: [Slide.text("Words on Front Screens")])])
            words.themeID = nil
            store.update(words)
            var mv = SlideElement(kind: .shape, box: Box(x: 1100, y: 60, w: 760, h: 428)); mv.shape = .rectangle; mv.fill = .black
            mv.source = .screen(front.id); mv.stroke = .white; mv.strokeWidth = 4
            var clock = SlideElement(text: "Service starts in {timer:\(store.show.timers.first?.name ?? "none")} · {time}", box: Box(x: 60, y: 900, w: 1800, h: 120), style: TextStyle())
            clock.style?.size = 60
            var self1 = SlideElement(kind: .shape, box: Box(x: 60, y: 60, w: 600, h: 338)); self1.source = .screen(other.id)
            let prop = Prop(name: "Multiview test", elements: [mv, clock, self1])
            store.editShow { $0.props.append(prop) }
            live.perform(.triggerSlide(presentation: words.id, index: 0))
            // The prop only on the other screen: show it, and check where it draws.
            live.perform(.toggleProp(prop.id))
            try? await Task.sleep(nanoseconds: 800_000_000)
            await hosted(ScreenComposite(screenID: other.id), CGSize(width: 960, height: 540), "multiview_window")
            let snap = OverlaySnapshot.take(screenID: other.id)
            r["multiview_ticks"] = snap.ticks
            let out = SnapshotOverlay(snapshot: snap).environment(\.buildNow, Date()).environment(\.screenContext, other.id)
            _ = png(ZStack { Color.black; out }, "multiview_output", scale: 0.5)
            TestPatterns.shared.set(front.id, .grid)
            await hosted(ScreenComposite(screenID: front.id), CGSize(width: 960, height: 540), "pattern_grid_window")
            r["pattern_in_snapshot"] = OverlaySnapshot.take(screenID: front.id).pattern == .grid
            TestPatterns.shared.set(front.id, .bars)
            _ = png(SnapshotOverlay(snapshot: OverlaySnapshot.take(screenID: front.id)).environment(\.buildNow, Date()), "pattern_bars_output", scale: 0.25)
            TestPatterns.shared.clear()
            r["tokens_filled"] = TextTokens.fill("{time} {date} {nope}") .contains("{nope}") && !TextTokens.fill("{time}").contains("{")
            var msg = MessageDef(name: "t", template: "{Name} at {time}")
            msg.template += ""
            r["message_fields_skip_live_tokens"] = msg.tokens == ["Name"]
            let car = MessageDef(name: "Vehicle", template: "{Message=Owner of a }")
            r["message_field_starts_filled"] = car.tokens == ["Message"] && car.start("Message") == "Owner of a "
                && car.render([:]) == "Owner of a " && car.render(["Message": "Owner of a blue Honda, please see an usher"]) == "Owner of a blue Honda, please see an usher"
            live.perform(.toggleProp(prop.id))
            live.perform(.clearAll)
            store.editShow { $0.props.removeAll { $0.id == prop.id } }
            store.delete(words.id)
        }

        // 10. Words formatted one by one.
        let plainText = "Grace changes everything"
        var spans = RichText.apply(nil, text: plainText, range: NSRange(location: 6, length: 7)) { $0.bold = true; $0.color = RGBA(r: 1, g: 0.8, b: 0.2) }
        r["rich_apply_splits_three"] = spans?.count == 3 && spans?[1].text == "changes" && spans?[1].bold == true
        spans = RichText.apply(spans, text: plainText, range: NSRange(location: 14, length: 10)) { $0.highlight = RGBA(r: 0.2, g: 0.5, b: 1, a: 0.85); $0.scale = 1.3 }
        let edited2 = "Grace really changes everything!"
        let moved = RichText.reconcile(spans ?? [], to: edited2)
        r["rich_follows_edit"] = moved?.map(\.text).joined() == edited2 && moved?.first(where: { $0.text.contains("changes") })?.bold == true
        r["rich_common_mixed"] = RichText.common(spans, text: plainText, range: NSRange(location: 0, length: 13)).bold == nil
        r["rich_all_plain_is_nil"] = RichText.apply(spans, text: plainText, range: NSRange(location: 0, length: (plainText as NSString).length)) { $0 = RunLook() } == nil
        var richEl = SlideElement(text: plainText, box: Box(x: 160, y: 380, w: 1600, h: 320)); richEl.spans = spans
        var italicEl = SlideElement(text: "struck, underlined and small", box: Box(x: 160, y: 760, w: 1600, h: 160))
        italicEl.spans = RichText.apply(nil, text: italicEl.text, range: NSRange(location: 0, length: 6)) { $0.strike = true }
        italicEl.spans = RichText.apply(italicEl.spans, text: italicEl.text, range: NSRange(location: 8, length: 10)) { $0.underline = true; $0.italic = true }
        italicEl.spans = RichText.apply(italicEl.spans, text: italicEl.text, range: NSRange(location: 23, length: 5)) { $0.scale = 0.6; $0.font = "Georgia" }
        _ = png(SlideCanvas(slide: Slide(elements: [richEl, italicEl]), theme: theme), "rich_text")
        var richBuild = theme; richBuild.text.animation = TextAnimation.presets[0].1
        _ = png(SlideCanvas(slide: Slide(elements: [richEl]), theme: richBuild).environment(\.buildStart, start).environment(\.buildNow, start.addingTimeInterval(0.25)), "rich_text_building")
        // Edit as text keeps the formatting.
        var fsong = Presentation(name: "Rich edit", kind: .song, groups: [SlideGroup(name: "Verse 1", color: .white, slides: [Slide(elements: [richEl])])])
        fsong = EditorView.merge(text: EditorView.asLyrics(fsong).replacingOccurrences(of: "Grace", with: "Your grace"), linesPerSlide: 0, into: fsong)
        let fe = fsong.groups.first?.slides.first?.elements.first
        r["edit_as_text_keeps_bold"] = fe?.text == "Your grace changes everything" && fe?.spans?.first(where: { $0.text == "changes" })?.bold == true

        // 11. On Each Next: Next takes a step for each paragraph before moving on.
        var stepped = theme.text; stepped.animation = TextAnimation.presets.first { $0.0 == "A line each Next" }!.1
        let three = "First point\nSecond point\nThird point"
        var clickEl = SlideElement(text: three); clickEl.style = stepped
        r["click_steps"] = Live.clickSteps(Slide(elements: [clickEl]), theme: theme)
        let clicked = SlideCanvas(slide: Slide(elements: [clickEl]), theme: theme).environment(\.buildStart, start)
        let c0 = ink(png(clicked.environment(\.buildNow, start.addingTimeInterval(2)), "click_0", scale: 0.25))
        let c1 = ink(png(clicked.environment(\.buildClicks, [start.addingTimeInterval(1)]).environment(\.buildNow, start.addingTimeInterval(3)), "click_1", scale: 0.25))
        let c3 = ink(png(clicked.environment(\.buildClicks, [1, 2, 3].map { start.addingTimeInterval($0) }).environment(\.buildNow, start.addingTimeInterval(6)), "click_3", scale: 0.25))
        r["click_reveals_in_steps"] = c0 < 0.001 && c1 > 0.001 && c3 > c1 * 2
        do {
            var p = Presentation(name: "Click test", kind: .message, groups: [SlideGroup(name: "Point", color: .white, slides: [Slide(elements: [clickEl]), Slide.text("After")])])
            p.themeID = nil
            store.update(p)
            live.perform(.triggerSlide(presentation: p.id, index: 0))
            live.perform(.next); live.perform(.next)
            let stillFirst = live.slide?.index == 0 && live.slideClicks.count == 2
            live.perform(.next); live.perform(.next)
            r["next_steps_then_moves"] = stillFirst && live.slide?.index == 1 && live.slideClicks.isEmpty
            live.perform(.clearAll)
            store.delete(p.id)
        }

        // Build out: the words leave the way they came.
        var outStyle = theme.text; var outAnim = TextAnimation(unit: .word, effect: .rise); outAnim.buildOut = true; outStyle.animation = outAnim
        var outEl = SlideElement(text: "Leaving words"); outEl.style = outStyle
        let leaving = SlideCanvas(slide: Slide(elements: [outEl]), theme: theme).environment(\.buildStart, start.addingTimeInterval(-60)).environment(\.buildEnd, start)
        let o0 = ink(png(leaving.environment(\.buildNow, start), "out_0", scale: 0.25))
        let o1 = ink(png(leaving.environment(\.buildNow, start.addingTimeInterval(0.25)), "out_1", scale: 0.25))
        let o2 = ink(png(leaving.environment(\.buildNow, start.addingTimeInterval(2)), "out_2", scale: 0.25))
        r["build_out_empties"] = o0 > 0.001 && o1 > 0 && o2 < 0.0005
        r["shown_slide_out_length"] = ShownSlide(slide: Slide(elements: [outEl]), theme: theme).outLength > 0

        // 12. Scrolling text and capitals.
        var ticker = SlideElement(text: "Welcome to church · Kids check in is open · Coffee in the lobby", box: Box(x: 0, y: 960, w: 1920, h: 120))
        ticker.style = TextStyle(); ticker.style?.size = 60; ticker.style?.scroll = TextScroll(); ticker.fill = RGBA(r: 0, g: 0, b: 0, a: 0.7)
        let tick = SlideCanvas(slide: Slide(elements: [ticker]), theme: theme, live: true)
        let a1 = png(tick.environment(\.buildNow, Date(timeIntervalSinceReferenceDate: 1000)), "ticker_a", scale: 0.25)
        let a2 = png(tick.environment(\.buildNow, Date(timeIntervalSinceReferenceDate: 1003)), "ticker_b", scale: 0.25)
        r["ticker_moves"] = a1 != nil && a2 != nil && a1!.dataProvider?.data != a2!.dataProvider?.data
        var capsStyle = TextStyle(); capsStyle.capitalization = .title
        r["caps_title"] = capsStyle.cased("amazing grace how sweet") == "Amazing Grace How Sweet"
        capsStyle.capitalization = .sentence
        r["caps_sentence"] = capsStyle.cased("AMAZING grace\nhow SWEET") == "Amazing grace\nHow sweet"

        // 13. Flip, feather, object shadow, letters filled with a picture.
        var flip = SlideElement(text: "FLIPPED", box: Box(x: 100, y: 100, w: 800, h: 300)); flip.flipX = true; flip.fill = RGBA(r: 0.2, g: 0.3, b: 0.5)
        var soft = SlideElement(kind: .shape, box: Box(x: 1000, y: 100, w: 800, h: 400)); soft.fill = RGBA(r: 0.9, g: 0.4, b: 0.2); soft.feather = 60
        var shadowed = SlideElement(kind: .shape, box: Box(x: 100, y: 550, w: 600, h: 400)); shadowed.fill = .white; shadowed.dropShadow = { var x = TextShadow(); x.blur = 30; x.y = 20; x.color = RGBA(r: 1, g: 0, b: 0, a: 1); return x }()
        var filled = SlideElement(text: "FILLED", box: Box(x: 800, y: 550, w: 1000, h: 400)); filled.style = TextStyle(); filled.style?.size = 200; filled.style?.weight = 900; filled.style?.shadow = false
        filled.source = .media(MediaRef(path: "#E8A33D", kind: .color)); filled.sourceFillsText = true
        _ = png(SlideCanvas(slide: Slide(elements: [flip, soft, shadowed, filled]), theme: theme, live: true), "object_effects")

        // 14. Loop players let go once nothing shows them.
        let before = LoopPlayers.shared.loaded
        _ = LoopPlayers.shared.retain("/tmp/cuescreens-no-such-loop.mov")
        let during = LoopPlayers.shared.loaded
        LoopPlayers.shared.release("/tmp/cuescreens-no-such-loop.mov")
        try? await Task.sleep(nanoseconds: 3_400_000_000)
        r["loop_player_released"] = during == before + 1 && LoopPlayers.shared.loaded == before
        // 15. Lists and a slide's own background.
        var listEl = SlideElement(text: "Pray\nRead\n\nServe", box: Box(x: 300, y: 200, w: 1300, h: 700)); listEl.style = TextStyle(); listEl.style?.list = .number; listEl.style?.hAlign = .leading
        var bgSlide = Slide(elements: [listEl]); bgSlide.background = RGBA(r: 0.1, g: 0.2, b: 0.4)
        _ = png(SlideCanvas(slide: bgSlide, theme: theme), "list_and_background")
        r["list_markers"] = ListStyle.number.marker(2) == "3.  " && ListStyle.letter.marker(1) == "b.  "
        r["lower_third_drops_background"] = bgSlide.flattened.background == nil
        // 16. Lower thirds.
        var ltInks: [String: [Double]] = [:]
        for (n, d) in LowerThird.starters.enumerated() {
            var series: [Double] = []
            for (i, t) in [0.1, 0.3, 2.0].enumerated() {
                let v = ZStack { Color.black; LowerThirdView(design: d, words: "Pastor Dave Johnson\nLead Pastor") }
                    .environment(\.buildStart, start).environment(\.buildNow, start.addingTimeInterval(t))
                series.append(ink(png(v, "lt\(n)_\(i)", scale: 0.4)))
            }
            let out = ZStack { Color.black; LowerThirdView(design: d, words: "Pastor Dave Johnson\nLead Pastor") }
                .environment(\.buildStart, start).environment(\.buildEnd, start.addingTimeInterval(3)).environment(\.buildNow, start.addingTimeInterval(5))
            series.append(ink(png(out, "lt\(n)_out", scale: 0.4)))
            ltInks[d.name] = series
        }
        r["lower_third_inks"] = ltInks
        r["lower_thirds_arrive_and_leave"] = ltInks.values.allSatisfy { v in v[2] > 0.002 && v[3] < 0.0005 }
        r["lower_third_split"] = LowerThird(name: "x").lines("A\nB\nC") == ("A", "B\nC")
        await hosted(LowerThirdEditor(design: .constant(LowerThird.starters[0])), CGSize(width: 1300, height: 900), "lower_third_editor")
        if let stream = store.show.screens.first(where: { $0.role == .audience && $0.name == "Stream" }) ?? store.show.screens.last(where: { $0.role == .audience }) {
            let lt = LowerThird.starters[0]
            let savedLooks = store.show.looks, savedLook = store.show.lookID
            store.editShow { s in
                s.lowerThirds.append(lt)
                var look = Look(name: "LT test"); var sl = ScreenLook(); sl.lowerThirdID = lt.id; look.screens[stream.id] = sl
                s.looks.append(look); s.lookID = look.id
            }
            var p = Presentation(name: "LT words", kind: .message, groups: [SlideGroup(name: "A", color: .white, slides: [Slide.text("Pastor Dave Johnson\nLead Pastor")])])
            p.themeID = nil
            store.update(p)
            live.perform(.triggerSlide(presentation: p.id, index: 0))
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await hosted(ScreenComposite(screenID: stream.id), CGSize(width: 960, height: 540), "lower_third_on_stream")
            let snap = OverlaySnapshot.take(screenID: stream.id)
            r["lower_third_in_snapshot"] = snap.slide?.lowerThird?.id == lt.id
            _ = png(ZStack { Color(white: 0.3); SnapshotOverlay(snapshot: snap).environment(\.buildNow, Date()) }, "lower_third_output", scale: 0.4)
            live.perform(.clearAll)
            store.delete(p.id)
            store.editShow { s in s.lowerThirds.removeAll { $0.id == lt.id }; s.looks = savedLooks; s.lookID = savedLook }
        }
        r["feed_kinds"] = FillFeeds.isFeed(MediaRef(path: "camera:x", kind: .camera)) && !FillFeeds.isFeed(MediaRef(path: "/a.mov", kind: .video))
        return r
    }
}
#endif
