import SwiftUI

/// A song's slide timing, laid out to adjust by hand (open a timeline and nudge some or all
/// of the timings earlier or later). Each slide is a marker on the track with Director's sections behind it;
/// select one, several or all and nudge them earlier or later, drag a marker, or type a time. Every change saves at
/// once (a song timed from Director's map becomes timed by hand), and Revert puts back what was there on opening.
struct TimingEditor: View {
    let presentationID: UUID
    @Environment(\.dismiss) private var dismiss
    var store = Store.shared
    var sync = PlaybackSync.shared
    @State private var selected = Set<Int>()           // play order indices
    @State private var original: [SlideCue]?
    @State private var originalFromMap = false
    @State private var typing: [Int: String] = [:]
    @State private var dragging: (index: Int, start: Double, now: Double)?   // a marker being dragged: saved when let go
    @State private var zoom: CGFloat = 1                // 1 is the whole song across; up to 24 times closer
    @State private var pinchFrom: CGFloat?
    @State private var follow = true                   // keep Director's playhead in view while it plays
    @State private var jumpTo: String?                  // a marker to bring into view (a row was clicked)
    static let barHeight: CGFloat = 96

    var body: some View {
        if let p = store.presentation(presentationID) {
            content(p)
        } else {
            Text("This song was removed.").padding(40)
        }
    }

