import SwiftUI

// Programmer mode. One layout for building the show: the service and library on the left, the slides
// in the middle, a drawer under them (Macros, By the clock, Media, Audio), and one inspector on the right that
// shows whatever is picked: the slide, the macro clicked in the drawer, or the screens and tools column.
// Looks and Canvases are pages of their own, picked in the sidebar.

// MARK: - Inspector

struct ProgrammerInspector: View {
    @Bindable var ui = UIState.shared
    var store = Store.shared

    var body: some View {
        VStack(spacing: 0) {
            Segments(items: UIState.InspectorFocus.allCases.map { ($0, $0.rawValue) }, selection: $ui.inspector, spacing: 18)
                .padding(.horizontal, 16)
                .background(Signal.surfaceHeader)
            switch ui.inspector {
            case .slide: EditRail { SlidePanel() }
            case .macro: EditRail { macroPane }
            case .tools: Inspector()
            }
        }
        .background(Signal.surface)
        // Clicking a slide brings its panel back.
        .onChange(of: ui.selectedSlideID) { if ui.inspector == .macro { ui.inspector = .slide } }
    }

    @ViewBuilder private var macroPane: some View {
        if let id = ui.macroToEdit, let i = store.show.macros.firstIndex(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 18) {
                MacroDetail(macro: store.showBinding.macros[i])
                Hairline()
                MacroUses(id: id)
            }
        } else {
            EmptyNote(text: "Click a macro in the drawer to edit its steps. Drag one onto a slide to run it when that slide goes live.")
        }
    }
}

// MARK: - Macro drawer

struct MacroDrawer: View {
    @Bindable var ui = UIState.shared
    var store = Store.shared
    @AppStorage("drawerMacroCollection") private var collection = ""
    @State private var search = ""

