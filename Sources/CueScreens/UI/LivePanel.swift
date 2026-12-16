import SwiftUI

// MARK: - Tools

struct TimersTool: View {
    var store = Store.shared
    var live = Live.shared
    var body: some View {
        VStack(spacing: 8) {
            // Clock
            HStack {
                Text("Clock").font(Brand.font(12, .semibold)).foregroundStyle(Brand.dim)
                Spacer()
                Text(StageItemView.clock("h:mm:ss").string(from: live.now)).font(Brand.font(20, .bold).monospacedDigit())
            }
            .padding(10).background(RoundedRectangle(cornerRadius: 6).fill(Brand.raised))
            ForEach(store.show.timers) { t in
                let v = live.timerValue(t.id)
                let running = live.timers[t.id]?.running ?? false
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(t.name).font(Brand.font(12, .semibold)).foregroundStyle(Brand.dim)
                        Spacer()
                        Text(Live.format(seconds: v)).font(Brand.font(22, .bold).monospacedDigit())
                            .foregroundStyle(v < 0 ? Color.red : Brand.grey)
                    }
                    HStack(spacing: 6) {
                        PillButton(title: running ? "Stop" : "Start", active: running) {
                            live.perform(running ? .stopTimer(t.id) : .startTimer(t.id))
                        }
                        .help(running ? "Stop this timer" : "Start this timer")
                        PillButton(title: "Reset") { live.perform(.resetTimer(t.id)) }
                            .help("Put this timer back to its starting time")
                        Spacer()
                        Text(t.kind == .elapsed ? "Elapsed" : (t.kind == .countdown ? "Countdown" : "To time"))
                            .font(Brand.font(10)).foregroundStyle(Brand.dim)
                    }
                }
                .padding(10).background(RoundedRectangle(cornerRadius: 6).fill(Brand.raised))
                .slideCommand(SlideCommand(title: "Start \(t.name)", actions: [.startTimer(t.id)]))
            }
            if !store.show.timers.isEmpty { dragHint }
        }
    }
}

/// The line under a panel saying its items go onto slides.
var dragHint: some View {
    Text("Drag any of these onto a slide to fire it when the slide goes live.")
        .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).frame(maxWidth: .infinity, alignment: .leading)
}

struct MessagesTool: View {
    var store = Store.shared
    var live = Live.shared
    @State private var values: [UUID: [String: String]] = [:]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(store.show.messages) { m in
                let showing = live.message?.id == m.id
                VStack(alignment: .leading, spacing: 6) {
                    Text(m.name).font(Brand.font(12, .semibold))
                    ForEach(m.tokens, id: \.self) { tok in
                        TextField(tok, text: Binding(get: { values[m.id]?[tok] ?? m.start(tok) },
                                                     set: { values[m.id, default: [:]][tok] = $0 }))
                            .textFieldStyle(.roundedBorder)
                    }
                    Text(m.render(values[m.id] ?? [:])).font(Brand.font(11)).foregroundStyle(Brand.dim)
                    HStack {
                        PillButton(title: showing ? "Update" : "Show", active: showing) {
                            live.perform(.showMessage(m.id, values[m.id] ?? [:]))
                        }
                        .help(showing ? "Update the message on the screens with the text above" : "Show this message on the screens with the text above")
                        if showing { PillButton(title: "Hide") { live.perform(.hideMessage) }.help("Take this message off the screens") }
                    }
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Brand.raised))
                .slideCommand(SlideCommand(title: "Show \(m.name)", actions: [.showMessage(m.id, values[m.id] ?? [:])]))
            }
            if !store.show.messages.isEmpty { dragHint }
        }
    }
}