    private func content(_ p: Presentation) -> some View {
        let slides = p.ordered()
        var times = Dictionary(p.timedOrder().map { ($0.index, $0.time) }, uniquingKeysWith: { a, _ in a })
        if let d = dragging { times[d.index] = d.now }
        let sections = DirectorFeed.shared.sections(forTitle: p.name)
        // The track's length: Director's own, else where its sections and the slides reach. Director's last section has
        // no end (infinity), which put every marker at 0:00.
        let reach = [sections.last?.end, sections.last.map { $0.start + 20 }, (times.values.max() ?? 0) + 10, sync.presentationID == p.id ? sync.length : nil, 30]
        let length = reach.compactMap { $0 }.filter(\.isFinite).max() ?? 30
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Caps("Timing")
                    Text(p.name).font(Signal.subheading)
                }
                Spacer()
                Text("\(times.count) of \(slides.count) slides timed").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            }
            zoomBar(p)
            strip(p, slides: slides, times: times, sections: sections, length: length)
                .frame(height: Self.barHeight + 14)
            nudgeBar(p, times: times)
            list(p, slides: slides, times: times)
            HStack {
                Text("Every change saves at once. Slides also come up \(String(format: "%.1f", store.show.control.slideLead)) s early during playback (Sync panel).")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                Spacer()
                Button("Revert") { revert(p) }.disabled(original == nil || original == p.timeline)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(minWidth: 760, minHeight: 600)
        .onAppear { if original == nil { original = p.timeline; originalFromMap = p.timelineFromMap } }
    }

    // MARK: The track, the sections and a marker per timed slide

    private func zoomBar(_ p: Presentation) -> some View {
        HStack(spacing: 8) {
            Text("Zoom").font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
            Button { zoom = max(1, zoom / 1.5) } label: { Image(systemName: "minus.magnifyingglass") }.buttonStyle(.plain)
            Slider(value: Binding(get: { log2(zoom) }, set: { zoom = pow(2, $0) }), in: 0...log2(24)).frame(width: 180)
            Button { zoom = min(24, zoom * 1.5) } label: { Image(systemName: "plus.magnifyingglass") }.buttonStyle(.plain)
            Button("Whole song") { zoom = 1 }.controlSize(.small).disabled(zoom == 1)
            Text(String(format: "%.0f×", zoom)).font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle).frame(width: 30, alignment: .leading)
            Spacer()
            if sync.presentationID == p.id {
                Toggle("Follow the playhead", isOn: $follow).toggleStyle(.checkbox).font(Signal.sans(11))
            }
            Text("Pinch or use the slider to zoom; scroll sideways to move along the song.").font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle)
        }
    }

    private func strip(_ p: Presentation, slides: [PlaySlide], times: [Int: Double], sections: [SlidesFromAudio.Section], length: Double) -> some View {
        GeometryReader { g in
            let w = max(1, g.size.width) * zoom
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: true) {
                    stripBody(p, slides: slides, times: times, sections: sections, length: length, w: w)
                        .frame(width: w, height: Self.barHeight, alignment: .topLeading)
                }
                .onChange(of: jumpTo) { _, id in if let id { withAnimation { proxy.scrollTo(id, anchor: .center) }; jumpTo = nil } }
                .onChange(of: Int(sync.position * 2)) { _, _ in
                    if follow, zoom > 1, sync.playing, sync.presentationID == p.id { proxy.scrollTo("playhead", anchor: .center) }
                }
                .onChange(of: zoom) { _, _ in
                    // Zooming keeps the selection (or the playhead) in view.
                    if let i = selected.min() { proxy.scrollTo("m\(i)", anchor: .center) }
                    else if sync.presentationID == p.id { proxy.scrollTo("playhead", anchor: .center) }
                }
            }
            .gesture(MagnifyGesture()
                .onChanged { v in let from = pinchFrom ?? zoom; pinchFrom = from; zoom = min(24, max(1, from * v.magnification)) }
                .onEnded { _ in pinchFrom = nil })
        }
    }

    /// Marks along the bottom, finer as the song is zoomed: at least 60 points apart.
    private func ruler(length: Double, w: CGFloat) -> some View {
        func x(_ t: Double) -> CGFloat { CGFloat(t / length) * w }
        let perSecond = Double(w) / length
        let step = [0.5, 1, 2, 5, 10, 15, 30, 60].first { $0 * perSecond >= 60 } ?? 60
        let marks = Array(stride(from: 0.0, through: length, by: step))
        return ForEach(marks, id: \.self) { t in
            Rectangle().fill(Signal.inkSubtle.opacity(0.5)).frame(width: 1, height: 6).offset(x: x(t), y: Self.barHeight - 20)
            Text(step < 1 ? String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) : String(format: "%d:%02d", Int(t) / 60, Int(t) % 60))
                .font(Signal.mono(9)).foregroundStyle(Signal.inkSubtle).fixedSize().offset(x: x(t) + 2, y: Self.barHeight - 14)
        }
    }

    private func stripBody(_ p: Presentation, slides: [PlaySlide], times: [Int: Double], sections: [SlidesFromAudio.Section], length: Double, w: CGFloat) -> some View {
        func x(_ t: Double) -> CGFloat { CGFloat(t / length) * w }
        return ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4).fill(Signal.surfaceSunken)
                ruler(length: length, w: w)
                ForEach(Array(sections.enumerated()), id: \.offset) { i, s0 in
                    let s = SlidesFromAudio.Section(name: s0.name, start: s0.start, end: s0.end.isFinite ? s0.end : length)
                    Rectangle().fill(i % 2 == 0 ? Signal.accent.opacity(0.08) : Color.clear)
                        .frame(width: max(1, x(s.end) - x(s.start)), height: 20).offset(x: x(s.start))
                    Text(s.name).font(Signal.sans(9)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
                        .frame(width: max(1, x(s.end) - x(s.start) - 4), alignment: .leading).offset(x: x(s.start) + 3, y: 4)
                }
                ForEach(slides.filter { times[$0.index] != nil }, id: \.index) { ps in
                    let t = times[ps.index]!
                    let on = selected.contains(ps.index)
                    VStack(spacing: 2) {
                        Rectangle().fill(on ? Signal.accent : Signal.ink.opacity(0.55)).frame(width: on ? 3 : 2, height: 34)
                        Text("\(ps.index + 1)").font(Signal.mono(9)).foregroundStyle(on ? Signal.accent : Signal.inkMuted)
                    }
                    .frame(width: 18)
                    .contentShape(Rectangle())
                    .offset(x: x(t) - 9, y: 22)
                    .background(alignment: .topLeading) { Color.clear.frame(width: 1, height: 1).position(x: x(t), y: 1).id("m\(ps.index)") }
                    .gesture(DragGesture(minimumDistance: 2)
                        .onChanged { v in
                            if dragging?.index != ps.index { dragging = (ps.index, t, t); selected = [ps.index] }
                            if let d = dragging { dragging?.now = max(0, d.start + Double(v.translation.width / w) * length) }
                        }
                        .onEnded { _ in
                            if let d = dragging { set(p, index: d.index, to: d.now) }
                            dragging = nil
                        })
                    .onTapGesture { toggle(ps.index, extend: NSEvent.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.shift)) }
                    .help("Slide \(ps.index + 1), \(ps.group.name): \(Self.clock(t)). Drag to move it.")
                }
                if sync.presentationID == p.id {
                    Rectangle().fill(Signal.danger).frame(width: 2, height: Self.barHeight).offset(x: x(sync.position))
                    Color.clear.frame(width: 1, height: 1).position(x: x(sync.position), y: 1).id("playhead")
                }
            }
    }

    // MARK: Nudging

    private func nudgeBar(_ p: Presentation, times: [Int: Double]) -> some View {
        let targets = selected.isEmpty ? Set(times.keys) : selected.filter { times[$0] != nil }
        return HStack(spacing: 6) {
            Text(selected.isEmpty ? "All slides:" : "\(targets.count) selected:").font(Signal.sans(12)).foregroundStyle(Signal.inkMuted)
                .frame(width: 92, alignment: .leading)
            ForEach([-1.0, -0.5, -0.1], id: \.self) { d in
                Button(String(format: "%.1f s", d)) { nudge(p, targets, by: d) }.help("Earlier by \(String(format: "%.1f", -d)) s")
            }
            Text("earlier · later").font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle)
            ForEach([0.1, 0.5, 1.0], id: \.self) { d in
                Button(String(format: "+%.1f s", d)) { nudge(p, targets, by: d) }.help("Later by \(String(format: "%.1f", d)) s")
            }
            Spacer()
            Button("Select all") { selected = Set(times.keys) }
            Button("Select none") { selected = [] }.disabled(selected.isEmpty)
            Button("Untime", role: .destructive) { untime(p, selected) }.disabled(selected.isEmpty)
                .help("Take the time off the selected slides; they then come up only when clicked")
        }
        .controlSize(.small)
        .disabled(targets.isEmpty)
    }

    // MARK: Every slide, with its time to type

    private func list(_ p: Presentation, slides: [PlaySlide], times: [Int: Double]) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(slides, id: \.index) { ps in
                    let on = selected.contains(ps.index)
                    HStack(spacing: 10) {
                        Text("\(ps.index + 1)").font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle).frame(width: 26, alignment: .trailing)
                        Text(ps.group.name).font(Signal.sans(12, .semibold)).frame(width: 110, alignment: .leading).lineLimit(1)
                        Text(ps.slide.plainText.replacingOccurrences(of: "\n", with: " / ")).font(Signal.sans(12)).foregroundStyle(Signal.inkMuted)
                            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        TextField("not timed", text: Binding(get: { typing[ps.index] ?? times[ps.index].map(Self.clock) ?? "" },
                                                             set: { typing[ps.index] = $0 }))
                            .textFieldStyle(.roundedBorder).font(Signal.mono(11)).frame(width: 90)
                            .onSubmit { commitTyped(p, ps.index) }
                    }
                    .padding(.vertical, 5).padding(.horizontal, 8)
                    .background(on ? Signal.accent.opacity(0.14) : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { toggle(ps.index, extend: NSEvent.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.shift)); jumpTo = "m\(ps.index)" }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(Signal.surface))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Brand.line))
    }

    // MARK: Changes

    private func toggle(_ i: Int, extend: Bool) {
        if extend { if selected.contains(i) { selected.remove(i) } else { selected.insert(i) } }
        else { selected = selected == [i] ? [] : [i] }
    }

    private func edit(_ p: Presentation, _ change: (inout [SlideCue]) -> Void) {
        guard var q = store.presentation(p.id) else { return }
        change(&q.timeline)
        q.timelineFromMap = false
        store.update(q)
    }

    private func set(_ p: Presentation, index: Int, to t: Double) {
        guard let (sid, n) = p.occurrence(at: index) else { return }
        edit(p) { tl in
            tl.removeAll { $0.slideID == sid && $0.occurrence == n }
            tl.append(SlideCue(slideID: sid, occurrence: n, time: (max(0, t) * 100).rounded() / 100))
        }
        typing[index] = nil
    }

    private func nudge(_ p: Presentation, _ indices: Set<Int>, by d: Double) {
        let keys = Set(indices.compactMap { p.occurrence(at: $0).map { "\($0.0)#\($0.1)" } })
        edit(p) { tl in
            for k in tl.indices where keys.contains("\(tl[k].slideID)#\(tl[k].occurrence)") {
                tl[k].time = (max(0, tl[k].time + d) * 100).rounded() / 100
            }
        }
        typing = [:]
    }

    private func untime(_ p: Presentation, _ indices: Set<Int>) {
        let keys = Set(indices.compactMap { p.occurrence(at: $0).map { "\($0.0)#\($0.1)" } })
        edit(p) { tl in tl.removeAll { keys.contains("\($0.slideID)#\($0.occurrence)") } }
        selected = []
    }

    private func commitTyped(_ p: Presentation, _ index: Int) {
        guard let text = typing[index] else { return }
        if text.trimmingCharacters(in: .whitespaces).isEmpty { untime(p, [index]); typing[index] = nil; return }
        if let t = Self.seconds(text) { set(p, index: index, to: t) } else { typing[index] = nil }
    }

    private func revert(_ p: Presentation) {
        guard let o = original, var q = store.presentation(p.id) else { return }
        q.timeline = o; q.timelineFromMap = originalFromMap
        store.update(q); typing = [:]
    }

    /// 1:23.4 (or 83.4)
    static func clock(_ t: Double) -> String { String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) }
    static func seconds(_ s: String) -> Double? {
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: ":")
        if parts.count == 2, let m = Double(parts[0]), let sec = Double(parts[1]) { return m * 60 + sec }
        if parts.count == 1 { return Double(parts[0]) }
        return nil
    }
}