    private var macros: [Macro] {
        let s = store.show
        var list = s.macros
        if let c = s.macroCollections.first(where: { $0.id.uuidString == collection }) {
            let byID = Dictionary(s.macros.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            list = c.items.compactMap { byID[$0] }
        }
        return search.isEmpty ? list : list.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                chip("All", id: "")
                ForEach(store.show.macroCollections) { c in chip(c.name, id: c.id.uuidString) }
                Spacer(minLength: 12)
                Text("Drag onto a slide. Click to edit.").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
                TextField("Find a macro", text: $search).textFieldStyle(.roundedBorder).frame(width: 170)
                Button { newMacro() } label: { Label("New macro", systemImage: "plus") }
                    .buttonStyle(.borderless).font(Signal.sans(12, .semibold))
            }
            .padding(.horizontal, 16).frame(height: 40)
            Hairline()
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 8)], spacing: 8) {
                    ForEach(macros) { m in DrawerMacroTile(macro: m, selected: ui.inspector == .macro && ui.macroToEdit == m.id) }
                }
                .padding(12)
                if macros.isEmpty { EmptyNote(text: store.show.macros.isEmpty ? "No macros yet. Make one with New macro, or ask Claude to set up the service's macros." : "No macro matches.") }
            }
        }
    }

    private func chip(_ title: String, id: String) -> some View {
        let on = collection == id
        return Button { collection = id } label: {
            Text(title).font(Signal.sans(11, .semibold)).lineLimit(1)
                .foregroundStyle(on ? Signal.accent : Signal.inkMuted)
                .padding(.horizontal, 10).frame(height: 24)
                .background(Capsule().fill(on ? Signal.accentSoft : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func newMacro() {
        let m = Macro(name: "New macro")
        store.editShow { $0.macros.append(m) }
        ui.macroToEdit = m.id
        ui.inspector = .macro
    }
}

/// A macro in Programmer's drawer: click to open it in the inspector, drag onto a slide to run it there.
struct DrawerMacroTile: View {
    var macro: Macro
    var selected: Bool
    var ui = UIState.shared
    var store = Store.shared
    @State private var hovering = false

    var body: some View {
        Button { ui.macroToEdit = macro.id; ui.inspector = .macro } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    RoundedRectangle(cornerRadius: Signal.rXS).fill(macro.color.color).frame(width: 10, height: 10)
                    Text(macro.name).font(Signal.sans(12, .semibold)).foregroundStyle(Signal.ink).lineLimit(1)
                    Spacer(minLength: 4)
                    if macro.stepsBy == "ai" { Image(systemName: "sparkles").font(.system(size: 9)).foregroundStyle(Signal.inkSubtle) }
                    Text("\(macro.actions.count)").font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle)
                }
                Text(MacroTile.summary(macro)).font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(selected ? Signal.accentSoft : (hovering ? Signal.surfaceRaised.opacity(0.8) : Signal.surfaceRaised)))
            .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(selected ? Signal.accent : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(MacroTile.summary(macro))
        .contextMenu {
            Button("Run now") { Live.shared.perform(.macro(macro.id)) }
            Button("Edit") { ui.macroToEdit = macro.id; ui.inspector = .macro }
            Button("Duplicate") {
                var c = macro; c.id = UUID(); c.name = macro.name + " copy"
                store.editShow { $0.macros.append(c) }
            }
        }
        .slideCommand(SlideCommand(title: macro.name, actions: [.macro(macro.id)]))
    }
}

// MARK: - Looks

struct LooksSidebar: View {
    @Bindable var ui = UIState.shared
    var store = Store.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                SectionLabel("Looks").padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
                ForEach(store.show.looks) { l in
                    row(l.name, trailing: l.id == store.currentLook.id ? "live" : nil, selected: ui.lookCell?.look == l.id) {
                        let screen = ui.lookCell?.screen ?? store.show.screens.first(where: \.enabled)?.id
                        if let screen { ui.lookCell = .init(look: l.id, screen: screen) }
                    }
                }
                Button { addLook() } label: { Label("Add a look", systemImage: "plus") }
                    .buttonStyle(.borderless).font(Signal.sans(12, .semibold)).padding(.horizontal, 14).padding(.vertical, 6)
                SectionLabel("Themes").padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 4)
                ForEach(store.show.themes) { t in
                    row(t.name, trailing: nil, selected: false) { DesignWindow.open(.themes(t.id)) }
                }
                SectionLabel("Stage layouts").padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 4)
                ForEach(store.show.stageLayouts) { st in
                    row(st.name, trailing: nil, selected: false) { DesignWindow.open(.stage(st.id)) }
                }
                if !store.show.lowerThirds.isEmpty {
                    SectionLabel("Lower thirds").padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 4)
                }
                ForEach(store.show.lowerThirds) { lt in
                    row(lt.name, trailing: nil, selected: false) { DesignWindow.open(.lowerThird(lt.id)) }
                }
            }
            .padding(.bottom, 12)
        }
    }

    private func row(_ title: String, trailing: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).font(Signal.sans(13)).lineLimit(1).foregroundStyle(Signal.ink)
                Spacer(minLength: 4)
                if let trailing { StatusChip(trailing, .live).scaleEffect(0.85) }
            }
            .padding(.horizontal, 14).frame(height: 28)
            .background(selected ? Signal.accentSoft : .clear)
            .overlay(alignment: .leading) { if selected { Rectangle().fill(Signal.accent).frame(width: 2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func addLook() {
        let l = Look(name: "New look")
        store.editShow { $0.looks.append(l) }
        if let s = store.show.screens.first(where: \.enabled) { ui.lookCell = .init(look: l.id, screen: s.id) }
    }
}

/// Looks as a grid: a row per look, a column per screen. A cell is that screen in that look.
struct LooksPage: View {
    @Bindable var ui = UIState.shared
    var store = Store.shared
    var live = Live.shared

    private var screens: [ScreenConfig] { store.show.screens.filter(\.enabled) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                PageHeader(eyebrow: "Looks", title: "What each screen shows",
                           subtitle: "A look decides what every screen shows. Pick a cell to change one screen in one look.") {
                    legend
                }
                ScrollView([.vertical, .horizontal]) {
                    Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 10) {
                        GridRow {
                            Color.clear.frame(width: 120, height: 1)
                            ForEach(screens) { s in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(s.name).font(Signal.sans(13, .bold)).lineLimit(1)
                                    Text(s.role == .stage ? "Stage" : "Audience").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                                }
                                .frame(width: 200, alignment: .leading)
                            }
                        }
                        ForEach(store.show.looks) { l in
                            GridRow {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(l.name).font(Signal.sans(13, .bold)).foregroundStyle(ui.lookCell?.look == l.id ? Signal.accent : Signal.ink)
                                    if l.id == store.currentLook.id { StatusChip("Live", .live) }
                                    else { Button("Take live") { live.perform(.setLook(l.id)) }.buttonStyle(.borderless).font(Signal.sans(11)) }
                                }
                                .frame(width: 120, alignment: .leading)
                                ForEach(screens) { s in cell(l, s) }
                            }
                        }
                    }
                    .padding(.bottom, 16)
                }
            }
            .padding(.horizontal, 20).padding(.top, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Signal.bg)
            LookCellInspector()
        }
        .onAppear {
            if ui.lookCell == nil, let l = store.show.looks.first, let s = screens.first { ui.lookCell = .init(look: l.id, screen: s.id) }
        }
    }

    private var legend: some View {
        HStack(spacing: 12) {
            ForEach(Layer.allCases) { l in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: Signal.rXS).fill(LookPicture.tint(l)).frame(width: 8, height: 8)
                    Text(l.title).font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
                }
            }
        }
    }

    private func cell(_ l: Look, _ s: ScreenConfig) -> some View {
        let sl = l.look(for: s.id)
        let on = ui.lookCell == .init(look: l.id, screen: s.id)
        return Button { ui.lookCell = .init(look: l.id, screen: s.id) } label: {
            VStack(alignment: .leading, spacing: 6) {
                LookPicture(screen: s, look: sl).frame(width: 184, height: 103.5)
                HStack(spacing: 4) {
                    ForEach(Layer.allCases) { layer in
                        RoundedRectangle(cornerRadius: Signal.rXS)
                            .fill(sl.layers.contains(layer) ? LookPicture.tint(layer) : .clear)
                            .overlay(RoundedRectangle(cornerRadius: Signal.rXS).stroke(sl.layers.contains(layer) ? .clear : Signal.lineStrong))
                            .frame(width: 8, height: 8)
                    }
                    Spacer(minLength: 4)
                    Text(LookPicture.styleName(s, sl)).font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
                }
            }
            .padding(8)
            .frame(width: 200)
            .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(on ? Signal.accentSoft : Signal.surface))
            .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(on ? Signal.accent : Signal.line, lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A small drawing of what a screen shows in a look: media, words, announcements, overlays and messages,
/// placed the way the look puts them. A sketch, not a render, so a grid of them stays light.
struct LookPicture: View {
    var screen: ScreenConfig
    var look: ScreenLook
    var store = Store.shared

    static func tint(_ l: Layer) -> Color {
        switch l {
        case .media: Signal.accentStrong
        case .slide: Signal.ink
        case .announcements: Signal.warning
        case .props: Signal.hex("#B8AEF5")
        case .messages: Signal.success
        }
    }

    static func styleName(_ s: ScreenConfig, _ sl: ScreenLook) -> String {
        let show = Store.shared.show
        if sl.layers.isEmpty { return "Nothing" }
        if s.role == .stage { return show.stageLayouts.first { $0.id == (sl.stageLayoutID ?? s.stageLayoutID) }?.name ?? "Stage layout" }
        if let lt = sl.lowerThirdID, let n = show.lowerThirds.first(where: { $0.id == lt })?.name { return n }
        if let t = sl.themeID, let n = show.themes.first(where: { $0.id == t })?.name { return n }
        return "Presentation's theme"
    }

    var body: some View {
        ZStack {
            Signal.surfaceSunken
            if look.layers.contains(.media) {
                LinearGradient(colors: [Signal.hex("#8A5426"), Signal.hex("#4F7F99"), Signal.hex("#24467A")], startPoint: .leading, endPoint: .trailing)
                    .opacity(look.songsWordsOnly ? 0.45 : 0.85)
            }
            if screen.role == .stage {
                Text(Self.styleName(screen, look)).font(Signal.sans(11, .semibold)).foregroundStyle(Signal.inkMuted)
            } else {
                if look.layers.contains(.announcements) {
                    RoundedRectangle(cornerRadius: 2).fill(Signal.warningSoft).overlay(RoundedRectangle(cornerRadius: 2).stroke(Signal.warning))
                        .padding(.horizontal, 18).padding(.vertical, 20)
                }
                if look.layers.contains(.slide) {
                    VStack(spacing: 4) {
                        Capsule().fill(Signal.ink.opacity(0.8)).frame(width: 100, height: 5)
                        Capsule().fill(Signal.ink.opacity(0.8)).frame(width: 70, height: 5)
                    }
                    .padding(look.lowerThirdID != nil ? .bottom : .top, 10)
                    .frame(maxHeight: .infinity, alignment: look.lowerThirdID != nil ? .bottom : .center)
                }
                if look.layers.contains(.messages) {
                    Rectangle().fill(Signal.successSoft).frame(height: 12).frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            if look.layers.isEmpty {
                Text("NOTHING").font(Signal.sans(9, .bold)).tracking(1).foregroundStyle(Signal.lineStrong)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Signal.rSM))
    }
}

/// The inspector for one screen in one look: which layers it shows and how the words are styled.
struct LookCellInspector: View {
    var ui = UIState.shared
    var store = Store.shared
    var live = Live.shared

    var body: some View {
        InspectorColumn {
            if let cell = ui.lookCell,
               let li = store.show.looks.firstIndex(where: { $0.id == cell.look }),
               let screen = store.show.screens.first(where: { $0.id == cell.screen }) {
                let look = store.show.looks[li]
                let sl = look.look(for: screen.id)
                InspectorTitle(eyebrow: "Look: \(look.name)", title: screen.name)
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel("Layers, bottom to top")
                    ForEach(Layer.allCases) { layer in
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: Signal.rXS).fill(LookPicture.tint(layer)).frame(width: 8, height: 8)
                            Text(layer.title).font(Signal.sans(13))
                            Spacer()
                            Toggle("", isOn: Binding(get: { sl.layers.contains(layer) }, set: { on in
                                edit(li, screen.id) { if on { $0.layers.insert(layer) } else { $0.layers.remove(layer) } }
                            }))
                            .toggleStyle(.switch).controlSize(.small).labelsHidden()
                        }
                        .frame(height: 26)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    if screen.role == .stage {
                        FieldRow("Stage layout") {
                            Picker("", selection: Binding(get: { sl.stageLayoutID }, set: { v in edit(li, screen.id) { $0.stageLayoutID = v } })) {
                                Text("The screen's own").tag(UUID?.none)
                                ForEach(store.show.stageLayouts) { Text($0.name).tag(Optional($0.id)) }
                            }.labelsHidden()
                        }
                    } else {
                        FieldRow("Words theme") {
                            Picker("", selection: Binding(get: { sl.themeID }, set: { v in edit(li, screen.id) { $0.themeID = v } })) {
                                Text("The presentation's").tag(UUID?.none)
                                ForEach(store.show.themes) { Text($0.name).tag(Optional($0.id)) }
                            }.labelsHidden()
                        }
                        FieldRow("Lower third") {
                            Picker("", selection: Binding(get: { sl.lowerThirdID }, set: { v in edit(li, screen.id) { $0.lowerThirdID = v } })) {
                                Text("None").tag(UUID?.none)
                                ForEach(store.show.lowerThirds) { Text($0.name).tag(Optional($0.id)) }
                            }.labelsHidden()
                        }
                        FieldRow("Songs") {
                            Toggle("Words only, no media", isOn: Binding(get: { sl.songsWordsOnly }, set: { v in edit(li, screen.id) { $0.songsWordsOnly = v } }))
                                .toggleStyle(.checkbox)
                        }
                        FieldRow("Media from") {
                            Text(store.mediaCanvas(forScreen: screen.id)?.name.appending(" canvas") ?? "The main media layer")
                                .foregroundStyle(Signal.inkMuted)
                        }
                    }
                }
                HStack(spacing: 8) {
                    if look.id == store.currentLook.id { StatusChip("Live now", .live) }
                    else { Button("Take this look live") { live.perform(.setLook(look.id)) } }
                    Spacer()
                    Button("Open in Design") { DesignWindow.open(.look(look.id)) }.buttonStyle(.borderless)
                }
                .font(Signal.sans(12))
                Text("A look never changes which port a screen goes out on. That's patched in Setup.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
            } else {
                EmptyNote(text: "Pick a cell in the grid to change one screen in one look.")
            }
        }
    }

    private func edit(_ li: Int, _ screen: UUID, _ change: @escaping (inout ScreenLook) -> Void) {
        store.editShow { s in
            guard s.looks.indices.contains(li) else { return }
            var sl = s.looks[li].look(for: screen)
            change(&sl)
            s.looks[li].screens[screen] = sl
        }
    }
}

// MARK: - Canvases

struct CanvasSidebar: View {
    @Bindable var ui = UIState.shared
    var store = Store.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                SectionLabel("Canvases").padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
                ForEach(store.show.canvases) { c in
                    row(c.name, trailing: "\(c.width) × \(c.height)", warn: false, selected: ui.canvasID == c.id) { ui.canvasID = c.id }
                }
                Button { addCanvas() } label: { Label("Add a canvas", systemImage: "plus") }
                    .buttonStyle(.borderless).font(Signal.sans(12, .semibold)).padding(.horizontal, 14).padding(.vertical, 6)
                SectionLabel("Screens").padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 4)
                ForEach(store.show.screens) { s in
                    let unpatched = s.enabled && s.output == .none
                    row(s.name, trailing: !s.enabled ? "Off" : (unpatched ? "Not patched" : (store.canvas(s.canvasID)?.name ?? (s.role == .stage ? "Stage" : "Own media"))),
                        warn: unpatched, selected: ui.canvasScreenID == s.id) {
                        ui.canvasScreenID = s.id
                        if let c = s.canvasID { ui.canvasID = c }
                    }
                }
                Button { addScreen() } label: { Label("Add a screen", systemImage: "plus") }
                    .buttonStyle(.borderless).font(Signal.sans(12, .semibold)).padding(.horizontal, 14).padding(.vertical, 6)
            }
            .padding(.bottom, 12)
        }
    }

    private func row(_ title: String, trailing: String, warn: Bool, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).font(Signal.sans(13)).lineLimit(1).foregroundStyle(Signal.ink)
                Spacer(minLength: 4)
                Text(trailing).font(Signal.sans(10)).foregroundStyle(warn ? Signal.warning : Signal.inkSubtle).lineLimit(1)
            }
            .padding(.horizontal, 14).frame(height: 28)
            .background(selected ? Signal.accentSoft : .clear)
            .overlay(alignment: .leading) { if selected { Rectangle().fill(Signal.accent).frame(width: 2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func addCanvas() {
        let c = MediaCanvas(name: "New canvas")
        store.editShow { $0.canvases.append(c) }
        ui.canvasID = c.id
    }

    private func addScreen() {
        let s = ScreenConfig(name: "New screen")
        store.editShow { $0.screens.append(s) }
        ui.canvasScreenID = s.id
    }
}

/// A canvas drawn to scale with its screens on it: drag a screen to move it, drag its corner to resize it.
/// Under it, what plays across the canvas.
struct CanvasPage: View {
    @Bindable var ui = UIState.shared
    var store = Store.shared
    var live = Live.shared

    private var canvas: MediaCanvas? {
        store.show.canvases.first { $0.id == ui.canvasID } ?? store.show.canvases.first
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                if let c = canvas {
                    PageHeader(eyebrow: "Canvas", title: c.name, subtitle: "\(c.width) × \(c.height). Drag a screen to move it, drag its corner to resize it.")
                    CanvasStage(canvasID: c.id)
                        .frame(maxWidth: .infinity)
                        .aspectRatio(CGFloat(c.width) / CGFloat(max(1, c.height)), contentMode: .fit)
                        .frame(maxHeight: 340)
                    playsOn(c)
                } else {
                    PageHeader(eyebrow: "Canvas", title: "No canvases yet",
                               subtitle: "A canvas is one picture across several screens, like an LED wall made of panels. Add one in the sidebar.")
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Signal.bg)
            CanvasScreenInspector()
        }
        .onAppear { if ui.canvasID == nil { ui.canvasID = store.show.canvases.first?.id } }
    }

    private func playsOn(_ c: MediaCanvas) -> some View {
        let own = live.canvasMedia[c.id]
        return KitPanel(title: "Plays on this canvas", note: own.map { "Now: \($0.name)" } ?? "Now: the main media layer") {
            VStack(alignment: .leading, spacing: 12) {
                Text("With nothing of its own, \(c.name) stretches whatever is on the main media layer over every screen on it. Pick media here to play it across the canvas, or fire it from a slide with the Canvas step.")
                    .font(Signal.sans(12)).foregroundStyle(Signal.inkMuted).fixedSize(horizontal: false, vertical: true)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        mediaTile(nil, title: "Main media layer", on: own == nil) { live.perform(.canvasMedia(canvas: c.id, media: nil)) }
                        ForEach(store.show.media.filter { $0.kind == .video || $0.kind == .image }.prefix(24)) { m in
                            mediaTile(m, title: m.name, on: own?.path == m.path) { live.perform(.canvasMedia(canvas: c.id, media: m)) }
                        }
                    }
                }
            }
        }
    }

    private func mediaTile(_ m: MediaRef?, title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                ZStack {
                    Signal.surfaceSunken
                    if let m, let img = MediaLibrary.shared.thumb(m) { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) }
                    else if m == nil { Image(systemName: "rectangle.stack").foregroundStyle(Signal.inkSubtle) }
                }
                .frame(width: 136, height: 76.5).clipped()
                .clipShape(RoundedRectangle(cornerRadius: Signal.rSM))
                .overlay(RoundedRectangle(cornerRadius: Signal.rSM).stroke(on ? Signal.accent : Signal.line, lineWidth: on ? 2 : 1))
                Text(title).font(Signal.sans(11)).foregroundStyle(Signal.inkMuted).lineLimit(1).frame(width: 136, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
    }
}