struct PropsTool: View {
    var store = Store.shared
    var live = Live.shared
    @State private var collection: UUID?
    var body: some View {
        let current = store.show.propCollections.first { $0.id == collection }
        CollectionBar(noun: "overlays", path: \.propCollections, selected: $collection).padding(.bottom, 6)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
            ForEach(Array(CollectionBar.visible(store.show.props, in: current).enumerated()), id: \.element.id) { i, p in
                let on = live.props.contains(p.id)
                Button { live.perform(.toggleProp(p.id)) } label: {
                    VStack(spacing: 4) {
                        CanvasFit(background: .black) {
                            ZStack(alignment: .topLeading) {
                                ForEach(p.elements) { ElementView(element: $0, theme: store.defaultTheme, useThemeBox: false) }
                            }
                            .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
                        }
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .overlay(alignment: .topLeading) { if current != nil { CollectionNumber(n: i + 1).padding(4) } }
                        Text(p.name).font(Brand.font(11, .semibold))
                    }
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(on ? Brand.refresh.opacity(0.25) : Brand.raised))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? Brand.refresh : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .help(on ? "Showing now. Click to take this overlay off the screens" : "Show this overlay on the screens")
                .contextMenu { CollectionMembership(path: \.propCollections, itemID: p.id) }
                .slideCommand(SlideCommand(title: p.name, actions: [.toggleProp(p.id)]))
            }
        }
        if !store.show.props.isEmpty { dragHint.padding(.top, 6) }
    }
}

/// The Macros tab, for running a service: the look across the top, the macros as tiles that
/// say what they do, and a clear bar. Making and changing macros and looks happens in Settings.
struct MacrosTool: View {
    var store = Store.shared
    var live = Live.shared
    @State private var collection: UUID?
    @State private var width: CGFloat = 320          // the grids follow the inspector width
    /// Show mode's operator panel pins the clear commands itself and edits a macro in place.
    var showClear = true
    var quickEdit = false
    @State private var editingMacro: UUID?
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            lookSection.padding(.top, 4).padding(.bottom, 16)
            Hairline()
            macroSection.padding(.vertical, 16)
            if showClear { Hairline(); clearSection.padding(.top, 16) }
        }
        .sheet(item: Binding(get: { editingMacro.map(IDBox.init) }, set: { editingMacro = $0?.id })) { box in MacroEditorSheet(macroID: box.id) }
        .background(GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { _, w in width = w } })
    }

    private func settings(_ page: SettingsView.Page, macro: UUID? = nil) {
        if quickEdit, page == .macros, let macro { editingMacro = macro; return }
        if let macro { UserDefaults.standard.set(macro.uuidString, forKey: "macroToEdit") }
        UserDefaults.standard.set(page.rawValue, forKey: "settingsPage")
        openSettings()
    }

    private func header(_ title: String, help: String, add: (() -> Void)? = nil, addHelp: String = "", edit: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Caps(title).help(help)
            Spacer()
            if let add {
                Button(action: add) { Image(systemName: "plus").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(Signal.inkMuted).help(addHelp)
            }
            Button(action: edit) { Image(systemName: "slider.horizontal.3").font(.system(size: 11, weight: .semibold)) }
                .buttonStyle(.plain).foregroundStyle(Signal.inkMuted).help(title == "Look" ? "Edit looks in the Looks, Themes and Stage window" : "Edit \(title.lowercased()) in Settings")
        }
    }

    // MARK: Look

    private var lookSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            header("Look", help: "A look decides what every screen shows at once. Switch looks between parts of the service.") { openWindow(id: "design") }
            HStack(spacing: 0) {
                ForEach(Array(store.show.looks.enumerated()), id: \.element.id) { i, l in
                    let on = store.show.lookID == l.id
                    Button { live.perform(.setLook(l.id)) } label: {
                        Text(l.name).font(Signal.sans(11, .bold)).textCase(.uppercase).lineLimit(1).minimumScaleFactor(0.8)
                            .foregroundStyle(on ? Signal.onAction : Signal.ink)
                            .frame(maxWidth: .infinity).frame(height: 30)
                            .background(on ? Signal.action : .clear)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(on ? "The \(l.name) look is on now" : "Switch every screen to the \(l.name) look")
                    .slideCommand(SlideCommand(title: "Look \(l.name)", actions: [.setLook(l.id)]))
                    if i < store.show.looks.count - 1 { Rectangle().fill(Signal.lineStrong).frame(width: 1, height: 30) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Signal.rSM))
            .overlay(RoundedRectangle(cornerRadius: Signal.rSM).stroke(Signal.lineStrong))
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                ForEach(lookSummary, id: \.0) { name, what in
                    GridRow {
                        Text(name).font(Signal.sans(11, .semibold)).foregroundStyle(Signal.inkMuted).lineLimit(1)
                        Text(what).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private var lookSummary: [(String, String)] {
        let look = store.currentLook
        return store.show.screens.filter { $0.role == .audience && $0.enabled }.map { s in
            let sl = look.look(for: s.id)
            let what: String
            if let t = store.theme(sl.themeID), sl.layers.contains(.slide), sl.layers.count <= 3 { what = t.name.lowercased() }
            else if let t = store.theme(sl.themeID) { what = "everything, " + t.name.lowercased() }
            else if sl.layers.count == Layer.allCases.count { what = "everything" }
            else if sl.layers.isEmpty { what = "black" }
            else { what = Layer.allCases.filter { sl.layers.contains($0) }.map { $0.title.lowercased() }.joined(separator: ", ") }
            return (s.name, what.prefix(1).uppercased() + what.dropFirst())
        }
    }

    // MARK: Macros

    private var macroSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            header("Macros", help: "A macro runs several commands with one click.", add: newMacro, addHelp: "New macro") { settings(.macros) }
            let current = store.show.macroCollections.first { $0.id == collection }
            if !store.show.macroCollections.isEmpty { collectionChips }
            let list = CollectionBar.visible(store.show.macros, in: current)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: width < 260 ? 1 : (width >= 470 ? 3 : 2)), spacing: 8) {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, m in
                    MacroTile(macro: m, number: current != nil ? i + 1 : nil, last: live.lastMacroID == m.id,
                              edit: { settings(.macros, macro: m.id) }, collectionPath: \.macroCollections)
                }
                if list.isEmpty { Button(action: newMacro) {
                    HStack(spacing: 6) {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                        Text("New macro").font(Signal.sans(12, .semibold))
                    }
                    .foregroundStyle(Signal.inkMuted)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(Signal.line, style: StrokeStyle(lineWidth: 1, dash: [4])))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain) }
            }
        }
    }

    private var collectionChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("All", on: collection == nil) { collection = nil }
                ForEach(Array(store.show.macroCollections.enumerated()), id: \.element.id) { i, c in
                    chip("\(i + 1) \(c.name)", on: collection == c.id) { collection = c.id }
                }
            }
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Signal.sans(11, .semibold)).lineLimit(1)
                .foregroundStyle(on ? Signal.accent : Signal.inkMuted)
                .padding(.horizontal, 10).frame(height: 22)
                .background(Capsule().fill(on ? Signal.accentSoft : Signal.surfaceRaised))
        }
        .buttonStyle(.plain)
        .help(title == "All" ? "Show every macro" : "Show only the macros in this collection")
    }

    private func newMacro() {
        let m = Macro(name: "New Macro")
        store.editShow { s in
            s.macros.append(m)
            if let c = collection, let i = s.macroCollections.firstIndex(where: { $0.id == c }) { s.macroCollections[i].items.append(m.id) }
        }
        settings(.macros, macro: m.id)
    }

    // MARK: Clear

    private var clearSection: some View { ClearPanel() }
}

