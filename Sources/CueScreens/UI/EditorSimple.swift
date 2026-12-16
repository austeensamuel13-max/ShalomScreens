import SwiftUI
import AppKit

/// The simple slide editor. Most editing is done by the assistant; this is for quick tweaks by hand:
/// slide thumbnails and the slide's layers on the left, the slide large in the middle (click a text box,
/// then click it again to type), and one formatting bar on top. The full editor is behind More.

// MARK: Format bar

/// Formatting for what is picked on the slide: text boxes (font, size, style, colour, alignment, line
/// spacing, and Outline, Bar and Shadow for words over bright pictures) or shapes (fill, border, corners).
/// With nothing picked, text formatting applies to every text box on the slide.
struct FormatBar: View {
    @Binding var slide: Slide
    @Binding var presentation: Presentation
    @Binding var selection: Set<UUID>
    var theme: Theme
    var store = Store.shared
    /// Outline and Bar options open as a second row under the bar, not a popover.
    enum Panel { case none, outline, bar }
    @State private var panel: Panel = .none
    @State private var note: String?

    static let families: [String] = NSFontManager.shared.availableFontFamilies.sorted()

    private var picked: [SlideElement] { slide.elements.filter { selection.contains($0.id) } }
    private var textTargets: [UUID] {
        let t = picked.filter { $0.kind == .text }.map(\.id)
        return !t.isEmpty || !picked.isEmpty ? t : slide.elements.filter { $0.kind == .text }.map(\.id)
    }
    private var shapeTargets: [UUID] { picked.filter { $0.kind == .shape }.map(\.id) }
    /// The style shown: the first target's.
    private var style: TextStyle {
        slide.elements.first { textTargets.contains($0.id) }?.textStyle(theme.text) ?? theme.text
    }