/// The canvas itself, with each screen on it as a box that moves and resizes.
struct CanvasStage: View {
    var canvasID: UUID
    var ui = UIState.shared
    var store = Store.shared
    @State private var dragStart: [UUID: CanvasPart] = [:]

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceSunken)
                    .overlay(RoundedRectangle(cornerRadius: Signal.rSM).stroke(Signal.line))
                if let c = store.canvas(canvasID) {
                    // Screens on the same spot (a room screen and its NDI copy) share one box.
                    let on = store.show.screens.filter { $0.canvasID == canvasID }
                    let firsts = on.filter { s in on.first { ($0.canvasPart ?? CanvasPart()) == (s.canvasPart ?? CanvasPart()) }?.id == s.id }
                    ForEach(firsts) { s in
                        let names = on.filter { ($0.canvasPart ?? CanvasPart()) == (s.canvasPart ?? CanvasPart()) }.map(\.name)
                        box(s, c, w: w, h: h, names: names)
                    }
                }
            }
        }
    }

    private func box(_ s: ScreenConfig, _ c: MediaCanvas, w: CGFloat, h: CGFloat, names: [String]) -> some View {
        let p = s.canvasPart ?? CanvasPart()
        let on = ui.canvasScreenID == s.id
        let unpatched = s.enabled && s.output == .none
        let tint: Color = unpatched ? Signal.warning : (on ? Signal.accent : Signal.accentStrong)
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(on ? Signal.accentSoft.opacity(0.75) : Signal.bg.opacity(0.55))
            Rectangle().strokeBorder(tint, style: StrokeStyle(lineWidth: on ? 2 : 1, dash: unpatched ? [5, 4] : []))
            VStack(alignment: .leading, spacing: 2) {
                Text(names.joined(separator: " + ")).font(Signal.sans(12, .bold)).foregroundStyle(on ? Signal.accent : Signal.ink).lineLimit(2)
                Text("x \(Int(p.x * Double(c.width))) y \(Int(p.y * Double(c.height))) · \(Int(p.w * Double(c.width))) × \(Int(p.h * Double(c.height)))")
                    .font(Signal.mono(10)).foregroundStyle(Signal.inkMuted)
                if unpatched { StatusChip("Not patched", .warn) }
            }
            .padding(8)
            // The resize corner.
            Rectangle().fill(tint).frame(width: 10, height: 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .gesture(DragGesture().onChanged { v in
                    let start = dragStart[s.id] ?? p
                    if dragStart[s.id] == nil { dragStart[s.id] = p }
                    var q = start
                    q.w = min(1 - q.x, max(0.02, start.w + Double(v.translation.width / w)))
                    q.h = min(1 - q.y, max(0.02, start.h + Double(v.translation.height / h)))
                    set(s.id, snapped(q, c))
                }.onEnded { _ in dragStart[s.id] = nil })
        }
        .frame(width: max(8, w * p.w), height: max(8, h * p.h))
        .offset(x: w * p.x, y: h * p.y)
        .onTapGesture { ui.canvasScreenID = s.id }
        .gesture(DragGesture(minimumDistance: 3).onChanged { v in
            let start = dragStart[s.id] ?? p
            if dragStart[s.id] == nil { dragStart[s.id] = p }
            var q = start
            q.x = min(1 - q.w, max(0, start.x + Double(v.translation.width / w)))
            q.y = min(1 - q.h, max(0, start.y + Double(v.translation.height / h)))
            ui.canvasScreenID = s.id
            set(s.id, snapped(q, c))
        }.onEnded { _ in dragStart[s.id] = nil })
    }

    /// Whole pixels, so the numbers read cleanly and match what the outputs send.
    private func snapped(_ q: CanvasPart, _ c: MediaCanvas) -> CanvasPart {
        let W = Double(c.width), H = Double(c.height)
        return CanvasPart(x: (q.x * W).rounded() / W, y: (q.y * H).rounded() / H, w: (q.w * W).rounded() / W, h: (q.h * H).rounded() / H)
    }

    private func set(_ id: UUID, _ q: CanvasPart) {
        store.editShow { s in if let i = s.screens.firstIndex(where: { $0.id == id }) { s.screens[i].canvasPart = q } }
    }
}

