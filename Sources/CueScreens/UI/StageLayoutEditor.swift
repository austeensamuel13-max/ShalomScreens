import SwiftUI

/// The stage layout, arranged by hand: drag an item to
/// move it, drag its corner to size it. Edges snap to the canvas, its centre
/// and the other items, with a guide line showing what they lined up with.
/// The selected item's settings sit beside the canvas.
struct StageLayoutEditor: View {
    @Binding var layout: StageLayout
    var store = Store.shared
    @State private var selection: UUID?
    @State private var dragStart: Box?
    @State private var guides: [Guide] = []

    struct Guide: Hashable { var vertical: Bool; var at: Double }

    private let snap = 14.0          // canvas pixels
    private let grid = 10.0

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                canvas
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .frame(minWidth: 360, maxWidth: .infinity)
                HStack(spacing: 8) {
                    Menu("Add item") {
                        ForEach(StageItemKind.allCases, id: \.self) { k in
                            Button(k.title) { add(k) }
                        }
                    }
                    .fixedSize()
                    ColorPicker("Background", selection: Binding(get: { layout.background.color }, set: { layout.background = RGBA($0) }))
                    Spacer()
                }
                Text("Drag to move, drag the corner to size. Edges snap; hold Option to place freely.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            }
            inspector.frame(width: 250)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Canvas

    private var canvas: some View {
        GeometryReader { geo in
            let s = geo.size.width / canvasSize.width
            ZStack(alignment: .topLeading) {
                layout.background.color
                    .contentShape(Rectangle())
                    .onTapGesture { selection = nil }
                ForEach($layout.items) { $item in
                    itemView($item, scale: s)
                }
                ForEach(guides, id: \.self) { g in
                    Rectangle().fill(Signal.accent)
                        .frame(width: g.vertical ? 1 : geo.size.width, height: g.vertical ? geo.size.height : 1)
                        .offset(x: g.vertical ? g.at * s : 0, y: g.vertical ? 0 : g.at * s)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .overlay(RoundedRectangle(cornerRadius: Signal.rSM).stroke(Signal.lineStrong))
        }
    }

    private func itemView(_ item: Binding<StageItem>, scale s: Double) -> some View {
        let it = item.wrappedValue
        let selected = selection == it.id
        return ZStack(alignment: .bottomTrailing) {
            CanvasFit(canvas: CGSize(width: it.box.w, height: it.box.h), background: .clear) {
                StageItemView(item: it)
            }
            .frame(width: it.box.w * s, height: it.box.h * s)
            .overlay(alignment: .topLeading) {
                LabelText(it.kind.title, size: 9)
                    .foregroundStyle(selected ? Signal.accent : Signal.inkSubtle)
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .background(Signal.surfaceSunken.opacity(0.85))
            }
            .overlay(Rectangle().stroke(selected ? Signal.accent : Signal.inkSubtle.opacity(0.5),
                                        style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: selected ? [] : [5, 4])))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { v in move(item, by: v.translation, scale: s) }
                .onEnded { _ in dragStart = nil; guides = [] })
            .simultaneousGesture(TapGesture().onEnded { selection = it.id })

            if selected {
                Rectangle().fill(Signal.accent)
                    .frame(width: 12, height: 12)
                    .offset(x: 6, y: 6)
                    .gesture(DragGesture(minimumDistance: 1)
                        .onChanged { v in resize(item, by: v.translation, scale: s) }
                        .onEnded { _ in dragStart = nil; guides = [] })
                    .onHover { inside in if inside { NSCursor.crosshair.push() } else { NSCursor.pop() } }
            }
        }
        .offset(x: it.box.x * s, y: it.box.y * s)
    }

    // MARK: Moving and sizing

    private var freehand: Bool { NSEvent.modifierFlags.contains(.option) }

    private func move(_ item: Binding<StageItem>, by t: CGSize, scale s: Double) {
        selection = item.wrappedValue.id
        if dragStart == nil { dragStart = item.wrappedValue.box }
        guard let start = dragStart else { return }
        var b = start
        b.x = start.x + t.width / s
        b.y = start.y + t.height / s
        var found: [Guide] = []
        if !freehand {
            b.x = snapped(b.x, b.w, vertical: true, id: item.wrappedValue.id, guides: &found)
            b.y = snapped(b.y, b.h, vertical: false, id: item.wrappedValue.id, guides: &found)
        }
        b.x = min(max(b.x, -b.w + 40), canvasSize.width - 40)
        b.y = min(max(b.y, -b.h + 40), canvasSize.height - 40)
        guides = found
        item.wrappedValue.box = b
    }

    private func resize(_ item: Binding<StageItem>, by t: CGSize, scale s: Double) {
        if dragStart == nil { dragStart = item.wrappedValue.box }
        guard let start = dragStart else { return }
        var b = start
        var right = start.x + start.w + t.width / s
        var bottom = start.y + start.h + t.height / s
        var found: [Guide] = []
        if !freehand {
            right = snapEdge(right, vertical: true, id: item.wrappedValue.id, guides: &found)
            bottom = snapEdge(bottom, vertical: false, id: item.wrappedValue.id, guides: &found)
        }
        b.w = max(60, right - b.x)
        b.h = max(40, bottom - b.y)
        guides = found
        item.wrappedValue.box = b
    }

    /// Where edges can land: the canvas edges and centre, and every other
    /// item's edges and centre.
    private func targets(vertical: Bool, excluding id: UUID) -> [Double] {
        let full = Double(vertical ? canvasSize.width : canvasSize.height)
        var t: [Double] = [0, full / 2, full]
        for other in layout.items where other.id != id {
            let a = vertical ? other.box.x : other.box.y
            let len = vertical ? other.box.w : other.box.h
            t += [a, a + len / 2, a + len]
        }
        return t
    }

    /// The item's start, moved so its start, centre or end meets a target.
    private func snapped(_ start: Double, _ len: Double, vertical: Bool, id: UUID, guides: inout [Guide]) -> Double {
        let ts = targets(vertical: vertical, excluding: id)
        var best: (delta: Double, at: Double)?
        for edge in [start, start + len / 2, start + len] {
            for t in ts where abs(t - edge) < snap && abs(t - edge) < abs(best?.delta ?? .infinity) {
                best = (t - edge, t)
            }
        }
        if let best { guides.append(Guide(vertical: vertical, at: best.at)); return start + best.delta }
        return (start / grid).rounded() * grid
    }

    private func snapEdge(_ edge: Double, vertical: Bool, id: UUID, guides: inout [Guide]) -> Double {
        let ts = targets(vertical: vertical, excluding: id)
        if let t = ts.min(by: { abs($0 - edge) < abs($1 - edge) }), abs(t - edge) < snap {
            guides.append(Guide(vertical: vertical, at: t))
            return t
        }
        return (edge / grid).rounded() * grid
    }

    // MARK: Items

    private func add(_ kind: StageItemKind) {
        let size: Double = [.clock, .timer, .groupName, .nextGroup, .playlistItem, .videoCountdown].contains(kind) ? 70 : 60
        let w: Double = [.currentText, .nextText, .notes, .currentSlide, .nextSlide, .stageMessage, .screen].contains(kind) ? 900 : 480
        let h: Double = kind == .screen ? 506 : [.currentText, .nextText, .notes, .currentSlide, .nextSlide].contains(kind) ? 420 : 140
        var item = StageItem(kind: kind, box: Box(x: (canvasSize.width - w) / 2, y: (canvasSize.height - h) / 2, w: w, h: h),
                             size: size, timerID: kind == .timer ? store.show.timers.first?.id : nil)
        if kind == .screen { item.screenID = store.show.screens.first { $0.role == .audience }?.id }
        layout.items.append(item)
        selection = item.id
    }

    @ViewBuilder private var inspector: some View {
        if let i = layout.items.firstIndex(where: { $0.id == selection }) {
            let item = $layout.items[i]
            VStack(alignment: .leading, spacing: 10) {
                Caps("Item")
                Picker("", selection: item.kind) {
                    ForEach(StageItemKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden()
                if item.wrappedValue.kind == .timer {
                    Picker("Timer", selection: item.timerID) {
                        ForEach(store.show.timers) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                if item.wrappedValue.kind == .screen {
                    Picker("Screen", selection: item.screenID) {
                        ForEach(store.show.screens.filter { $0.role == .audience }) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Text("Everything that screen shows, live: for a multiview or a confidence monitor.")
                        .font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
                }
                if item.wrappedValue.kind == .currentText || item.wrappedValue.kind == .nextText {
                    Toggle("Chords above the words", isOn: item.showChords).toggleStyle(.checkbox)
                    Toggle("Nashville numbers", isOn: item.numbers).toggleStyle(.checkbox)
                }
                HStack {
                    Text("Text size")
                    TextField("", value: item.size, format: .number).frame(width: 56)
                    Stepper("", value: item.size, in: 10...400, step: 4).labelsHidden()
                    ColorPicker("", selection: Binding(get: { item.wrappedValue.color.color }, set: { item.wrappedValue.color = RGBA($0) })).labelsHidden()
                }
                Caps("Position")
                BoxEditor(box: item.box)
                HStack(spacing: 6) {
                    PillButton(title: "Centre") { item.wrappedValue.box.x = (canvasSize.width - item.wrappedValue.box.w) / 2 }
                    PillButton(title: "Full width") { item.wrappedValue.box.x = 40; item.wrappedValue.box.w = canvasSize.width - 80 }
                }
                HStack(spacing: 6) {
                    PillButton(title: "To front") { let it = layout.items.remove(at: i); layout.items.append(it) }
                    PillButton(title: "To back") { let it = layout.items.remove(at: i); layout.items.insert(it, at: 0) }
                }
                HStack(spacing: 6) {
                    PillButton(title: "Duplicate") {
                        var c = layout.items[i]; c.id = UUID(); c.box.x += 40; c.box.y += 40
                        layout.items.append(c); selection = c.id
                    }
                    PillButton(title: "Delete", quiet: true) { layout.items.remove(at: i); selection = nil }
                }
            }
            .font(Signal.bodySm)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Caps("Items")
                ForEach(layout.items) { it in
                    Button { selection = it.id } label: {
                        HStack { Text(it.kind.title); Spacer() }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).font(Signal.bodySm)
                }
                Text("Click an item on the canvas or in this list to change it.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            }
        }
    }
}
