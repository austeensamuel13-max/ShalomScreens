import AppKit
import SwiftUI

/// Looks, Themes and Stage, in one window of their own:
/// all three lists stay on the left so you can go between them,
/// drag a theme onto a look's screen, edit a stage layout, and drag the layout
/// onto a slide in the main window.
@MainActor
@Observable
final class DesignWindow {
    static let shared = DesignWindow()

    enum Pick: Hashable {
        case look(UUID?)
        case themes(UUID?)
        case stage(UUID?)
        case lowerThird(UUID?)
    }
    var pick: Pick = .themes(nil)
    /// The sample the theme preview draws, by presentation type.
    var sample: PresentationKind = .song
    /// When Preview was pressed: the theme preview plays its build from then.
    var previewStart: Date? = nil
    @ObservationIgnored var opener: OpenWindowAction?

    static func open(_ pick: Pick? = nil) {
        if let pick { shared.pick = pick.resolved }
        shared.opener?(id: "design")
    }
}

extension DesignWindow.Pick {
    /// A pick with no id lands on the first of its kind.
    @MainActor var resolved: Self {
        let s = Store.shared.show
        switch self {
        case .look(nil): return .look(Store.shared.currentLook.id)
        case .themes(nil): return .themes(s.themes.first?.id)
        case .stage(nil): return .stage(s.stageLayouts.first?.id)
        case .lowerThird(nil): return .lowerThird(s.lowerThirds.first?.id)
        default: return self
        }
    }
}

struct DesignView: View {
    @Bindable var design = DesignWindow.shared
    var store = Store.shared

    var body: some View {
        HSplitView {
            DesignSidebar().frame(minWidth: 240, idealWidth: 290, maxWidth: .infinity)
            Group {
                switch design.pick {
                case .look(let id):
                    if let i = store.show.looks.firstIndex(where: { $0.id == id }) {
                        LookEditor(look: store.showBinding.looks[i])
                    } else { empty("Choose a look, or add one with +") }
                case .themes(let id):
                    if let i = store.show.themes.firstIndex(where: { $0.id == id }) {
                        ThemeEditor(theme: store.showBinding.themes[i])
                    } else { empty("Choose a theme, or add one with +") }
                case .stage(let id):
                    if let i = store.show.stageLayouts.firstIndex(where: { $0.id == id }) {
                        StageDesigner(layout: store.showBinding.stageLayouts[i])
                    } else { empty("Choose a stage layout, or add one with +") }
                case .lowerThird(let id):
                    if let i = store.show.lowerThirds.firstIndex(where: { $0.id == id }) {
                        LowerThirdEditor(design: store.showBinding.lowerThirds[i])
                    } else { empty("Add a lower third with +, then choose it on a screen in a look") }
                }
            }
            .frame(minWidth: 700, maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)
        }
        .background(Signal.bg)
        .foregroundStyle(Signal.ink)
        .font(Signal.body)
        .tint(Signal.accent)
        .onAppear { design.pick = design.pick.resolved }
    }