    /// Changes the style of every target text box (taking it off the theme for that box).
    private func edit(_ change: (inout TextStyle) -> Void) {
        for i in slide.elements.indices where textTargets.contains(slide.elements[i].id) {
            var st = slide.elements[i].style ?? theme.text
            change(&st)
            slide.elements[i].style = st
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if !shapeTargets.isEmpty && textTargets.isEmpty { shapeTools }
                else if textTargets.isEmpty && picked.isEmpty { EmptyView() }
                else if textTargets.isEmpty {
                    Text(picked.count == 1 ? "\(picked[0].kind == .media || picked[0].kind == .image ? "Picture or video" : "Object") picked: drag to move, handles to size" : "\(picked.count) objects picked")
                        .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                }
                else { textTools }
                Spacer(minLength: 8)
                if let note { Text(note).font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle).lineLimit(1) }
                if !selection.isEmpty { group {
                    iconButton("trash", on: false, help: "Delete what is picked (Delete key)") {
                        slide.elements.removeAll { selection.contains($0.id) && !$0.locked }
                        selection = selection.filter { id in slide.elements.contains { $0.id == id } }
                    }
                } }
            }
            .padding(.horizontal, 12).frame(height: 40)
            if panel != .none && !textTargets.isEmpty {
                HStack(spacing: 10) {
                    if panel == .outline { outlineRow(style) } else { barRow(style) }
                    Spacer()
                    Button { panel = .none } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(Signal.inkSubtle).help("Close")
                }
                .font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
                .padding(.horizontal, 14).frame(height: 34)
                .background(Signal.surfaceRaised.opacity(0.25))
            }
        }
    }

    /// Four controls. Font and size, style and colour, alignment, readability.
    @ViewBuilder private var textTools: some View {
        let st = style
        group {
            Menu {
                Menu("Font") { ForEach(Self.families, id: \.self) { f in Button(f) { edit { $0.font = f } } } }
                Divider()
                ForEach([48, 56, 64, 72, 80, 88, 96, 110, 120, 140, 160], id: \.self) { n in
                    Button { edit { $0.size = Double(n) } } label: { Text(Int(st.size) == n ? "✓ \(n)" : "    \(n)") }
                }
                Divider()
                Button("Smaller") { edit { $0.size = max(8, $0.size - 4) } }
                Button("Bigger") { edit { $0.size += 4 } }
            } label: { menuLabel("\(st.font) · \(Int(st.size))", width: 0) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Font and size")
        }
        group {
            iconButton("bold", on: st.weight >= 600, help: "Bold") { edit { $0.weight = $0.weight >= 600 ? 400 : 700 } }
            iconButton("italic", on: st.italic, help: "Italic") { edit { $0.italic.toggle() } }
            ColorPicker("", selection: Binding(get: { st.color.color }, set: { c in edit { $0.color = RGBA(c) } }))
                .labelsHidden().frame(width: 30).help("Text colour")
        }
        group {
            Menu {
                Section("Across") {
                    Toggle("Left", isOn: Binding(get: { st.hAlign == .leading }, set: { _ in edit { $0.hAlign = .leading } }))
                    Toggle("Center", isOn: Binding(get: { st.hAlign == .center }, set: { _ in edit { $0.hAlign = .center } }))
                    Toggle("Right", isOn: Binding(get: { st.hAlign == .trailing }, set: { _ in edit { $0.hAlign = .trailing } }))
                }
                Section("Up and down") {
                    Toggle("Top", isOn: Binding(get: { st.vAlign == .top }, set: { _ in edit { $0.vAlign = .top } }))
                    Toggle("Middle", isOn: Binding(get: { st.vAlign == .middle }, set: { _ in edit { $0.vAlign = .middle } }))
                    Toggle("Bottom", isOn: Binding(get: { st.vAlign == .bottom }, set: { _ in edit { $0.vAlign = .bottom } }))
                }
                Divider()
                Menu("Line spacing (\(Int(st.lineSpacing)))") {
                    ForEach([-10, 0, 8, 16, 24, 36, 48], id: \.self) { n in Button("\(n)") { edit { $0.lineSpacing = Double(n) } } }
                }
                Toggle("All caps", isOn: Binding(get: { st.uppercase }, set: { v in edit { $0.uppercase = v } }))
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: st.hAlign == .leading ? "text.alignleft" : (st.hAlign == .trailing ? "text.alignright" : "text.aligncenter"))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Signal.inkSubtle)
                }
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Signal.inkMuted).padding(.horizontal, 6).frame(height: 24)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Alignment, line spacing and caps")
        }
        // Readability, for words over bright pictures on a weak projector.
        let any = st.outline > 0 || st.lineBox != nil || picked.first?.fill != nil || st.shadow
        group {
            Menu {
                Toggle("Outline", isOn: Binding(get: { st.outline > 0 }, set: { v in edit { $0.outline = v ? max(3, $0.outline) : 0 } }))
                Section("Bar behind the words") {
                    Toggle("Off", isOn: Binding(get: { st.lineBox == nil && picked.first?.fill == nil }, set: { _ in edit { $0.lineBox = nil }; setBoxFill(nil) }))
                    Toggle("Behind each line", isOn: Binding(get: { st.lineBox != nil }, set: { _ in edit { $0.lineBox = $0.lineBox ?? LineBox() }; setBoxFill(nil) }))
                    Toggle("Whole box", isOn: Binding(get: { picked.first?.fill != nil }, set: { _ in edit { $0.lineBox = nil }; setBoxFill(LineBox().color) }))
                }
                Toggle("Shadow", isOn: Binding(get: { st.shadow }, set: { v in edit { $0.shadow = v } }))
                Divider()
                Button("Outline options…") { panel = .outline; if st.outline == 0 { edit { $0.outline = 3 } } }
                Button("Bar options…") { panel = .bar; if st.lineBox == nil && picked.first?.fill == nil { edit { $0.lineBox = LineBox() } } }
                Divider()
                Button("Use on every slide of \(presentation.name)") { applyToPresentation() }
                Button("Save to the theme (\(store.baseTheme(for: presentation).name))") { saveToTheme() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "circle.lefthalf.filled")
                    Text("Readability")
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Signal.inkSubtle)
                }
                .font(Signal.sans(11, .medium)).foregroundStyle(any ? Signal.accent : Signal.inkMuted)
                .padding(.horizontal, 6).frame(height: 24)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Outline, a bar behind the words, or a shadow, for words over bright pictures")
        }
    }

    // MARK: Option rows

    @ViewBuilder private func outlineRow(_ st: TextStyle) -> some View {
        Caps("Outline")
        Text("Thickness")
        Slider(value: Binding(get: { st.outline }, set: { v in edit { $0.outline = v } }), in: 0...16).frame(width: 140)
            .help("How thick the outline around the words is")
        Text("\(Int(st.outline))").monospacedDigit().frame(width: 20)
        Text("Colour")
        ColorPicker("", selection: Binding(get: { st.outlineColor.color }, set: { c in edit { $0.outlineColor = RGBA(c) } })).labelsHidden()
            .help("Outline colour")
        Button("Off") { edit { $0.outline = 0 }; panel = .none }.buttonStyle(.link)
            .help("Take the outline off and close these options")
    }

    @ViewBuilder private func barRow(_ st: TextStyle) -> some View {
        let box = st.lineBox ?? LineBox()
        let wholeBox = picked.first?.fill != nil
        Caps("Bar")
        Picker("", selection: Binding(get: { st.lineBox != nil ? 1 : (wholeBox ? 2 : 0) }, set: { v in
            switch v {
            case 1: edit { $0.lineBox = $0.lineBox ?? LineBox() }; setBoxFill(nil)
            case 2: edit { $0.lineBox = nil }; setBoxFill(box.color)
            default: edit { $0.lineBox = nil }; setBoxFill(nil)
            }
        })) {
            Text("Off").tag(0)
            Text("Each line").tag(1)
            Text("Whole box").tag(2)
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
        .help("No bar, a bar behind each line of words, or one bar filling the whole text box")
        ColorPicker("", selection: Binding(get: { box.color.color }, set: { c in
            let col = RGBA(c)
            edit { if let a = $0.lineBox?.color.a { $0.lineBox?.color = RGBA(r: col.r, g: col.g, b: col.b, a: a) } }
            if wholeBox { setBoxFill(RGBA(r: col.r, g: col.g, b: col.b, a: picked.first?.fill?.a ?? 0.6)) }
        })).labelsHidden().help("Bar colour")
        Text("Opacity")
        Slider(value: Binding(get: { wholeBox ? (picked.first?.fill?.a ?? 0.6) : box.color.a }, set: { a in
            edit { $0.lineBox?.color.a = a }
            if wholeBox, let f = picked.first?.fill { setBoxFill(RGBA(r: f.r, g: f.g, b: f.b, a: a)) }
        }), in: 0.1...1).frame(width: 90)
        .help("How solid the bar is")
        if st.lineBox != nil {
            Text("Padding")
            Slider(value: Binding(get: { box.padding }, set: { v in edit { $0.lineBox?.padding = v } }), in: 0...60).frame(width: 80)
                .help("Space between the words and the edge of the bar")
            Text("Corners")
            Slider(value: Binding(get: { box.radius }, set: { v in edit { $0.lineBox?.radius = v } }), in: 0...30).frame(width: 70)
                .help("How rounded the bar's corners are")
        }
    }

    private func menuLabel(_ t: String, width: CGFloat) -> some View {
        HStack(spacing: 4) {
            Text(t).lineLimit(1).frame(minWidth: width, alignment: .leading)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Signal.inkSubtle)
        }
        .font(Signal.sans(11, .medium)).foregroundStyle(Signal.ink).padding(.horizontal, 6).frame(height: 24)
    }

    /// Controls that belong together sit in one rounded tray.
    private func group<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 1) { c() }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surfaceRaised.opacity(0.8)))
    }

    private var divider: some View { Rectangle().fill(Signal.line).frame(width: 1, height: 14).padding(.horizontal, 2) }

        @ViewBuilder private var shapeTools: some View {
        let e = picked.first { $0.kind == .shape }
        Text("Shape").font(Signal.sans(11, .semibold)).foregroundStyle(Signal.inkMuted)
        divider
        Text("Fill").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
        ColorPicker("", selection: Binding(get: { e?.fill?.color ?? .clear }, set: { c in editShapes { $0.fill = RGBA(c) } }), supportsOpacity: true)
            .labelsHidden().frame(width: 28).help("Fill colour")
        divider
        Text("Border").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
        ColorPicker("", selection: Binding(get: { e?.stroke?.color ?? .white }, set: { c in editShapes { $0.stroke = RGBA(c); if $0.strokeWidth == 0 { $0.strokeWidth = 4 } } }))
            .labelsHidden().frame(width: 28).help("Border colour")
        Menu {
            ForEach([0, 2, 4, 6, 10, 16], id: \.self) { n in Button(n == 0 ? "None" : "\(n)") { editShapes { $0.strokeWidth = Double(n) } } }
        } label: { Text(e.map { $0.strokeWidth > 0 ? "\(Int($0.strokeWidth))" : "None" } ?? "None") }
            .menuStyle(.button).fixedSize().controlSize(.small).help("Border width")
        divider
        Text("Corners").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
        Menu {
            ForEach([0, 8, 16, 32, 64, 999], id: \.self) { n in Button(n == 999 ? "Pill" : "\(n)") { editShapes { $0.cornerRadius = Double(n) } } }
        } label: { Text(e.map { $0.cornerRadius >= 999 ? "Pill" : "\(Int($0.cornerRadius))" } ?? "0") }
            .menuStyle(.button).fixedSize().controlSize(.small).help("Rounded corners")
        Menu {
            ForEach([100, 80, 60, 40, 20], id: \.self) { n in Button("\(n)%") { editShapes { $0.opacity = Double(n) / 100 } } }
        } label: { Text("\(Int((e?.opacity ?? 1) * 100))%") }
            .menuStyle(.button).fixedSize().controlSize(.small).help("Opacity")
    }

    private func editShapes(_ change: (inout SlideElement) -> Void) {
        for i in slide.elements.indices where shapeTargets.contains(slide.elements[i].id) { change(&slide.elements[i]) }
    }

    /// The whole text box's fill, on the picked text boxes.
    private func setBoxFill(_ c: RGBA?) {
        for i in slide.elements.indices where textTargets.contains(slide.elements[i].id) { slide.elements[i].fill = c }
    }

    private func contrast(of st: TextStyle) -> (Double, RGBA, LineBox?, Bool) { (st.outline, st.outlineColor, st.lineBox, st.shadow) }

    private func applyToPresentation() {
        let st = style
        let fill = slide.elements.first { textTargets.contains($0.id) }?.fill
        // This slide first (it may be a copy the binding holds), then the rest.
        for i in slide.elements.indices where slide.elements[i].kind == .text {
            var s = slide.elements[i].style ?? theme.text
            s.outline = st.outline; s.outlineColor = st.outlineColor; s.lineBox = st.lineBox; s.shadow = st.shadow
            slide.elements[i].style = s; slide.elements[i].fill = fill
        }
        let current = slide
        for g in presentation.groups.indices {
            for si in presentation.groups[g].slides.indices {
                if presentation.groups[g].slides[si].id == current.id { presentation.groups[g].slides[si] = current; continue }
                for ei in presentation.groups[g].slides[si].elements.indices where presentation.groups[g].slides[si].elements[ei].kind == .text {
                    var s = presentation.groups[g].slides[si].elements[ei].style ?? theme.text
                    s.outline = st.outline; s.outlineColor = st.outlineColor; s.lineBox = st.lineBox; s.shadow = st.shadow
                    presentation.groups[g].slides[si].elements[ei].style = s
                    presentation.groups[g].slides[si].elements[ei].fill = fill
                }
            }
        }
        note = "Every slide of \(presentation.name) has it"
    }

    private func saveToTheme() {
        let st = style
        let id = store.baseTheme(for: presentation).id
        store.editShow { s in
            guard let i = s.themes.firstIndex(where: { $0.id == id }) else { return }
            s.themes[i].text.outline = st.outline; s.themes[i].text.outlineColor = st.outlineColor
            s.themes[i].text.lineBox = st.lineBox; s.themes[i].text.shadow = st.shadow
        }
        note = "Saved to \(store.baseTheme(for: presentation).name)"
    }

    // MARK: Bits

    private func iconButton(_ icon: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium))
                .foregroundStyle(on ? Signal.accent : Signal.inkMuted)
                .frame(width: 26, height: 24)
                .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(on ? Signal.accent.opacity(0.2) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }

    private func labelButton(_ title: String, _ icon: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 11))
                Text(title).font(Signal.sans(11, .semibold))
            }
            .foregroundStyle(on ? Signal.accent : Signal.inkMuted)
            .padding(.horizontal, 7).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(on ? Signal.accent.opacity(0.2) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }
}

