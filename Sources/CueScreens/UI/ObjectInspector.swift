import SwiftUI

/// Above the slide canvas: add objects, align, arrange, undo, snapping, preview.
struct CanvasToolbar: View {
    @Binding var slide: Slide
    @Binding var selection: Set<UUID>
    @Binding var snapping: Bool
    var guides: Binding<Bool>? = nil
    var canUndo: Bool
    var canRedo: Bool
    var undo: () -> Void
    var redo: () -> Void
    var previewBuild: (() -> Void)?
    /// The Build button: what it says (the selected box's build, or just Build) and what it does.
    var buildLabel: String? = nil
    var showBuild: (() -> Void)? = nil
    var store = Store.shared

    var body: some View {
        // One row when there is room; on a laptop beside the sidebars, two rows rather than cut off.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { addTools; Spacer(); viewTools }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) { addTools }
                HStack(spacing: 8) { viewTools }
            }
        }
        .font(Signal.sans(12))
        .controlSize(.small)
        .onAppear { EditorHooks.shared.duplicate = { if !selection.isEmpty { duplicate() } } }   // Edit > Duplicate
    }

    @ViewBuilder private var addTools: some View {
            Button { add(SlideElement(text: "Text", box: Box(x: 460, y: 390, w: 1000, h: 300))) } label: { Label("Text", systemImage: "textformat") }
            Menu {
                ForEach(ShapeKind.allCases, id: \.self) { k in
                    Button { addShape(k) } label: { Label(k.title, systemImage: k.icon) }
                }
            } label: { Label("Shape", systemImage: "square.on.circle") }.fixedSize()
            Menu {
                Button("Choose a file…") {
                    if let path = pickFile(), let m = MediaRef.from(url: URL(fileURLWithPath: path)), m.kind != .audio { add(PlacedMedia.element(for: m)) }
                }
                let bin = store.show.media.filter { $0.kind == .image || $0.kind == .video }
                if !bin.isEmpty {
                    Section("From the media bin") {
                        ForEach(bin) { m in Button(m.name) { var c = m; c.id = UUID(); add(PlacedMedia.element(for: c)) } }
                    }
                }
            } label: { Label("Media", systemImage: "photo") }.fixedSize()
            Menu {
                ForEach(store.show.screens.filter { $0.role == .audience }) { sc in
                    Button("\(sc.name) output") { addLive(.screen(sc.id)) }
                }
                Button("Current slide") { addLive(.currentSlide) }
                Button("Next slide") { addLive(.nextSlide) }
            } label: { Label("Live", systemImage: "rectangle.on.rectangle") }.fixedSize()
                .help("A box showing another screen's output or the live slide: for multiviews and confidence screens")
            Divider().frame(height: 18)
            Menu {
                let one = selection.count == 1
                Section(one ? "To the slide" : "To each other") {
                    Button("Left edges") { Arrange.align(&slide.elements, ids: selection, to: .left) }
                    Button("Centers across") { Arrange.align(&slide.elements, ids: selection, to: .hCenter) }
                    Button("Right edges") { Arrange.align(&slide.elements, ids: selection, to: .right) }
                    Button("Tops") { Arrange.align(&slide.elements, ids: selection, to: .top) }
                    Button("Middles") { Arrange.align(&slide.elements, ids: selection, to: .vCenter) }
                    Button("Bottoms") { Arrange.align(&slide.elements, ids: selection, to: .bottom) }
                }
                Section("Space evenly") {
                    Button("Across") { Arrange.distribute(&slide.elements, ids: selection, across: true) }.disabled(selection.count < 3)
                    Button("Down") { Arrange.distribute(&slide.elements, ids: selection, across: false) }.disabled(selection.count < 3)
                }
            } label: { Label("Align", systemImage: "align.horizontal.center") }.fixedSize().disabled(selection.isEmpty)
            Menu {
                Button("Bring to front") { Arrange.order(&slide.elements, ids: selection, .front) }
                Button("Bring forward") { Arrange.order(&slide.elements, ids: selection, .forward) }
                Button("Send backward") { Arrange.order(&slide.elements, ids: selection, .backward) }
                Button("Send to back") { Arrange.order(&slide.elements, ids: selection, .back) }
                Divider()
                Button("Duplicate") { duplicate() }
                Button("Select all") { selection = Set(slide.elements.map(\.id)) }
            } label: { Label("Arrange", systemImage: "square.3.layers.3d") }.fixedSize()
    }

    @ViewBuilder private var viewTools: some View {
            if let buildLabel, let showBuild {
                Button { showBuild() } label: { Label(buildLabel, systemImage: "sparkles").fixedSize() }
                    .help("Shows the selected words' build (or the first box that builds) and where to change it")
            }
            if let previewBuild {
                Button { previewBuild() } label: { Label("Play build", systemImage: "play.fill").fixedSize() }
                    .help("Plays this slide's text build on the canvas, as the screens will")
            }
            if let guides { Toggle("Guides", isOn: guides).toggleStyle(.checkbox).fixedSize().help("A grid, the middle and the 5% safe area on the canvas") }
            Toggle("Snap", isOn: $snapping).toggleStyle(.checkbox).fixedSize().help("Snap to the middle, the edges, the safe area and other objects")
            Button { undo() } label: { Image(systemName: "arrow.uturn.backward") }.disabled(!canUndo).help("Undo (Command-Z)")
            Button { redo() } label: { Image(systemName: "arrow.uturn.forward") }.disabled(!canRedo).help("Redo (Shift-Command-Z)")
    }

    private func add(_ e: SlideElement) {
        slide.elements.append(e)
        selection = [e.id]
    }

    private func addLive(_ src: FillSource) {
        var e = SlideElement(kind: .shape, box: Box(x: 480, y: 270, w: 960, h: 540))
        e.shape = .rectangle; e.fill = .black; e.source = src; e.name = src.title
        add(e)
    }

    private func addShape(_ k: ShapeKind) {
        var e = SlideElement(kind: .shape, box: k == .line ? Box(x: 460, y: 520, w: 1000, h: 40) : Box(x: 660, y: 290, w: 600, h: 500))
        e.shape = k
        if k == .line { e.stroke = .white; e.strokeWidth = 6 } else { e.fill = RGBA(r: 202 / 255, g: 231 / 255, b: 249 / 255) }
        add(e)
    }

    private func duplicate() {
        let copies = slide.elements.filter { selection.contains($0.id) }.map { e -> SlideElement in var c = e; c.id = UUID(); c.box.x += 30; c.box.y += 30; return c }
        guard !copies.isEmpty else { return }
        slide.elements.append(contentsOf: copies)
        selection = Set(copies.map(\.id))
    }
}