    private func empty(_ text: String) -> some View {
        Text(text).foregroundStyle(Signal.inkMuted).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - The three lists

struct DesignSidebar: View {
    @Bindable var design = DesignWindow.shared
    var store = Store.shared
    var live = Live.shared
    @State private var deleting: DesignWindow.Pick?

    var body: some View {
        List(selection: Binding<DesignWindow.Pick?>(get: { design.pick }, set: { if let p = $0 { design.pick = p } })) {
            Section {
                ForEach(store.show.looks) { l in
                    HStack(spacing: 6) {
                        Image(systemName: "rectangle.3.group").foregroundStyle(Signal.inkSubtle)
                        Text(l.name).lineLimit(2).layoutPriority(1).help(l.name)
                        Spacer()
                        if l.id == store.currentLook.id { Badge(text: "Live", tone: .danger).fixedSize() }
                    }
                    .tag(DesignWindow.Pick.look(l.id))
                    .contextMenu {
                        Button("Make live") { live.perform(.setLook(l.id)) }
                        Button("Duplicate") { duplicateLook(l) }
                        Divider()
                        Button("Delete…", role: .destructive) { deleting = .look(l.id) }
                    }
                }
                .onMove { from, to in store.editShow { s in s.looks.move(fromOffsets: from, toOffset: to) } }
            } header: { header("Looks") { addLook() } }

            Section {
                ForEach(store.show.themes) { t in
                    HStack(spacing: 6) {
                        Image(systemName: "textformat").foregroundStyle(Signal.inkSubtle)
                        // The types a theme is for sit under its name, so neither cuts the other off.
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.name).lineLimit(2).help(t.name)
                            if !typesUsing(t).isEmpty {
                                Text(typesUsing(t)).font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
                            }
                        }
                        Spacer()
                    }
                    .tag(DesignWindow.Pick.themes(t.id))
                    .draggable(ThemeDrag.prefix + t.id.uuidString)
                    .contextMenu {
                        Menu("Use for") {
                            ForEach(PresentationKind.allCases, id: \.self) { k in
                                Button(k.plural) { store.setTypeTheme(k, t.id) }
                            }
                        }
                        Button("Duplicate") { duplicateTheme(t) }
                        Divider()
                        Button("Delete…", role: .destructive) { deleting = .themes(t.id) }
                    }
                }
                .onMove { from, to in store.editShow { s in s.themes.move(fromOffsets: from, toOffset: to) } }
            } header: { header("Themes") { addTheme() } }

            Section {
                ForEach(store.show.stageLayouts) { l in
                    HStack(spacing: 6) {
                        Image(systemName: "music.mic").foregroundStyle(Signal.inkSubtle)
                        Text(l.name).lineLimit(2).layoutPriority(1).help(l.name)
                        Spacer()
                        if store.show.screens.contains(where: { $0.role == .stage && store.stageLayoutID(for: $0) == l.id }) {
                            Badge(text: "On stage", tone: .success).fixedSize()
                        }
                    }
                    .tag(DesignWindow.Pick.stage(l.id))
                    // Drag onto a slide in the main window: the slide puts this layout up.
                    .slideCommand(SlideCommand(title: "Stage \(l.name)", actions: [.setStageLayout(screen: nil, layout: l.id)]))
                    .contextMenu {
                        Button("Show on stage now") { live.perform(.setStageLayout(screen: nil, layout: l.id)) }
                        Button("Duplicate") { duplicateStage(l) }
                        Divider()
                        Button("Delete…", role: .destructive) { deleting = .stage(l.id) }
                    }
                }
                .onMove { from, to in store.editShow { s in s.stageLayouts.move(fromOffsets: from, toOffset: to) } }
            } header: { header("Stage layouts") { addStage() } }

            Section {
                ForEach(store.show.lowerThirds) { l in
                    HStack(spacing: 6) {
                        Image(systemName: "rectangle.bottomthird.inset.filled").foregroundStyle(Signal.inkSubtle)
                        Text(l.name).lineLimit(2).layoutPriority(1).help(l.name)
                        Spacer()
                        if store.show.looks.contains(where: { $0.screens.values.contains { $0.lowerThirdID == l.id } }) {
                            Badge(text: "In a look", tone: .success).fixedSize()
                        }
                    }
                    .tag(DesignWindow.Pick.lowerThird(l.id))
                    .contextMenu {
                        Button("Duplicate") { var c = l; c.id = UUID(); c.name += " copy"; store.editShow { $0.lowerThirds.append(c) }; design.pick = .lowerThird(c.id) }
                        Divider()
                        Button("Delete…", role: .destructive) { deleting = .lowerThird(l.id) }
                    }
                }
                .onMove { from, to in store.editShow { s in s.lowerThirds.move(fromOffsets: from, toOffset: to) } }
            } header: {
                HStack {
                    Text("Lower thirds")
                    Spacer()
                    Menu {
                        ForEach(LowerThird.starters, id: \.name) { st in
                            Button(st.name) { var n = st; n.id = UUID(); store.editShow { $0.lowerThirds.append(n) }; design.pick = .lowerThird(n.id) }
                        }
                    } label: { Image(systemName: "plus").font(.system(size: 10, weight: .semibold)) }
                    .menuStyle(.borderlessButton).fixedSize().foregroundStyle(Signal.inkMuted).help("New, from a starting design")
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Brand.panel)
        .confirmationDialog("Delete \(deletingName)?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { delete() }
        } message: { Text(deletingNote) }
    }

    private func header(_ title: String, add: @escaping () -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button(action: add) { Image(systemName: "plus").font(.system(size: 10, weight: .semibold)) }
                .buttonStyle(.plain).foregroundStyle(Signal.inkMuted).help("New")
        }
    }

    /// "Songs, Scripture": the types that use this theme.
    private func typesUsing(_ t: Theme) -> String {
        PresentationKind.allCases.filter { store.show.typeThemes?[$0.rawValue] == t.id }.map(\.plural).joined(separator: ", ")
    }

    private func addLook() {
        let l = Look(name: "New Look")
        store.editShow { $0.looks.append(l) }
        design.pick = .look(l.id)
    }
    private func duplicateLook(_ l: Look) {
        var c = l; c.id = UUID(); c.name += " copy"
        store.editShow { $0.looks.append(c) }
        design.pick = .look(c.id)
    }
    private func addTheme() {
        // A new theme starts from the one open, so a change is one step away.
        var t: Theme
        if case .themes(let id) = design.pick, let open = store.theme(id) { t = open; t.id = UUID(); t.name = open.name + " copy" }
        else { t = Theme(name: "New Theme") }
        store.editShow { $0.themes.append(t) }
        design.pick = .themes(t.id)
    }
    private func duplicateTheme(_ t: Theme) {
        var c = t; c.id = UUID(); c.name += " copy"
        store.editShow { $0.themes.append(c) }
        design.pick = .themes(c.id)
    }
    private func addStage() {
        var l = Defaults.stageLayout(); l.name = "New Stage Layout"
        store.editShow { $0.stageLayouts.append(l) }
        design.pick = .stage(l.id)
    }
    private func duplicateStage(_ l: StageLayout) {
        var c = l; c.id = UUID(); c.name += " copy"
        c.items = c.items.map { var i = $0; i.id = UUID(); return i }
        store.editShow { $0.stageLayouts.append(c) }
        design.pick = .stage(c.id)
    }

    private var deletingName: String {
        switch deleting {
        case .look(let id): store.look(id)?.name ?? "this look"
        case .themes(let id): store.theme(id)?.name ?? "this theme"
        case .stage(let id): store.show.stageLayouts.first { $0.id == id }?.name ?? "this stage layout"
        case .lowerThird(let id): store.show.lowerThirds.first { $0.id == id }?.name ?? "this lower third"
        case nil: ""
        }
    }
    private var deletingNote: String {
        switch deleting {
        case .themes(let id):
            let own = store.presentations.filter { $0.themeID == id }.count
            let types = PresentationKind.allCases.filter { store.show.typeThemes?[$0.rawValue] == id }.map(\.plural)
            var parts: [String] = []
            if own > 0 { parts.append("\(own) presentation\(own == 1 ? "" : "s") picked it and will follow their type instead") }
            if !types.isEmpty { parts.append("\(types.joined(separator: ", ")) will use the first theme until you choose another") }
            return parts.isEmpty ? "Nothing uses it." : parts.joined(separator: ". ") + "."
        case .stage: return "Stage screens and looks that use it go back to their own layout."
        case .lowerThird: return "Looks that use it show the words with their theme again."
        default: return "Screens keep showing what they show now."
        }
    }

    private func delete() {
        switch deleting {
        case .look(let id?):
            store.editShow { s in s.looks.removeAll { $0.id == id }; if s.lookID == id { s.lookID = s.looks.first?.id } }
            design.pick = .look(nil).resolved
        case .themes(let id?):
            store.editShow { s in
                s.themes.removeAll { $0.id == id }
                if var m = s.typeThemes { for (k, v) in m where v == id { m[k] = nil }; s.typeThemes = m }
                for i in s.looks.indices { for (sid, var sl) in s.looks[i].screens where sl.themeID == id { sl.themeID = nil; s.looks[i].screens[sid] = sl } }
            }
            for var p in store.presentations where p.themeID == id || p.streamThemeID == id {
                if p.themeID == id { p.themeID = nil }
                if p.streamThemeID == id { p.streamThemeID = nil }
                store.update(p)
            }
            design.pick = .themes(nil).resolved
        case .stage(let id?):
            store.editShow { s in
                s.stageLayouts.removeAll { $0.id == id }
                for i in s.screens.indices where s.screens[i].stageLayoutID == id { s.screens[i].stageLayoutID = s.stageLayouts.first?.id }
                for i in s.looks.indices { for (sid, var sl) in s.looks[i].screens where sl.stageLayoutID == id { sl.stageLayoutID = nil; s.looks[i].screens[sid] = sl } }
            }
            live.stageLayouts = live.stageLayouts.filter { $0.value != id }
            design.pick = .stage(nil).resolved
        case .lowerThird(let id?):
            store.editShow { s in
                s.lowerThirds.removeAll { $0.id == id }
                for i in s.looks.indices { for (sid, var sl) in s.looks[i].screens where sl.lowerThirdID == id { sl.lowerThirdID = nil; s.looks[i].screens[sid] = sl } }
            }
            design.pick = .lowerThird(nil).resolved
        default: break
        }
        deleting = nil
    }
}

/// A theme dragged from the list onto a look's screen.
enum ThemeDrag {
    static let prefix = "cuescreens-theme:"
    static func id(_ s: String) -> UUID? { s.hasPrefix(prefix) ? UUID(uuidString: String(s.dropFirst(prefix.count))) : nil }
}

// MARK: - Theme editor

/// A theme on a big preview: drag the text box to move it, its corner to size
/// it; type, font, color and background on the right.
struct ThemeEditor: View {
    @Binding var theme: Theme
    @Bindable var design = DesignWindow.shared
    var store = Store.shared