// MARK: Slide thumbnails

/// Every slide as a small picture, under its group's name and colour.
struct SlideThumbRail: View {
    @Binding var presentation: Presentation
    @Binding var groupID: UUID?
    @Binding var slideID: UUID?
    var theme: Theme
    /// One row along the bottom of the editor.
    var horizontal = false

    var body: some View {
        if horizontal { strip } else { column }
    }

    private var strip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach($presentation.groups) { $g in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 2).fill(g.color.color).frame(width: 8, height: 8)
                                Text(g.name).font(Signal.sans(10, .bold)).tracking(0.6).textCase(.uppercase).foregroundStyle(Signal.inkMuted).lineLimit(1)
                                Button { let s = Slide.text(""); g.slides.append(s); groupID = g.id; slideID = s.id } label: {
                                    Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                                }.buttonStyle(.plain).foregroundStyle(Signal.inkSubtle).help("Add a slide to \(g.name)")
                            }
                            HStack(spacing: 6) {
                                ForEach(Array(g.slides.enumerated()), id: \.element.id) { i, s in
                                    thumb(s, n: i + 1, on: s.id == slideID)
                                        .frame(height: 76)
                                        .id(s.id)
                                        .onTapGesture { NSApp.keyWindow?.makeFirstResponder(nil); groupID = g.id; slideID = s.id }
                                        .contextMenu {
                                            Button("Duplicate slide") { var c = s; c.id = UUID(); g.slides.insert(c, at: i + 1); groupID = g.id; slideID = c.id }
                                            Button("Delete slide", role: .destructive) {
                                                // Stay on a neighbouring slide rather than blanking the editor.
                                                if s.id == slideID { slideID = i + 1 < g.slides.count ? g.slides[i + 1].id : (i > 0 ? g.slides[i - 1].id : nil) }
                                                g.slides.remove(at: i)
                                                if slideID == nil, let ng = presentation.groups.first(where: { !$0.slides.isEmpty }) { groupID = ng.id; slideID = ng.slides[0].id }
                                            }
                                        }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 16)
            }
            .scrollIndicators(.automatic)
            .onAppear { if let slideID { proxy.scrollTo(slideID, anchor: .center) } }
            .onChange(of: slideID) { _, id in if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } } }
        }
    }

    private var column: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach($presentation.groups) { $g in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(g.color.color).frame(width: 8, height: 8)
                            Text(g.name).font(Signal.sans(10, .bold)).tracking(0.6).textCase(.uppercase).foregroundStyle(Signal.inkMuted).lineLimit(1)
                            Spacer()
                            Button { let s = Slide.text(""); g.slides.append(s); groupID = g.id; slideID = s.id } label: {
                                Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                            }.buttonStyle(.plain).foregroundStyle(Signal.inkSubtle).help("Add a slide to \(g.name)")
                        }
                        .padding(.top, 6)
                        ForEach(Array(g.slides.enumerated()), id: \.element.id) { i, s in
                            thumb(s, n: i + 1, on: s.id == slideID)
                                .id(s.id)
                                .onTapGesture { NSApp.keyWindow?.makeFirstResponder(nil); groupID = g.id; slideID = s.id }
                                .contextMenu {
                                    Button("Duplicate slide") { var c = s; c.id = UUID(); g.slides.insert(c, at: i + 1); groupID = g.id; slideID = c.id }
                                    Button("Delete slide", role: .destructive) {
                                                // Stay on a neighbouring slide rather than blanking the editor.
                                                if s.id == slideID { slideID = i + 1 < g.slides.count ? g.slides[i + 1].id : (i > 0 ? g.slides[i - 1].id : nil) }
                                                g.slides.remove(at: i)
                                                if slideID == nil, let ng = presentation.groups.first(where: { !$0.slides.isEmpty }) { groupID = ng.id; slideID = ng.slides[0].id }
                                            }
                                }
                        }
                    }
                }
                .padding(10)
            }
            .onAppear { if let slideID { proxy.scrollTo(slideID, anchor: .center) } }
        }
    }

    private func thumb(_ s: Slide, n: Int, on: Bool) -> some View {
        ZStack(alignment: .bottomLeading) {
            Color.black
            CanvasFit { SlideCanvas(slide: s, theme: theme, showsSlideMedia: true) }
            Text("\(n)").font(Signal.sans(9, .bold)).foregroundStyle(.white)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.6))).padding(3)
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(on ? Signal.accent : Signal.line, lineWidth: on ? 2 : 1))
        .opacity(s.enabled ? 1 : 0.45)
        .contentShape(Rectangle())
    }
}