/// Every object on the slide, top first: click to select, lock, drag to reorder.
struct ObjectList: View {
    @Binding var slide: Slide
    @Binding var selection: Set<UUID>
    /// The theme's text style, so boxes that follow it show its build too.
    var themeText: TextStyle? = nil
    /// A build badge was clicked: pick that box and show its Build card.
    var onBuild: ((UUID) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Caps("Objects")
            if slide.elements.isEmpty {
                Text("Nothing on this slide yet. Add text, a shape or media above.").font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
            }
            // Top of the list is the top of the slide.
            ForEach(slide.elements.indices.reversed(), id: \.self) { i in
                let e = slide.elements[i]
                HStack(spacing: 8) {
                    Image(systemName: icon(e)).frame(width: 16).foregroundStyle(Signal.inkMuted)
                    Text(e.title).lineLimit(1).font(Signal.sans(12, selection.contains(e.id) ? .semibold : .regular))
                    Spacer()
                    if e.kind == .text, let theme = themeText, let a = e.textStyle(theme).animation {
                        Button { if let onBuild { onBuild(e.id) } else { selection = [e.id] } } label: {
                            Label(e.buildChoice == .theme ? "All slides: \(a.short)" : "This slide: \(a.short)", systemImage: "sparkles")
                                .font(Signal.sans(11, .semibold)).foregroundStyle(Signal.accent)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Capsule().fill(Signal.accentSoft))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("\(a.sentence) Click to change it.")
                    }
                    Button { slide.elements[i].locked.toggle() } label: { Image(systemName: e.locked ? "lock.fill" : "lock.open") }
                        .buttonStyle(.borderless).help(e.locked ? "Unlock" : "Lock: it can't be moved or sized on the canvas")
                    Button { if i + 1 < slide.elements.count { slide.elements.swapAt(i, i + 1) } } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.borderless).disabled(i + 1 >= slide.elements.count).help("Bring forward")
                    Button { if i > 0 { slide.elements.swapAt(i, i - 1) } } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.borderless).disabled(i == 0).help("Send backward")
                }
                .padding(.horizontal, 8).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 5).fill(selection.contains(e.id) ? Signal.accentSoft : Color.clear))
                .contentShape(Rectangle())
                .onTapGesture {
                    if NSEvent.modifierFlags.contains(.shift) || NSEvent.modifierFlags.contains(.command) {
                        if selection.contains(e.id) { selection.remove(e.id) } else { selection.insert(e.id) }
                    } else { selection = [e.id] }
                }
            }
        }
    }

    private func icon(_ e: SlideElement) -> String {
        switch e.kind {
        case .text: "textformat"
        case .shape: e.shape.icon
        case .media: e.media?.kind == .video ? "film" : "photo"
        case .image: "photo"
        }
    }
}