    var body: some View {
        // One split only (the window's): a split inside a split shared its width badly and clipped the preview.
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    TextField("Name", text: $theme.name).textFieldStyle(.plain).font(Signal.sans(20, .bold))
                        .frame(minWidth: 180).layoutPriority(1)
                    Spacer()
                    Picker("Preview", selection: $design.sample) {
                        ForEach(PresentationKind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).fixedSize()
                    .help("What the preview shows")
                }
                ThemeCanvas(theme: $theme, sample: design.sample, previewStart: design.previewStart)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                usedBy
                Spacer(minLength: 0)
            }
            .padding(18)
            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Hairline(vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ThemeTextInspector(style: $theme.text)
                    TextEffectsInspector(style: $theme.text)
                    TextBuildInspector(animation: Binding(get: { theme.text.animation }, set: { theme.text.animation = $0 })) { design.previewStart = Date() }
                    boxInspector
                    backgroundInspector
                }
                .padding(16)
            }
            .frame(width: 310)
            .background(Brand.panel)
        }
    }

    /// Which types this theme is the default for, as switches, and who picked it on their own.
    private var usedBy: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caps("Default theme for")
            FlowRow(spacing: 6) {
                ForEach(PresentationKind.allCases, id: \.self) { k in
                    let on = store.show.typeThemes?[k.rawValue] == theme.id
                    Button {
                        store.setTypeTheme(k, on ? nil : theme.id)
                    } label: {
                        Label(k.plural, systemImage: on ? "checkmark" : k.icon)
                            .font(Signal.sans(12, .semibold))
                            .padding(.horizontal, 10).frame(height: 26)
                            .foregroundStyle(on ? Signal.accent : Signal.inkMuted)
                            .background(Capsule().fill(on ? Signal.accentSoft : Signal.surfaceRaised))
                    }
                    .buttonStyle(.plain)
                    .help(on ? "\(k.plural) use this theme. Click to stop." : "Use this theme for \(k.plural.lowercased())")
                }
            }
            let own = store.presentations.filter { $0.themeID == theme.id }.count
            let looks = store.show.looks.filter { $0.screens.values.contains { $0.themeID == theme.id } }.map(\.name)
            Text([own > 0 ? "\(own) presentation\(own == 1 ? "" : "s") picked it on their own" : nil,
                  looks.isEmpty ? nil : "Looks: \(looks.joined(separator: ", "))"].compactMap { $0 }.joined(separator: ". "))
                .font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
        }
    }

    private var boxInspector: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caps("Text box")
            HStack(spacing: 6) {
                ForEach([("Full", Box.safe), ("Lower third", Box.lowerThird), ("Top", Box(x: 120, y: 60, w: 1680, h: 300))], id: \.0) { name, b in
                    PillButton(title: name) { theme.textBox = b }
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow { number("X", $theme.textBox.x); number("Y", $theme.textBox.y) }
                GridRow { number("Width", $theme.textBox.w); number("Height", $theme.textBox.h) }
            }
            Text("Or drag the box on the preview. Its corner sizes it.").font(Signal.bodySm).foregroundStyle(Signal.inkSubtle)
        }
    }

    private var backgroundInspector: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caps("Background")
            HStack {
                ColorPicker("Color", selection: Binding(get: { theme.background.color }, set: { theme.background = RGBA($0) }))
                Spacer()
                PillButton(title: "Transparent") { theme.background = .clear }
                    .help("Nothing behind the words: video and pictures on the media layer show through")
            }
            HStack {
                Text(theme.media?.name ?? "No picture or video").lineLimit(1).foregroundStyle(Signal.inkMuted)
                Spacer()
                PillButton(title: "Choose…") { if let p = pickFile() { theme.media = MediaRef.from(url: URL(fileURLWithPath: p)) } }
                if theme.media != nil { PillButton(title: "Remove") { theme.media = nil } }
            }
        }
    }

    private func number(_ label: String, _ v: Binding<Double>) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(Signal.inkMuted).frame(width: 46, alignment: .leading)
            TextField("", value: v, format: .number.precision(.fractionLength(0))).textFieldStyle(.roundedBorder).frame(width: 70)
        }
    }
}