// MARK: Layers

/// What is on the slide, top first: click to pick, eye to hide, lock to stop it moving, drag to restack.
struct LayersPanel: View {
    @Binding var slide: Slide
    @Binding var selection: Set<UUID>

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Caps("Layers").padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
            if slide.elements.isEmpty && slide.media == nil {
                Text("Nothing on this slide yet. Add text, a shape or media from the top.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).padding(.horizontal, 12)
                Spacer()
            } else {
                List(selection: Binding(get: { selection }, set: { selection = $0 })) {
                    ForEach(slide.elements.reversed()) { e in row(e).tag(e.id) }
                        .onMove { from, to in
                            // The list is top first; the slide's elements are bottom first.
                            var rev = Array(slide.elements.reversed())
                            rev.move(fromOffsets: from, toOffset: to)
                            slide.elements = rev.reversed()
                        }
                    if let m = slide.media {
                        HStack(spacing: 7) {
                            Image(systemName: m.kind == .video ? "film" : "photo").font(.system(size: 11)).foregroundStyle(Signal.inkSubtle).frame(width: 16)
                            Text("Background: \(m.name)").font(Signal.sans(11)).foregroundStyle(Signal.inkMuted).lineLimit(1)
                        }
                        .selectionDisabled()
                    }
                }
                .listStyle(.sidebar).scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 24)
            }
        }
    }

    private func row(_ e: SlideElement) -> some View {
        let hidden = e.opacity <= 0.001
        return HStack(spacing: 7) {
            Image(systemName: icon(e)).font(.system(size: 11)).foregroundStyle(Signal.inkSubtle).frame(width: 16)
            Text(name(e)).font(Signal.sans(11)).lineLimit(1).foregroundStyle(hidden ? Signal.inkSubtle : Signal.ink)
            Spacer(minLength: 4)
            Button { edit(e.id) { $0.opacity = hidden ? 1 : 0 } } label: {
                Image(systemName: hidden ? "eye.slash" : "eye").font(.system(size: 10))
            }.buttonStyle(.plain).foregroundStyle(hidden ? Signal.warning : Signal.inkSubtle).help(hidden ? "Show" : "Hide")
            Button { edit(e.id) { $0.locked.toggle() } } label: {
                Image(systemName: e.locked ? "lock.fill" : "lock.open").font(.system(size: 10))
            }.buttonStyle(.plain).foregroundStyle(e.locked ? Signal.warning : Signal.inkSubtle).help(e.locked ? "Unlock" : "Lock in place")
        }
        .contextMenu {
            Button("Duplicate") {
                if let i = slide.elements.firstIndex(where: { $0.id == e.id }) {
                    var c = e; c.id = UUID(); c.box.x += 30; c.box.y += 30
                    slide.elements.insert(c, at: i + 1); selection = [c.id]
                }
            }
            Button("Delete", role: .destructive) { slide.elements.removeAll { $0.id == e.id }; selection.remove(e.id) }
        }
    }

    private func edit(_ id: UUID, _ change: (inout SlideElement) -> Void) {
        if let i = slide.elements.firstIndex(where: { $0.id == id }) { change(&slide.elements[i]) }
    }

    private func icon(_ e: SlideElement) -> String {
        switch e.kind {
        case .text: "textformat"
        case .shape: e.source != nil ? "rectangle.on.rectangle" : e.shape.icon
        case .image: "photo"
        case .media: e.media?.kind == .video ? "film" : "photo"
        }
    }

    private func name(_ e: SlideElement) -> String {
        if !e.name.isEmpty { return e.name }
        switch e.kind {
        case .text:
            let first = e.text.split(separator: "\n").first.map(String.init) ?? ""
            return first.isEmpty ? "Text" : first
        case .shape: return e.shape.title
        case .image: return "Picture"
        case .media: return e.media?.name ?? "Media"
        }
    }
}
