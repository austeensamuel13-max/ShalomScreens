import SwiftUI

/// One layer of a screen that changes with a transition. It keeps the
/// pictures that are still on their way out and draws each one part way
/// through the change, from `Transition.look`, the same maths the video
/// outputs use. Opaque layers (media) leave the old picture whole underneath
/// while the new one comes in, so a dissolve never dips toward black;
/// see-through layers (text) mix the two evenly, so anything both share (a
/// theme background, a lower third bar) stays put.
struct LayerTransition<Item: Equatable, Content: View>: View {
    /// What identifies the picture: a change of key is a change on screen.
    var key: AnyHashable?
    var item: Item?
    var transition: Transition
    var opaque: Bool
    /// Seconds a leaving picture keeps playing its own way out (text build out), drawn whole meanwhile.
    var exitLength: (Item) -> Double = { _ in 0 }
    @ViewBuilder var content: (Item) -> Content

    struct Entry: Identifiable {
        let id = UUID()
        var key: AnyHashable?
        var item: Item?
        var start: Date
        var transition: Transition
    }

    @State private var entries: [Entry] = []
    @State private var settled = true

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: settled)) { ctx in
            ZStack(alignment: .topLeading) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, e in
                    if let it = e.item {
                        let list = shown
                        let next = i + 1 < list.count ? list[i + 1] : nil
                        let look = Transition.look(own: e.transition, enter: progress(e, ctx.date),
                                                   next: next?.transition, exit: next.map { progress($0, ctx.date) },
                                                   nextIsEmpty: next.map { $0.item == nil } ?? false, opaque: opaque)
                        if let next, exiting(it, next: next, at: ctx.date) {
                            // Its words build out on their own; the transition waits for them.
                            content(it)
                                .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
                                .environment(\.buildEnd, next.start)
                        } else if look.visible {
                            content(it)
                                .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
                                .modifier(LookEffect(look: look))
                                // See-through layers add the two pictures in a dissolve: an even mix.
                                .blendMode(!opaque && i > 0 && next == nil && Self.mixes(e.transition) && look.opacity < 1 ? .plusLighter : .normal)
                        }
                    }
                }
            }
            .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
            .compositingGroup()
        }
        .onAppear { if entries.isEmpty { entries = [Entry(key: key, item: item, start: .distantPast, transition: transition)] } }
        .onChange(of: key) { _, k in push(k) }
        .onChange(of: item) { _, it in
            // The same picture edited in place (new words on the live slide): no transition.
            if let last = entries.indices.last, entries[last].key == key { entries[last].item = it }
        }
    }

    /// Before the first appearance, show the item as it is.
    private var shown: [Entry] { entries.isEmpty ? [Entry(key: key, item: item, start: .distantPast, transition: transition)] : entries }

    static func mixes(_ t: Transition) -> Bool { t.kind == .dissolve || t.kind == .zoom }

    private func exiting(_ it: Item, next: Entry, at now: Date) -> Bool {
        let len = exitLength(it)
        return len > 0 && now.timeIntervalSince(next.start) < len
    }

    private func progress(_ e: Entry, _ now: Date) -> Double {
        let d = e.transition.seconds
        return d < 0.01 ? 1 : now.timeIntervalSince(e.start) / d
    }

    private func push(_ k: AnyHashable?) {
        let t = transition
        // Nothing to fade from (an empty layer going empty) needs no entry.
        if entries.last?.item == nil && item == nil { return }
        entries.append(Entry(key: k, item: item, start: Date(), transition: t))
        settled = t.seconds < 0.01
        prune()
        let id = entries.last?.id
        let exit = entries.dropLast().compactMap(\.item).map(exitLength).max() ?? 0
        if exit > 0 { settled = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + max(t.seconds, exit) + 0.05) {
            prune()
            if entries.last?.id == id { settled = true }
        }
    }

    /// Drops every picture that the newest finished one now covers.
    private func prune() {
        let now = Date()
        guard var i = entries.lastIndex(where: { progress($0, now) >= 1 }), i > 0 else { return }
        // Never drop a picture still building out.
        for j in 0..<i where j + 1 < entries.count {
            if let it = entries[j].item, exiting(it, next: entries[j + 1], at: now) { i = j; break }
        }
        if i > 0 { entries.removeFirst(i) }
    }
}

/// `Transition.Look` as view modifiers, on the 1920 by 1080 canvas.
struct LookEffect: ViewModifier {
    var look: Transition.Look

    func body(content: Content) -> some View {
        let w = canvasSize.width, h = canvasSize.height
        content
            .scaleEffect(look.scale)
            .offset(x: look.offset.dx * w, y: look.offset.dy * h)
            .mask(alignment: .topLeading) {
                if let r = look.reveal {
                    Rectangle().frame(width: max(0, r.width * w), height: max(0, r.height * h))
                        .offset(x: r.minX * w, y: r.minY * h)
                } else {
                    Rectangle()
                }
            }
            .opacity(look.opacity)
    }
}