/// The preview: a sample slide in the theme, with its text box to drag.
struct ThemeCanvas: View {
    @Binding var theme: Theme
    var sample: PresentationKind
    var previewStart: Date? = nil
    @State private var start: Box?

    static func slide(_ kind: PresentationKind) -> Slide {
        switch kind {
        case .song: .text("Amazing grace how sweet the sound\nThat saved a wretch like me")
        case .message: .text("Grace changes everything")
        case .announcement: .text("Family lunch after the second service\nEveryone is welcome")
        case .scripture: .text("For God so loved the world, that he gave his only begotten Son\nJohn 3:16")
        case .other: .text("Welcome")
        }
    }

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width / canvasSize.width, geo.size.height / canvasSize.height)
            let b = theme.textBox
            ZStack(alignment: .topLeading) {
                CanvasFit(transparent: true) { SlideCanvas(slide: Self.slide(sample), theme: theme).environment(\.buildStart, previewStart) }
                Rectangle()
                    .strokeBorder(Signal.accent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .background(Color.white.opacity(0.001))
                    .frame(width: b.w * s, height: b.h * s)
                    .offset(x: b.x * s, y: b.y * s)
                    .gesture(DragGesture(minimumDistance: 1)
                        .onChanged { v in
                            let o = start ?? b; if start == nil { start = b }
                            theme.textBox.x = clamp((o.x + v.translation.width / s).rounded(), 0, canvasSize.width - o.w)
                            theme.textBox.y = clamp((o.y + v.translation.height / s).rounded(), 0, canvasSize.height - o.h)
                        }
                        .onEnded { _ in start = nil })
                    .onHover { h in if h { NSCursor.openHand.push() } else { NSCursor.pop() } }
                Circle().fill(Signal.accent).frame(width: 12, height: 12)
                    .offset(x: (b.x + b.w) * s - 6, y: (b.y + b.h) * s - 6)
                    .gesture(DragGesture(minimumDistance: 1)
                        .onChanged { v in
                            let o = start ?? b; if start == nil { start = b }
                            theme.textBox.w = clamp((o.w + v.translation.width / s).rounded(), 100, canvasSize.width - o.x)
                            theme.textBox.h = clamp((o.h + v.translation.height / s).rounded(), 60, canvasSize.height - o.y)
                        }
                        .onEnded { _ in start = nil })
                    .onHover { h in if h { NSCursor.crosshair.push() } else { NSCursor.pop() } }
            }
            .frame(width: canvasSize.width * s, height: canvasSize.height * s)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Signal.line))
    }

    private func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, lo), max(lo, hi)) }
}