/// The selected object: its words, look, place and build.
struct ObjectInspector: View {
    @Binding var element: SlideElement
    var theme: Theme
    var onDelete: () -> Void
    var onEditMedia: () -> Void
    var previewBuild: () -> Void
    /// In the slide editor: what the whole presentation is called ("song") and its build controls.
    var whole: WholeBuild? = nil
    var store = Store.shared
    @State private var wordSelection = NSRange(location: 0, length: 0)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                TextField(element.title, text: $element.name).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                    .help("A name for the object list")
                Spacer()
                Menu("Style") {
                    Button("Copy style") { StyleClipboard.copied = StyleClipboard.Copied(element) }
                    Button("Paste style") { StyleClipboard.copied?.apply(to: &element) }.disabled(StyleClipboard.copied == nil)
                }
                .fixedSize()
                .help("Copy this object's look (font, effects, build, fill, outline, corners, opacity) to paste onto another")
                Toggle("Locked", isOn: $element.locked).toggleStyle(.checkbox)
                Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }.buttonStyle(.borderless)
            }
            // Side by side when there is room, one above the other when not, so nothing is cut off.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 24) { mainColumn; buildColumn }
                VStack(alignment: .leading, spacing: 14) { mainColumn; buildColumn }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 8).fill(Brand.panel))
    }

    @ViewBuilder private var mainColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch element.kind {
            case .text: textSection
            case .shape: shapeSection
            case .media, .image: mediaSection
            }
            placeSection
        }
        .frame(minWidth: 340, maxWidth: 420, alignment: .leading)
    }

    @ViewBuilder private var buildColumn: some View {
        if element.kind == .text {
            VStack(alignment: .leading, spacing: 14) {
                // The build first, whatever the style: it is what people come back looking for.
                ElementBuildCard(element: $element, theme: theme, preview: previewBuild, whole: whole).id("buildCard")
                if element.style != nil { TextEffectsInspector(style: ownStyle) }
            }
            .frame(minWidth: 320, maxWidth: 380, alignment: .leading)
        }
    }

    private var ownStyle: Binding<TextStyle> { Binding(get: { element.style ?? theme.text }, set: { element.style = $0 }) }

    @ViewBuilder private var textSection: some View {
        HStack {
            Caps("Words")
            Spacer()
            Menu("Insert") {
                Button("Time, {time}") { element.text += "{time}" }
                Button("Time with seconds, {time:seconds}") { element.text += "{time:seconds}" }
                Button("Date, {date}") { element.text += "{date}" }
                Button("Day, {day}") { element.text += "{day}" }
                if !store.show.timers.isEmpty {
                    Section("Timers") {
                        ForEach(store.show.timers) { t in Button("\(t.name), {timer:\(t.name)}") { element.text += "{timer:\(t.name)}" } }
                    }
                }
            }
            .fixedSize().font(Signal.sans(11))
            .help("Live words that keep themselves current on every screen")
        }
        RichFormatBar(text: $element.text, spans: $element.spans, selection: wordSelection)
        RichTextEditor(text: $element.text, spans: $element.spans, selection: $wordSelection)
            .frame(minHeight: 80, maxHeight: 160)
            .padding(4).background(RoundedRectangle(cornerRadius: 6).fill(Brand.raised))
        Text("Select words to change only them; with nothing selected the bar changes the whole box. Command-B, I and U work as you type.")
            .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
        Picker("Style", selection: Binding(get: { element.style != nil }, set: { element.style = $0 ? (element.style ?? theme.text) : nil })) {
            Text("Theme's (\(theme.name))").tag(false)
            Text("Its own").tag(true)
        }
        .pickerStyle(.segmented)
        .help("Follow the theme, so a theme change restyles it, or give this box its own font and effects")
        if element.style != nil {
            ThemeTextInspector(style: ownStyle)
        } else {
            Text("Font and effects come from the theme. Choose Its own to change them for this box only. The build has its own card, marked Build.")
                .font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
            Button("Edit the \(theme.name) theme…") { DesignWindow.open(.themes(theme.id)) }.buttonStyle(.link)
        }
        Caps("Box behind the words")
        fillRow
    }

    @ViewBuilder private var shapeSection: some View {
        Caps("Shape")
        Picker("", selection: $element.shape) {
            ForEach(ShapeKind.allCases, id: \.self) { Label($0.title, systemImage: $0.icon).tag($0) }
        }.labelsHidden()
        fillRow
    }

    @ViewBuilder private var mediaSection: some View {
        Caps(element.media?.kind == .video ? "Video" : "Picture")
        Text(element.media?.name ?? "").lineLimit(1).foregroundStyle(Signal.inkMuted)
        HStack {
            Button("Edit media…", action: onEditMedia)
            Button("Fill the slide") { element.box = Box(x: 0, y: 0, w: canvasSize.width, h: canvasSize.height) }
            if let m = element.media, m.kind == .video {
                Toggle("Loop", isOn: Binding(get: { m.endBehavior == .loop }, set: { v in
                    var a = m.adjust ?? MediaAdjust(); a.end = v ? .loop : .hold; element.media?.adjust = a; element.media?.loop = v
                })).toggleStyle(.checkbox)
            }
        }
        HStack {
            Text("Corners").foregroundStyle(Signal.inkMuted).frame(width: 70, alignment: .leading)
            Slider(value: $element.cornerRadius, in: 0...200)
        }
    }

    /// Fill, outline and corners, for shapes and the box behind words.
    @ViewBuilder private var fillRow: some View {
        HStack {
            Text("Fill with").foregroundStyle(Signal.inkMuted)
            Menu {
                Button("Nothing (color only)") { element.source = nil }
                Button("A picture or video…") {
                    if let path = pickFile(), let m = MediaRef.from(url: URL(fileURLWithPath: path)), m.kind != .audio { element.source = .media(m) }
                }
                let bin = store.show.media.filter { $0.kind == .image || $0.kind == .video }
                if !bin.isEmpty {
                    Section("From the media bin") { ForEach(bin) { m in Button(m.name) { element.source = .media(m) } } }
                }
                Section("Cameras and live video") {
                    ForEach(CameraFeed.devices(), id: \.uniqueID) { d in Button(d.localizedName) { element.source = .media(CameraFeed.ref(for: d)) } }
                    ForEach(NDIFeed.shared.sources(), id: \.self) { n in Button("NDI: \(NDIFeed.shortName(n))") { element.source = .media(NDIFeed.ref(for: n)) } }
                    ForEach(store.show.media.filter { $0.kind == .window }) { m in Button("Window: \(m.name)") { element.source = .media(m) } }
                }
                Section("Live") {
                    ForEach(store.show.screens.filter { $0.role == .audience }) { sc in
                        Button("\(sc.name) output") { element.source = .screen(sc.id) }
                    }
                    Button("Current slide") { element.source = .currentSlide }
                    Button("Next slide") { element.source = .nextSlide }
                }
            } label: { Text(element.source?.title ?? "Nothing") }
            .fixedSize()
            .help("Fill this box with a picture, a video, a camera, another screen's output (a multiview) or the live slide")
            if element.kind == .text, element.source != nil {
                Toggle("Inside the letters", isOn: $element.sourceFillsText).toggleStyle(.checkbox)
                    .help("Fill the words themselves with it")
            }
        }
        HStack {
            Toggle("Fill", isOn: Binding(get: { element.fill != nil }, set: { element.fill = $0 ? RGBA(r: 0, g: 0, b: 0, a: 0.6) : nil })).toggleStyle(.checkbox)
            if let f = element.fill {
                ColorPicker("", selection: Binding(get: { f.color }, set: { element.fill = RGBA($0) })).labelsHidden()
            }
            Spacer().frame(width: 16)
            Toggle("Outline", isOn: Binding(get: { element.stroke != nil && element.strokeWidth > 0 },
                                            set: { on in element.stroke = on ? (element.stroke ?? .white) : nil; if on && element.strokeWidth == 0 { element.strokeWidth = 4 } }))
                .toggleStyle(.checkbox)
            if let st = element.stroke, element.strokeWidth > 0 {
                ColorPicker("", selection: Binding(get: { st.color }, set: { element.stroke = RGBA($0) })).labelsHidden()
                TextField("", value: $element.strokeWidth, format: .number.precision(.fractionLength(0))).frame(width: 40)
            }
        }
        if element.shape != .line || element.kind != .shape {
            HStack {
                Text("Corners").foregroundStyle(Signal.inkMuted).frame(width: 70, alignment: .leading)
                Slider(value: $element.cornerRadius, in: 0...200)
            }
        }
    }

    @ViewBuilder private var placeSection: some View {
        Caps("Place")
        if element.kind == .text && element.box == .safe {
            HStack {
                Text("In the theme's text box.").font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
                Button("Place it myself") { element.box = theme.textBox == .safe ? Box(x: 120, y: 90, w: 1680, h: 899) : theme.textBox }.buttonStyle(.link)
            }
        } else {
            HStack {
                BoxEditor(box: $element.box)
                Toggle(isOn: $element.keepsShape) { Image(systemName: element.keepsShape ? "lock" : "lock.open") }
                    .toggleStyle(.button).help("Keep the shape: width and height change together")
            }
            if element.kind == .text {
                Button("Back to the theme's text box") { element.box = .safe }.buttonStyle(.link).font(Signal.sans(11))
            }
        }
        HStack {
            Text("Rotation").foregroundStyle(Signal.inkMuted).frame(width: 70, alignment: .leading)
            Slider(value: $element.rotation, in: -180...180)
            Text("\(Int(element.rotation))°").font(Signal.mono(11)).frame(width: 40, alignment: .trailing)
            Button("0") { element.rotation = 0 }.buttonStyle(.link)
        }
        HStack {
            Text("Flip").foregroundStyle(Signal.inkMuted).frame(width: 70, alignment: .leading)
            Toggle("Across", isOn: $element.flipX).toggleStyle(.checkbox)
            Toggle("Up and down", isOn: $element.flipY).toggleStyle(.checkbox)
        }
        HStack {
            Text("Feather").foregroundStyle(Signal.inkMuted).frame(width: 70, alignment: .leading)
            Slider(value: $element.feather, in: 0...120)
            Text("\(Int(element.feather))").font(Signal.mono(11)).frame(width: 40, alignment: .trailing)
        }
        HStack {
            Toggle("Shadow", isOn: Binding(get: { element.dropShadow != nil }, set: { element.dropShadow = $0 ? TextShadow() : nil })).toggleStyle(.checkbox)
            if let sh = element.dropShadow {
                ColorPicker("", selection: Binding(get: { sh.color.color }, set: { element.dropShadow?.color = RGBA($0) })).labelsHidden()
                Slider(value: Binding(get: { sh.blur }, set: { element.dropShadow?.blur = $0 }), in: 0...60).frame(width: 90).help("Softness")
                Slider(value: Binding(get: { sh.y }, set: { element.dropShadow?.y = $0 }), in: -40...40).frame(width: 90).help("Down")
            }
        }
        HStack {
            Text("Opacity").foregroundStyle(Signal.inkMuted).frame(width: 70, alignment: .leading)
            Slider(value: $element.opacity, in: 0...1)
            Text("\(Int(element.opacity * 100))%").font(Signal.mono(11)).frame(width: 40, alignment: .trailing)
        }
    }
}