/// The clear commands. Full: a heading, Clear all across the top, the layers in a grid.
/// Compact (pinned at the top of Show mode's operator panel): Clear all as a tall button beside
/// the layers. Each layer shows a red dot while it has something on it.
struct ClearPanel: View {
    var compact = false
    var live = Live.shared
    @State private var width: CGFloat = 320

    var body: some View {
        Group {
            if compact {
                HStack(alignment: .top, spacing: 6) {
                    clearAll(height: layerRows * 30 + (layerRows - 1) * 6).frame(width: max(84, width * 0.28))
                    layers
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Caps("Clear").help("Clear a layer on every screen. A dot means that layer is showing now.")
                    clearAll(height: 34)
                    layers
                }
            }
        }
        .background(GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { _, w in width = w } })
    }

    private var columns: Int { compact ? (width < 330 ? 2 : 3) : (width < 330 ? 2 : 3) }
    private var layerRows: CGFloat { CGFloat((7 + columns - 1) / columns) }

    private var layers: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
            clearButton("Slide", "text.alignleft", .clear(.slide), on: live.slide != nil)
            clearButton("Media", "film", .clear(.media), on: live.media != nil)
            clearButton("Announce", "megaphone", .clear(.announcements), on: live.announcement != nil)
            clearButton("Overlays", "square.on.square", .clear(.props), on: !live.props.isEmpty)
            clearButton("Messages", "text.bubble", .clear(.messages), on: live.message != nil)
            clearButton("To logo", "seal", .clearToLogo, on: live.logo)
            clearButton("Audio", "speaker.wave.2", .stopAudio, on: AudioDeck.shared.playing != nil)   // fades the music out
        }
    }

    private func clearAll(height: CGFloat) -> some View {
        Button { live.perform(.clearAll) } label: {
            Group {
                if compact {
                    VStack(spacing: 4) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 16))
                        Text("Clear all").font(Signal.sans(11, .bold)).textCase(.uppercase)
                    }
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 13))
                        Text("Clear all").font(Signal.sans(12, .bold)).textCase(.uppercase)
                    }
                }
            }
            .foregroundStyle(anythingLive ? Signal.ink : Signal.inkMuted)
            .frame(maxWidth: .infinity).frame(height: height)
            .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(anythingLive ? Signal.program.opacity(0.16) : Signal.surfaceRaised))
            .overlay(RoundedRectangle(cornerRadius: Signal.rSM).stroke(anythingLive ? Signal.program.opacity(0.7) : Signal.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Clear every layer on every screen")
        .slideCommand(SlideCommand(title: "Clear all", actions: [.clearAll]))
    }

    private var anythingLive: Bool {
        live.slide != nil || live.media != nil || live.announcement != nil || !live.props.isEmpty || live.message != nil
    }

    private func clearButton(_ title: String, _ icon: String, _ action: Action, on: Bool) -> some View {
        Button { live.perform(action) } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 10)).foregroundStyle(Signal.inkMuted).frame(width: 14)
                Text(title).font(Signal.sans(11, .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                Circle().fill(on ? Signal.program : .clear).frame(width: 6, height: 6)
            }
            .foregroundStyle(on ? Signal.ink : Signal.inkMuted)
            .padding(.horizontal, 8).frame(maxWidth: .infinity).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceRaised.opacity(on ? 1 : 0.5)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(on ? "Showing now. Click to clear it." : "Nothing showing on this layer")
        .slideCommand(SlideCommand(title: action.title, actions: [action]))
    }
}