/// Font, size, color, alignment and effects, laid out for a narrow column.
struct ThemeTextInspector: View {
    @Binding var style: TextStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Caps("Text")
            Picker("Font", selection: $style.font) {
                ForEach(TextStyleEditor.families, id: \.self) { Text($0).tag($0) }
            }
            HStack {
                Picker("Weight", selection: $style.weight) {
                    ForEach([100, 200, 300, 400, 500, 600, 700, 800, 900], id: \.self) { Text(Self.weightName($0)).tag($0) }
                }
                Toggle("Italic", isOn: $style.italic).toggleStyle(.checkbox)
            }
            HStack {
                Text("Size").foregroundStyle(Signal.inkMuted)
                Slider(value: $style.size, in: 20...220)
                TextField("", value: $style.size, format: .number.precision(.fractionLength(0))).textFieldStyle(.roundedBorder).frame(width: 52)
            }
            HStack {
                ColorPicker("Color", selection: Binding(get: { style.color.color }, set: { style.color = RGBA($0) }))
                Spacer()
                Toggle("All caps", isOn: $style.uppercase).toggleStyle(.checkbox)
            }
            Picker("Across", selection: $style.hAlign) {
                Image(systemName: "text.alignleft").tag(HAlign.leading)
                Image(systemName: "text.aligncenter").tag(HAlign.center)
                Image(systemName: "text.alignright").tag(HAlign.trailing)
            }.pickerStyle(.segmented)
            Picker("Down", selection: $style.vAlign) {
                Text("Top").tag(VAlign.top); Text("Middle").tag(VAlign.middle); Text("Bottom").tag(VAlign.bottom)
            }.pickerStyle(.segmented)
            HStack {
                Text("Line spacing").foregroundStyle(Signal.inkMuted)
                Slider(value: $style.lineSpacing, in: -20...60)
                Text("\(Int(style.lineSpacing))").font(Signal.mono(11)).frame(width: 28, alignment: .trailing)
            }
            Toggle("Shrink to fit", isOn: $style.shrinkToFit).toggleStyle(.checkbox)
            HStack {
                Text("Outline").foregroundStyle(Signal.inkMuted)
                Slider(value: $style.outline, in: 0...12)
                ColorPicker("", selection: Binding(get: { style.outlineColor.color }, set: { style.outlineColor = RGBA($0) })).labelsHidden()
            }
        }
    }

    static func weightName(_ w: Int) -> String {
        switch w {
        case 100: "Thin"
        case 200: "Extra light"
        case 300: "Light"
        case 400: "Regular"
        case 500: "Medium"
        case 600: "Semibold"
        case 700: "Bold"
        case 800: "Extra bold"
        default: "Black"
        }
    }
}