/// Copy Style and Paste Style.
@MainActor
enum StyleClipboard {
    struct Copied {
        var style: TextStyle?
        var fill: RGBA?
        var stroke: RGBA?
        var strokeWidth: Double
        var cornerRadius: Double
        var opacity: Double
        var build: ElementBuild?
        init(_ e: SlideElement) {
            build = e.build
            style = e.style; fill = e.fill; stroke = e.stroke; strokeWidth = e.strokeWidth; cornerRadius = e.cornerRadius; opacity = e.opacity
        }
        func apply(to e: inout SlideElement) {
            if e.kind == .text { e.style = style; e.build = build }
            e.fill = fill; e.stroke = stroke; e.strokeWidth = strokeWidth; e.cornerRadius = cornerRadius; e.opacity = opacity
        }
    }
    static var copied: Copied?
}

/// The whole presentation's build, as a slide's Build card offers it.
struct WholeBuild {
    var name: String                         // "song", "message"
    var build: TextAnimation?                // what every slide that follows it does
    var fromTheme: String?                   // the theme's name when the whole presentation follows the theme
    var edit: () -> Void                     // opens the header's Build for the whole presentation
    var useEverywhere: (TextAnimation?) -> Void   // makes this the whole presentation's build, on every slide
}

/// A text box's build, on its own card: the whole presentation's (outside the slide editor, the
/// theme's), none, or its own. In older libraries the build was part of the box's style and only showed after choosing
/// Its own style; now it is always here.
struct ElementBuildCard: View {
    @Binding var element: SlideElement
    var theme: Theme
    var preview: () -> Void
    var whole: WholeBuild? = nil