/// Show mode's operator panel is macros only. The clear commands pinned at the top, one line
/// saying which moment is up and any running timer, then each macro collection as a group of big
/// buttons (Before service, During service, After service), with a collection called "More" (and
/// any macro in no collection) in a menu at the foot. Looks, themes, timers, stage and MIDI live
/// inside the macros, set up in Edit mode or by the assistant.
struct OperatorPanel: View {
    var ui = UIState.shared
    var store = Store.shared
    var live = Live.shared
    @State private var width: CGFloat = 320
    /// Grid of big buttons or a slim list, remembered.
    @AppStorage("operatorMacroList") private var listView = false
    @AppStorage("operatorFolded") private var foldedRaw = ""
    @State private var query = ""

    struct Section { var name: String; var macros: [Macro] }

    /// The macros in the order the operator sees them: each collection, then "More" (and any macro in
    /// no collection) last. The number keys follow this order.
    static func sections(_ s: ShowConfig) -> [Section] {
        if s.macroCollections.isEmpty { return s.macros.isEmpty ? [] : [Section(name: "Macros", macros: s.macros)] }
        let find = { (id: UUID) in s.macros.first { $0.id == id } }
        var out = s.macroCollections.filter { $0.name.lowercased() != "more" }
            .map { Section(name: $0.name, macros: $0.items.compactMap(find)) }.filter { !$0.macros.isEmpty }
        let moreIDs = s.macroCollections.filter { $0.name.lowercased() == "more" }.flatMap(\.items)
        let grouped = Set(s.macroCollections.flatMap(\.items))
        let more = moreIDs.compactMap(find) + s.macros.filter { !grouped.contains($0.id) }
        var seen = Set<UUID>()
        out = out.map { Section(name: $0.name, macros: $0.macros.filter { seen.insert($0.id).inserted }) }
        let rest = more.filter { seen.insert($0.id).inserted }
        if !rest.isEmpty { out.append(Section(name: "More", macros: rest)) }
        return out
    }

    /// Macro for number key n (1...9, then 0 for 10).
    static func macroForKey(_ n: Int, in s: ShowConfig) -> Macro? {
        let all = sections(s).flatMap(\.macros)
        return n >= 1 && n <= all.count && n <= 10 ? all[n - 1] : nil
    }

    private var folded: Set<String> { Set(foldedRaw.split(separator: "\n").map(String.init)) }
    private func toggleFold(_ name: String) {
        var f = folded
        if f.contains(name) { f.remove(name) } else { f.insert(name) }
        foldedRaw = f.sorted().joined(separator: "\n")
    }