/// The inspector for a screen: what it is (Programmer), and where it goes out (a link to Engineer).
struct CanvasScreenInspector: View {
    var ui = UIState.shared
    var store = Store.shared

    var body: some View {
        InspectorColumn {
            if let id = ui.canvasScreenID, let i = store.show.screens.firstIndex(where: { $0.id == id }) {
                let s = store.show.screens[i]
                InspectorTitle(eyebrow: s.canvasID.flatMap { store.canvas($0)?.name }.map { "Screen on \($0)" } ?? "Screen", title: s.name)
                VStack(alignment: .leading, spacing: 10) {
                    FieldRow("Name") { TextField("Name", text: bind(i, \.name)).textFieldStyle(.roundedBorder) }
                    FieldRow("Kind") {
                        Picker("", selection: bind(i, \.role)) { Text("Audience").tag(ScreenRole.audience); Text("Stage").tag(ScreenRole.stage) }
                            .labelsHidden().pickerStyle(.segmented)
                    }
                    FieldRow("Size") {
                        HStack(spacing: 6) {
                            TextField("W", value: bind(i, \.width), format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 70)
                            Text("×").foregroundStyle(Signal.inkSubtle)
                            TextField("H", value: bind(i, \.height), format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 70)
                        }
                    }
                    FieldRow("Canvas") {
                        Picker("", selection: bind(i, \.canvasID)) {
                            Text("None: its own media").tag(UUID?.none)
                            ForEach(store.show.canvases) { Text($0.name).tag(Optional($0.id)) }
                        }.labelsHidden()
                    }
                    FieldRow("On") { Toggle("Enabled", isOn: bind(i, \.enabled)).toggleStyle(.checkbox) }
                }
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel("Goes out on")
                    HStack(spacing: 8) {
                        if s.output == .none { StatusChip("Not patched", .warn) } else { StatusChip("Patched", .good) }
                        Text(EngineerText.output(s.output)).font(Signal.sans(12)).lineLimit(2)
                    }
                    Button("Patch in Setup") { ui.engineerPage = .videoOut; ui.mode = .engineer }
                        .buttonStyle(.borderless).font(Signal.sans(12))
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surfaceRaised))
                Text("Edit says what a screen is. Setup says which port it goes out on.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            } else {
                EmptyNote(text: "Pick a screen on the canvas or in the sidebar.")
            }
        }
    }

    private func bind<T>(_ i: Int, _ kp: WritableKeyPath<ScreenConfig, T>) -> Binding<T> {
        Binding(get: { store.show.screens.indices.contains(i) ? store.show.screens[i][keyPath: kp] : ScreenConfig(name: "")[keyPath: kp] },
                set: { v in store.editShow { s in if s.screens.indices.contains(i) { s.screens[i][keyPath: kp] = v } }; OutputWindows.shared.sync() })
    }
}