// MARK: - Look editor

/// A look: per audience screen, the layers it shows and the theme it draws
/// with; per stage screen, its layout. Drop a theme from the list on a
/// screen to use it there.
struct LookEditor: View {
    @Binding var look: Look
    var store = Store.shared
    var live = Live.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    TextField("Name", text: $look.name).textFieldStyle(.plain).font(Signal.sans(20, .bold))
                    Spacer()
                    if look.id == store.currentLook.id {
                        Badge(text: "Live", tone: .danger).fixedSize()
                    } else {
                        PrimaryButton(title: "Make live", icon: "play.fill", height: Signal.controlSM) { live.perform(.setLook(look.id)) }
                    }
                }
                Text("What each screen shows in this look. Drag a theme from the list onto a screen to draw its words with that theme.")
                    .font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
                    ForEach(store.show.screens.filter(\.enabled)) { screen in
                        // Each card is its own accessibility group named for its screen, so VoiceOver and scripts reach
                        // the Stream card's menus, not copies of Front Screens'.
                        Group { if screen.role == .stage { stageCard(screen) } else { audienceCard(screen) } }
                            .id(screen.id)
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel(screen.name)
                    }
                }
            }
            .padding(18)
        }
    }

    private func binding(_ screen: ScreenConfig) -> Binding<ScreenLook> {
        Binding(get: { look.look(for: screen.id) }, set: { look.screens[screen.id] = $0 })
    }

    private func audienceCard(_ screen: ScreenConfig) -> some View {
        let sl = binding(screen)
        return ScreenCard(title: screen.name, icon: "display") {
            CanvasFit(transparent: true) {
                if sl.wrappedValue.layers.contains(.slide) {
                    if let lt = store.show.lowerThirds.first(where: { $0.id == sl.wrappedValue.lowerThirdID }) {
                        LowerThirdView(design: lt, words: "Amazing grace how sweet the sound\nThat saved a wretch like me")
                    } else {
                        SlideCanvas(slide: ThemeCanvas.slide(.song), theme: store.theme(sl.wrappedValue.themeID) ?? store.typeTheme(.song) ?? store.defaultTheme)
                    }
                }
            }
            .aspectRatio(CGFloat(screen.width) / CGFloat(max(1, screen.height)), contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            FlowRow(spacing: 4) {
                ForEach(Layer.allCases) { layer in
                    let on = sl.wrappedValue.layers.contains(layer)
                    Button {
                        if on { sl.wrappedValue.layers.remove(layer) } else { sl.wrappedValue.layers.insert(layer) }
                    } label: {
                        Text(layer.title).font(Signal.sans(11, .semibold))
                            .padding(.horizontal, 8).frame(height: 22)
                            .foregroundStyle(on ? Signal.accent : Signal.inkSubtle)
                            .background(Capsule().fill(on ? Signal.accentSoft : .clear))
                            .overlay(Capsule().stroke(on ? .clear : Signal.line))
                    }
                    .buttonStyle(.plain)
                }
            }
            Picker("Theme", selection: sl.themeID) {
                Text("Each presentation's own").tag(UUID?.none)
                Divider()
                ForEach(store.show.themes) { Text($0.name).tag(Optional($0.id)) }
            }
            .disabled(sl.wrappedValue.lowerThirdID != nil)
            .accessibilityLabel("\(screen.name) theme")
            Picker("Lower third", selection: sl.lowerThirdID) {
                Text("None (slides)").tag(UUID?.none)
                Divider()
                ForEach(store.show.lowerThirds) { Text($0.name).tag(Optional($0.id)) }
            }
            .help("Show the words on this screen as a lower third instead of slides")
            .accessibilityLabel("\(screen.name) lower third")
        }
        .dropDestination(for: String.self) { items, _ in
            guard let id = items.compactMap(ThemeDrag.id).first else { return false }
            sl.wrappedValue.themeID = id
            return true
        }
    }

    private func stageCard(_ screen: ScreenConfig) -> some View {
        let sl = binding(screen)
        let shown = sl.wrappedValue.stageLayoutID ?? screen.stageLayoutID
        return ScreenCard(title: screen.name, icon: "music.mic") {
            if let layout = store.show.stageLayouts.first(where: { $0.id == shown }) {
                StagePreview(layout: layout).aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 3))
            }
            Picker("Stage layout", selection: sl.stageLayoutID) {
                Text("The screen's own (\(store.show.stageLayouts.first { $0.id == screen.stageLayoutID }?.name ?? "none"))").tag(UUID?.none)
                Divider()
                ForEach(store.show.stageLayouts) { Text($0.name).tag(Optional($0.id)) }
            }
            .accessibilityLabel("\(screen.name) stage layout")
        }
    }
}