    var body: some View {
        let sections = Self.sections(store.show)
        let numbers = Dictionary(sections.flatMap(\.macros).prefix(10).enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { a, _ in a })
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = q.isEmpty ? sections : sections.map { Section(name: $0.name, macros: $0.macros.filter { $0.name.lowercased().contains(q) }) }.filter { !$0.macros.isEmpty }
        VStack(spacing: 0) {
            // Clearing lives in the top bar now (each layer glows red while it's up), so the macros start here.
            toolbar.padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: listView ? 10 : 14) {
                    if store.show.macros.isEmpty {
                        Text("No macros yet. Switch to Edit mode, or ask Claude to build them.")
                            .font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle).padding(.top, 8)
                    } else if shown.isEmpty {
                        Text("No macro matches “\(query)”.").font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle).padding(.top, 8)
                    }
                    ForEach(shown, id: \.name) { g in
                        let isFolded = q.isEmpty && folded.contains(g.name)
                        VStack(alignment: .leading, spacing: 6) {
                            Button { toggleFold(g.name) } label: {
                                HStack(spacing: 6) {
                                    Caps(g.name)
                                    Spacer(minLength: 4)
                                    if isFolded { Text("\(g.macros.count)").font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle) }
                                    Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                                        .font(.system(size: 9, weight: .bold)).foregroundStyle(Signal.inkSubtle)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help(isFolded ? "Show these macros" : "Fold this group away")
                            if !isFolded {
                                if listView {
                                    VStack(spacing: 2) { ForEach(g.macros) { MacroRow(macro: $0, number: numbers[$0.id]) } }
                                } else {
                                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: width < 250 ? 1 : 2), spacing: 6) {
                                        ForEach(g.macros) { MacroButton(macro: $0, number: numbers[$0.id]) }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 16)
                .background(GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { _, w in width = w } })
            }
            .scrollIndicators(.visible)
            .frame(maxHeight: .infinity)
            .disabled(ui.gate(.macros) == .locked)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(Signal.inkSubtle)
                TextField("Find macro", text: $query).textFieldStyle(.plain).font(Signal.sans(12))
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 10)) }
                        .buttonStyle(.plain).foregroundStyle(Signal.inkSubtle).help("Clear the search")
                }
            }
            .padding(.horizontal, 8).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceRaised.opacity(0.6)))
            Picker("", selection: $listView) {
                Image(systemName: "square.grid.2x2").tag(false).help("Big buttons")
                Image(systemName: "list.bullet").tag(true).help("List")
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 72)
        }
    }

}

/// The number key that fires a macro in Show mode (0 stands for 10).
struct KeyBadge: View {
    var n: Int
    var lit = false
    var body: some View {
        Text(n == 10 ? "0" : "\(n)").font(Signal.mono(10, .semibold))
            .foregroundStyle(lit ? Signal.onAction.opacity(0.8) : Signal.inkSubtle)
            .padding(.horizontal, 5).frame(height: 16)
            .background(RoundedRectangle(cornerRadius: 3).fill(lit ? Color.white.opacity(0.15) : Signal.surfaceRaised))
            .help("Press \(n == 10 ? "0" : "\(n)") in Show mode to run it")
    }
}

/// One macro as a slim row for the list view: icon, name, what it does, its key.
struct MacroRow: View {
    var macro: Macro
    var number: Int?
    var live = Live.shared
    @State private var hovering = false

    var body: some View {
        let lit = macro.moment && live.momentID == macro.id
        Button { live.perform(.macro(macro.id)) } label: {
            HStack(spacing: 9) {
                Image(systemName: macro.icon ?? "bolt.fill").font(.system(size: 12))
                    .foregroundStyle(lit ? Signal.onAction : macro.color.color).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(macro.name).font(Signal.sans(12, .semibold)).lineLimit(1).foregroundStyle(lit ? Signal.onAction : Signal.ink)
                    Text(MacroTile.summary(macro)).font(Signal.sans(10)).lineLimit(1)
                        .foregroundStyle(lit ? Signal.onAction.opacity(0.75) : Signal.inkSubtle)
                }
                Spacer(minLength: 4)
                if let number { KeyBadge(n: number, lit: lit) }
            }
            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 36)
            .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(lit ? Signal.action : (hovering ? Signal.surfaceRaised : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .hoverSteps(macro.name, by: macro.stepsBy) { macro.actions }   // a picture of what it does, after a short hover
        .slideCommand(SlideCommand(title: macro.name, actions: [.macro(macro.id)]))
    }
}

/// One macro as a big button for Show mode: its icon in its colour and its name. A moment
/// that's up stays lit.
struct MacroButton: View {
    var macro: Macro
    var number: Int? = nil
    var live = Live.shared
    @State private var hovering = false