    private enum Mode: Hashable { case theme, off, own }

    private var mode: Binding<Mode> {
        Binding(get: {
            switch element.buildChoice { case .theme: .theme; case .off: .off; case .own: .own }
        }, set: { m in
            switch m {
            case .theme: element.build = .theme
            case .off: element.build = .off
            case .own:
                let start = element.textStyle(theme.text).animation ?? TextAnimation.presets[0].1
                element.build = .own(start)
                preview()
            }
        })
    }

    private var own: Binding<TextAnimation?> {
        Binding(get: { if case .own(let a) = element.buildChoice { a } else { nil } },
                set: { element.build = $0.map { .own($0) } ?? .off })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").foregroundStyle(Signal.accent)
                Caps("Build")
                Spacer()
            }
            Picker("", selection: mode) {
                Text(whole.map { "Whole \($0.name)" } ?? "Theme's").tag(Mode.theme)
                Text("None").tag(Mode.off)
                Text(whole != nil ? "This slide" : "Its own").tag(Mode.own)
            }
            .pickerStyle(.segmented).labelsHidden()
            .help(whole.map { "Follow the build set for the whole \($0.name), give these words none, or give them their own" }
                  ?? "How these words arrive when the slide goes live")
            switch mode.wrappedValue {
            case .theme: followingText
            case .off:
                Text("No build: these words appear with the slide.").font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
                if let whole {
                    Button("Use no build on every slide of this \(whole.name)") { whole.useEverywhere(nil) }
                        .buttonStyle(.link).font(Signal.sans(11))
                }
            case .own:
                TextBuildInspector(animation: own, preview: preview, embedded: true)
                if let whole, let a = own.wrappedValue {
                    Button("Use this build on every slide of this \(whole.name)") { whole.useEverywhere(a) }
                        .font(Signal.sans(11))
                        .help("Makes it the whole \(whole.name)'s build, and every slide follows it")
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Signal.surfaceRaised.opacity(0.5)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Signal.accent.opacity(0.45)))
    }

    @ViewBuilder private var followingText: some View {
        if let whole {
            let source = whole.fromTheme.map { "the \($0) theme's build" } ?? "its own build"
            if let a = whole.build {
                Text("Same as the whole \(whole.name), which uses \(source). \(a.sentence)").font(Signal.bodySm)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button { preview() } label: { Label("Preview", systemImage: "play.fill") }
                    Button("Change it for the whole \(whole.name)…") { whole.edit() }.buttonStyle(.link)
                }.font(Signal.sans(11))
            } else {
                Text("The whole \(whole.name) has no build, so these words appear with the slide.").font(Signal.bodySm)
                    .foregroundStyle(Signal.inkMuted).fixedSize(horizontal: false, vertical: true)
                Button("Give the whole \(whole.name) a build…") { whole.edit() }.buttonStyle(.link).font(Signal.sans(11))
            }
        } else if let a = theme.text.animation {
            Text("Uses the \(theme.name) theme's build. \(a.sentence)").font(Signal.bodySm)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button { preview() } label: { Label("Preview", systemImage: "play.fill") }
                Button("Edit the theme's build…") { DesignWindow.open(.themes(theme.id)) }.buttonStyle(.link)
            }.font(Signal.sans(11))
        } else {
            Text("The \(theme.name) theme has no build, so these words appear with the slide. Choose Its own to give them one.")
                .font(Signal.bodySm).foregroundStyle(Signal.inkMuted).fixedSize(horizontal: false, vertical: true)
        }
    }
}