struct ScreenCard<Content: View>: View {
    var title: String
    var icon: String
    @ViewBuilder var content: () -> Content
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(Signal.sans(13, .semibold))
            content()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceRaised.opacity(0.5)))
        .overlay(RoundedRectangle(cornerRadius: Signal.rSM).stroke(Signal.line))
    }
}

// MARK: - Stage layouts

/// The stage layout editor, with where it is used and how to put it up.
struct StageDesigner: View {
    @Binding var layout: StageLayout
    var store = Store.shared
    var live = Live.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    TextField("Name", text: $layout.name).textFieldStyle(.plain).font(Signal.sans(20, .bold))
                    Spacer()
                    // Drag this chip onto a slide: the slide puts the layout up when it goes live.
                    CommandChip(title: "Stage \(layout.name)", icon: "music.mic")
                        .slideCommand(SlideCommand(title: "Stage \(layout.name)", actions: [.setStageLayout(screen: nil, layout: layout.id)]))
                        .help("Drag onto a slide in the main window: that slide puts this layout on the stage screens")
                    PrimaryButton(title: "Show on stage", icon: "play.fill", height: Signal.controlSM) {
                        live.perform(.setStageLayout(screen: nil, layout: layout.id))
                    }
                }
                StageLayoutEditor(layout: $layout)
                let stages = store.show.screens.filter { $0.role == .stage }
                if !stages.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Caps("Each stage screen's own layout")
                        ForEach(stages) { s in
                            Toggle(s.name, isOn: Binding(get: { s.stageLayoutID == layout.id }, set: { on in
                                store.editShow { sh in
                                    if let i = sh.screens.firstIndex(where: { $0.id == s.id }) {
                                        sh.screens[i].stageLayoutID = on ? layout.id : (sh.stageLayouts.first { $0.id != layout.id }?.id)
                                    }
                                }
                            })).toggleStyle(.checkbox)
                        }
                        Text("A look can change it, and so can a slide with this layout dropped on it, until the next look.")
                            .font(Signal.bodySm).foregroundStyle(Signal.inkSubtle)
                    }
                }
            }
            .padding(18)
        }
    }
}