    var body: some View {
        let lit = macro.moment && live.momentID == macro.id
        Button { live.perform(.macro(macro.id)) } label: {
            HStack(spacing: 8) {
                Image(systemName: macro.icon ?? "bolt.fill").font(.system(size: 14))
                    .foregroundStyle(lit ? Signal.onAction : macro.color.color).frame(width: 20)
                Text(macro.name).font(Signal.sans(13, .semibold)).lineLimit(2).multilineTextAlignment(.leading)
                    .foregroundStyle(lit ? Signal.onAction : Signal.ink)
                Spacer(minLength: 0)
                if let number { KeyBadge(n: number, lit: lit) }
            }
            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 46)
            .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(lit ? Signal.action : (hovering ? Signal.surfaceRaised : Signal.surfaceRaised.opacity(0.6))))
            .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(lit ? .clear : Signal.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .hoverSteps(macro.name, by: macro.stepsBy) { macro.actions }   // a picture of what it does, after a short hover
        .slideCommand(SlideCommand(title: macro.name, actions: [.macro(macro.id)]))
    }
}

/// One macro as a tile: its color, its name, and in words what it does.
struct MacroTile: View {
    var macro: Macro
    var number: Int?
    var last: Bool
    var edit: () -> Void
    var collectionPath: WritableKeyPath<ShowConfig, [ItemCollection]>
    var store = Store.shared
    @State private var hovering = false

    static func summary(_ m: Macro) -> String {
        m.actions.isEmpty ? "Does nothing yet" : m.actions.map(\.named).joined(separator: " · ")
    }

    var body: some View {
        Button { Live.shared.perform(.macro(macro.id)) } label: {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(macro.color.color).frame(width: 3)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if let number { CollectionNumber(n: number) }
                        Text(macro.name).font(Signal.sans(12, .semibold)).foregroundStyle(Signal.ink).lineLimit(1)
                    }
                    Text(Self.summary(macro)).font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle)
                        .lineLimit(2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8).padding(.leading, 8).padding(.trailing, 22)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(macro.color.color.opacity(hovering ? 0.22 : 0.13)))
            .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(last ? Signal.accent : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button(action: edit) { Image(systemName: "pencil").font(.system(size: 10, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(Signal.inkMuted).padding(6).help("Edit this macro")
            }
        }
        .onHover { hovering = $0 }
        .help(last ? "Ran last. " + Self.summary(macro) : Self.summary(macro))
        .contextMenu {
            Button("Run") { Live.shared.perform(.macro(macro.id)) }
            Button("Edit…", action: edit)
            CollectionMembership(path: collectionPath, itemID: macro.id)
            Button("Duplicate") {
                var c = macro; c.id = UUID(); c.name = macro.name + " copy"
                store.editShow { $0.macros.append(c) }
            }
            Divider()
            Button("Delete", role: .destructive) {
                store.editShow { s in
                    s.macros.removeAll { $0.id == macro.id }
                    for i in s.macroCollections.indices { s.macroCollections[i].items.removeAll { $0 == macro.id } }
                }
            }
        }
        .slideCommand(SlideCommand(title: macro.name, actions: [.macro(macro.id)]))
    }
}

struct IDBox: Identifiable { var id: UUID }

/// In words, what each screen shows in a look.
struct ModeSummary: View {
    var look: Look
    var store = Store.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(store.show.screens.filter { $0.role == .audience && $0.enabled }) { screen in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(screen.name).font(Signal.sans(11, .semibold)).frame(width: 96, alignment: .leading).lineLimit(1)
                    Text(Self.describe(look.look(for: screen.id))).font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).stroke(Brand.line))
    }

    @MainActor static func describe(_ sl: ScreenLook) -> String {
        var parts: [String]
        if sl.layers.count == Layer.allCases.count { parts = ["Everything"] }
        else if sl.layers.isEmpty { parts = ["Nothing (black)"] }
        else { parts = Layer.allCases.filter { sl.layers.contains($0) }.map(\.title) }
        if let t = Store.shared.theme(sl.themeID) { parts.append("words as \(t.name)") }
        return parts.joined(separator: ", ")
    }
}

/// Edit one macro: its name, color and commands. Commands drag in from the
/// panels the same way they drag onto slides.
struct MacroEditorSheet: View {
    var macroID: UUID
    var store = Store.shared
    @Environment(\.dismiss) private var dismiss
    @State private var targeted = false

    private var binding: Binding<Macro>? {
        guard let i = store.show.macros.firstIndex(where: { $0.id == macroID }) else { return nil }
        return Binding(get: { store.show.macros.indices.contains(i) ? store.show.macros[i] : Macro(name: "") },
                       set: { v in store.editShow { if $0.macros.indices.contains(i) { $0.macros[i] = v } } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let m = binding {
                HStack {
                    TextField("Name", text: m.name).textFieldStyle(.roundedBorder).font(Signal.sans(15, .semibold)).frame(maxWidth: 320)
                    ColorPicker("Color", selection: Binding(get: { m.wrappedValue.color.color }, set: { m.wrappedValue.color = RGBA($0) }))
                    Spacer()
                    Button("Run it now") { Live.shared.perform(.macro(macroID)) }
                }
                Text("It runs these in order. Add one with Add action, or drag a timer, overlay, message, look or command here from the panel.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                ScrollView {
                    ActionListEditor(actions: m.actions).padding(.vertical, 4)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(targeted ? Signal.accent.opacity(0.12) : .clear))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(targeted ? Signal.accent : Brand.line, style: StrokeStyle(lineWidth: 1, dash: targeted ? [] : [4])))
                .dropDestination(for: SlideCommand.self) { items, _ in
                    for item in items {
                        for a in item.actions where !m.wrappedValue.actions.contains(a) { m.wrappedValue.actions.append(a) }
                        if let media = item.media { m.wrappedValue.actions.append(.playMedia(media)) }
                    }
                    return !items.isEmpty
                } isTargeted: { targeted = $0 }
            } else {
                Text("That macro was deleted.")
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 640, height: 520)
    }
}

/// Looks, explained where they're edited.
struct ModesEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Looks").font(Signal.sans(18, .bold))
            Text("A look is one switch for every screen at once. For each screen it says which layers show and, if you like, a theme that redraws the words (a lower third on the stream). Typical: Pre-service shows announcements and walk-in media; Service shows everything in the room and only the words on the stream; Lyrics only hides the media.")
                .font(Signal.sans(12)).foregroundStyle(Signal.inkMuted).fixedSize(horizontal: false, vertical: true)
            Text("Layers, bottom to top: Media (backgrounds, video, cameras), Slide (the words), Announcements, Overlays (logos, bugs), Messages (nursery calls and the like).")
                .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
            LooksSettings()
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20).frame(width: 940, height: 600)
    }
}

struct StageTool: View {
    var store = Store.shared
    var live = Live.shared
    @State private var text = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Stage message").font(Brand.font(12, .semibold))
            TextField("Message to the stage", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(2...4)
                .onSubmit { live.perform(.stageMessage(text)) }
            HStack {
                PillButton(title: "Send", active: live.stageMessage != nil) { live.perform(.stageMessage(text)) }
                    .help("Show this message on the stage screens")
                PillButton(title: "Hide") { live.perform(.hideStageMessage) }
                    .help("Take the message off the stage screens")
            }
            ForEach(["Wrap it up", "Two minutes", "Go to chorus", "Stretch", "Watch me"], id: \.self) { q in
                Button(q) { text = q; live.perform(.stageMessage(q)) }.buttonStyle(.link).font(Brand.font(12))
                    .help("Send “\(q)” to the stage screens")
                    .slideCommand(SlideCommand(title: "Stage: \(q)", actions: [.stageMessage(q)]))
            }
            if !text.isEmpty {
                Text("Drag \"\(text)\" onto a slide").font(Signal.sans(11)).foregroundStyle(Signal.accent)
                    .slideCommand(SlideCommand(title: "Stage: \(text)", actions: [.stageMessage(text)]))
            }
        }
    }
}
