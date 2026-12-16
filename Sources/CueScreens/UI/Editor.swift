import SwiftUI

/// The slide each presentation's editor was last on, for coming back to it. Kept while the app runs.
@MainActor enum EditorMemory { static var slide: [UUID: UUID] = [:] }

struct EditorView: View {
    var presentationID: UUID
    @Bindable var ui = UIState.shared
    var store = Store.shared
    @State private var groupID: UUID?
    @State private var slideID: UUID?
    @State private var asText = false
    @State private var draftText = ""
    @State private var linesPerSlide = 0
    @State private var editingMedia: MediaTarget?
    // The canvas
    @State private var selection: Set<UUID> = []
    @State private var previewStart: Date?
    @State private var snapping = true
    @State private var guides = false
    // Undo: whole-presentation snapshots, a burst of changes (a drag, typing) is one step.
    @State private var undoStack: [Presentation] = []
    @State private var redoStack: [Presentation] = []
    @State private var lastChange = Date.distantPast
    @State private var restoring = false
    /// Bumped to scroll the Build card into view (a build badge was clicked).
    @State private var buildScroll = 0
    /// The header's Build for the whole presentation is open.
    @State private var wholeBuildOpen = false
    /// The full editor (arrangement builder, object inspector, slide settings) instead of the simple one.
    @AppStorage("editorFull") private var full = false
    @State private var notesOpen = false

    /// Which media the editor sheet is changing.
    enum MediaTarget: Identifiable, Hashable {
        case slideBackground
        case element(UUID)
        var id: String { switch self { case .slideBackground: "bg"; case .element(let e): e.uuidString } }
    }

    private var p: Binding<Presentation> { store.binding(presentationID) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Brand.line)
            if asText {
                textMode
            } else if !full {
                simpleBody
            } else {
                ArrangementBuilder(presentation: p)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                Divider().overlay(Brand.line)
                HSplitView {
                    groupList.frame(minWidth: 220, idealWidth: 250, maxWidth: 320)
                    slideDetail.frame(minWidth: 380)
                }
            }
        }
        .sheet(item: $editingMedia) { target in
            if let s = slideBinding, let m = mediaBinding(target, in: s) {
                MediaEditorSheet(media: m, placedSize: placedSize(target, in: s.wrappedValue))
            }
        }
        .onAppear {
            // Open on the slide the operator was on: the one picked in the slide grid, else the one last
            // edited here, else the first.
            let groups = p.wrappedValue.groups
            let wanted = [ui.selectedSlideID, EditorMemory.slide[presentationID]].compactMap { $0 }
                .first { id in groups.contains { $0.slides.contains { $0.id == id } } }
            if let wanted, let g = groups.first(where: { $0.slides.contains { $0.id == wanted } }) {
                groupID = g.id; slideID = wanted
            } else {
                groupID = groups.first?.id
                slideID = groups.first?.slides.first?.id
            }
        }
        .onChange(of: slideID) { _, id in if let id { EditorMemory.slide[presentationID] = id } }
        .onChange(of: store.presentation(presentationID)) { old, _ in record(old) }
        .onChange(of: slideID) { _, _ in selection = soleBuiltBox(); previewStart = nil }
        // Edit > Undo, Redo and Select All reach the editor while it is open.
        .onAppear {
            let hooks = EditorHooks.shared
            hooks.undo = undo
            hooks.redo = redo
            hooks.selectAll = { selection = Set(slideBinding?.wrappedValue.elements.map(\.id) ?? []) }
        }
        .onDisappear { EditorHooks.shared.clear() }
    }

    // MARK: Undo

    private func record(_ old: Presentation?) {
        if restoring { restoring = false; return }   // the change an undo or redo made
        guard let old else { return }
        // A burst of changes (a drag, a run of typing) is one step.
        if Date().timeIntervalSince(lastChange) > 0.8 {
            undoStack.append(old)
            if undoStack.count > 200 { undoStack.removeFirst() }
            redoStack = []
        }
        lastChange = Date()
    }

    private func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(p.wrappedValue)
        restoring = prev != p.wrappedValue
        p.wrappedValue = prev
        lastChange = .distantPast
        keepSelectionValid()
    }

    private func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(p.wrappedValue)
        restoring = next != p.wrappedValue
        p.wrappedValue = next
        lastChange = .distantPast
        keepSelectionValid()
    }

    private func keepSelectionValid() {
        let all = p.wrappedValue.groups.flatMap(\.slides)
        if !all.contains(where: { $0.id == slideID }) { groupID = p.wrappedValue.groups.first?.id; slideID = all.first?.id }
        let ids = Set(all.first { $0.id == slideID }?.elements.map(\.id) ?? [])
        selection = selection.intersection(ids)
    }

    /// The whole presentation's build, for the slide Build card.
    private var wholeBuild: WholeBuild {
        let pres = p.wrappedValue
        let followsTheme = pres.build == nil || pres.build == .theme
        return WholeBuild(name: pres.kind.title.lowercased(), build: store.theme(for: pres).text.animation,
                          fromTheme: followsTheme ? store.baseTheme(for: pres).name : nil,
                          edit: { wholeBuildOpen = true },
                          useEverywhere: { a in
                              p.wrappedValue.build = a.map { .own($0) } ?? .off
                              PresentationBuildButton.everySlideFollows(p)
                              previewStart = Date()
                          })
    }

    /// The text box the Build button opens: the selected one, else the first that builds, else the first.
    private func buildTarget(_ s: Slide) -> UUID? {
        let texts = s.elements.filter { $0.kind == .text }
        if let sel = texts.first(where: { selection.contains($0.id) }) { return sel.id }
        let theme = store.theme(for: p.wrappedValue).text
        return (texts.first { $0.textStyle(theme).animation != nil } ?? texts.first)?.id
    }

    private func buildButtonLabel(_ s: Slide) -> String? {
        guard let id = buildTarget(s), let e = s.elements.first(where: { $0.id == id }) else { return nil }
        guard let a = e.textStyle(store.theme(for: p.wrappedValue).text).animation else { return "Build: none" }
        return "Build: \(a.short)"
    }

    /// On a slide with one built text box, that box starts picked, so its Build card is in view.
    private func soleBuiltBox() -> Set<UUID> {
        guard let s = slideBinding?.wrappedValue else { return [] }
        let theme = store.theme(for: p.wrappedValue).text
        let built = s.elements.filter { $0.kind == .text && $0.textStyle(theme).animation != nil }
        return built.count == 1 ? [built[0].id] : []
    }

    private func hasBuild(_ s: Slide) -> Bool {
        let theme = store.theme(for: p.wrappedValue)
        return s.elements.contains { $0.kind == .text && $0.textStyle(theme.text).animation != nil }
    }

    // MARK: Header

    private var header: some View {
        // One row when there is room; on a laptop, the settings fold under the name rather than cut off.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { headerIdentity; middle; Spacer(); headerEnd }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) { headerIdentity; Spacer(); headerEnd }
                HStack(spacing: 10) { middle; Spacer() }
            }
        }
        .font(Brand.font(12))
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    @ViewBuilder private var headerIdentity: some View {
        TextField("Name", text: p.name).textFieldStyle(.plain).font(Brand.font(18, .bold)).frame(minWidth: 180, maxWidth: 280)
        if !full && !asText { summaryMenu } else { headerPickers }
    }

    /// Type, theme and arrangement in one quiet menu, shown as a one-line summary.
    private var summaryMenu: some View {
        let pr = p.wrappedValue
        let arr = pr.arrangements.first { $0.id == pr.arrangementID }?.name
        let parts: [String] = [pr.kind.title, store.baseTheme(for: pr).name] + (pr.arrangements.isEmpty ? [] : [arr ?? "As written"])
        return Menu {
            Picker("Type", selection: Binding(get: { pr.kind }, set: { k in
                p.wrappedValue.kind = k
                if k == .announcement { p.wrappedValue.loops = true }
            })) {
                ForEach(PresentationKind.allCases, id: \.self) { Label($0.title, systemImage: $0.icon).tag($0) }
            }
            Picker("Theme", selection: Binding(get: { pr.themeID }, set: { p.wrappedValue.themeID = $0 })) {
                Text("\(pr.kind.plural) theme (\(store.typeTheme(pr.kind)?.name ?? store.defaultTheme.name))").tag(UUID?.none)
                Divider()
                ForEach(store.show.themes) { Text($0.name).tag(Optional($0.id)) }
            }
            if !pr.arrangements.isEmpty {
                Picker("Arrangement", selection: p.arrangementID) {
                    Text("Groups as written").tag(UUID?.none)
                    ForEach(pr.arrangements) { Text($0.name).tag(Optional($0.id)) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(parts.joined(separator: " · ")).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .font(Signal.sans(11, .medium)).foregroundStyle(Signal.inkMuted)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Type, theme and arrangement")
    }

    @ViewBuilder private var headerPickers: some View {
        Picker("", selection: Binding(get: { p.wrappedValue.kind }, set: { k in
            p.wrappedValue.kind = k
            if k == .announcement { p.wrappedValue.loops = true }
        })) {
            ForEach(PresentationKind.allCases, id: \.self) { Label($0.title, systemImage: $0.icon).tag($0) }
        }.labelsHidden().frame(width: 150)
            .help("The type: announcements play on the Announcements layer, everything else on the Slide layer")
        ThemePicker(presentation: p.wrappedValue) { p.wrappedValue.themeID = $0 }.frame(width: 220)
    }

    @ViewBuilder private var headerSettings: some View {
        // The header asks only what this type uses.
        if p.wrappedValue.kind == .announcement || p.wrappedValue.loops {
            Toggle("Loop", isOn: p.loops).toggleStyle(.checkbox).fixedSize()
                .help("Go back to the first slide after the last one")
        }
        if p.wrappedValue.kind == .announcement { AdvanceMenu(presentation: p) }
        PresentationBuildButton(presentation: p, open: $wholeBuildOpen, preview: { previewStart = Date() }).fixedSize()
        PresentationTransitionsButton(presentation: p).fixedSize()
    }

    /// The simple editor puts adding things here; the full one its build, transitions and loop settings.
    @ViewBuilder private var middle: some View {
        if full || asText { headerSettings } else { EmptyView() }
    }

    @ViewBuilder private var arrangementPicker: some View {
        if !p.wrappedValue.arrangements.isEmpty {
            Picker("", selection: p.arrangementID) {
                Text("Groups as written").tag(UUID?.none)
                ForEach(p.wrappedValue.arrangements) { Text($0.name).tag(Optional($0.id)) }
            }
            .labelsHidden().fixedSize().help("Arrangement: the order the sections are sung. Edit it under More.")
        }
    }

    @ViewBuilder private var insertTools: some View {
        Rectangle().fill(Signal.line).frame(width: 1, height: 18)
        Button { insert(SlideElement(text: "Text", box: Box(x: 460, y: 390, w: 1000, h: 300))) } label: { Label("Text", systemImage: "textformat") }
            .help("Add a text box")
        Menu {
            ForEach(ShapeKind.allCases, id: \.self) { k in Button { insertShape(k) } label: { Label(k.title, systemImage: k.icon) } }
            Button { insertShape(.rectangle, pill: true) } label: { Label("Pill", systemImage: "capsule") }
        } label: { Label("Shape", systemImage: "square.on.circle") }.fixedSize().help("Add a shape")
        Menu {
            Button("Choose a file…") {
                if let path = pickFile(), let m = MediaRef.from(url: URL(fileURLWithPath: path)), m.kind != .audio { insert(PlacedMedia.element(for: m)) }
            }
            let bin = store.show.media.filter { $0.kind == .image || $0.kind == .video }
            if !bin.isEmpty {
                Section("From the media bin") { ForEach(bin) { m in Button(m.name) { var c = m; c.id = UUID(); insert(PlacedMedia.element(for: c)) } } }
            }
        } label: { Label("Media", systemImage: "photo") }.fixedSize().help("Add a picture or video on the slide")
    }

    private func insert(_ e: SlideElement) {
        guard let s = slideBinding else { return }
        s.wrappedValue.elements.append(e)
        selection = [e.id]
    }

    private func insertShape(_ k: ShapeKind, pill: Bool = false) {
        var e = SlideElement(kind: .shape, box: k == .line ? Box(x: 460, y: 520, w: 1000, h: 40) : pill ? Box(x: 1440, y: 80, w: 400, h: 120) : Box(x: 660, y: 290, w: 600, h: 500))
        e.shape = k
        if k == .line { e.stroke = .white; e.strokeWidth = 6 } else { e.fill = RGBA(r: 202 / 255, g: 231 / 255, b: 249 / 255) }
        if pill { e.cornerRadius = 999; e.name = "Pill" }
        insert(e)
    }

    /// Text, shapes and media behind one Add menu.
    private var addMenu: some View {
        Menu {
            Button { insert(SlideElement(text: "Text", box: Box(x: 460, y: 390, w: 1000, h: 300))) } label: { Label("Text box", systemImage: "textformat") }
            Menu {
                ForEach(ShapeKind.allCases, id: \.self) { k in Button { insertShape(k) } label: { Label(k.title, systemImage: k.icon) } }
                Button { insertShape(.rectangle, pill: true) } label: { Label("Pill", systemImage: "capsule") }
            } label: { Label("Shape", systemImage: "square.on.circle") }
            Menu {
                Button("Choose a file…") {
                    if let path = pickFile(), let m = MediaRef.from(url: URL(fileURLWithPath: path)), m.kind != .audio { insert(PlacedMedia.element(for: m)) }
                }
                let bin = store.show.media.filter { $0.kind == .image || $0.kind == .video }
                if !bin.isEmpty {
                    Section("From the media bin") { ForEach(bin) { m in Button(m.name) { var c = m; c.id = UUID(); insert(PlacedMedia.element(for: c)) } } }
                }
            } label: { Label("Picture or video", systemImage: "photo") }
        } label: { Label("Add", systemImage: "plus") }
        .fixedSize().help("Add a text box, a shape or media to this slide")
    }

    @ViewBuilder private var headerEnd: some View {
        if !full && !asText {
            addMenu
            HStack(spacing: 0) {
                Button(action: undo) { Image(systemName: "arrow.uturn.backward").frame(width: 26, height: 22) }
                    .disabled(undoStack.isEmpty).help("Undo (Command-Z)")
                Button(action: redo) { Image(systemName: "arrow.uturn.forward").frame(width: 26, height: 22) }
                    .disabled(redoStack.isEmpty).help("Redo (Shift-Command-Z)")
            }
            .buttonStyle(.plain).foregroundStyle(Signal.inkMuted)
        }
        Button { full.toggle() } label: { Label(full ? "Simple" : "More", systemImage: full ? "rectangle.compress.vertical" : "slider.horizontal.3") }
            .help(full ? "Back to the simple editor" : "The full editor: arrangements, builds, transitions, objects, slide settings, actions and chords")
        Toggle("Edit as text", isOn: Binding(get: { asText }, set: { v in
            if v { draftText = Self.asLyrics(p.wrappedValue) }
            asText = v
        })).toggleStyle(.switch).fixedSize()
            .help("Edit all the words as plain text, then Apply to rebuild the slides")
        PillButton(title: "Done", prominent: true) { ui.editing = false }
            .help("Close the editor and go back to the slides")
    }

    // MARK: Text mode

    private var textMode: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Section names in brackets, like [Chorus], start a group. A blank line starts a new slide.")
                .font(Brand.font(12)).foregroundStyle(Brand.dim)
            TextEditor(text: $draftText)
                .font(.custom("Figtree", size: 15))
                .scrollContentBackground(.hidden)
                .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Brand.raised))
            HStack {
                Picker("Lines per slide", selection: $linesPerSlide) {
                    Text("As written").tag(0)
                    ForEach(1...6, id: \.self) { Text("\($0)").tag($0) }
                }.frame(width: 220)
                .help("How many lines go on each slide")
                Spacer()
                PillButton(title: "Apply", prominent: true) { applyText() }
                    .help("Rebuild the slides from the text above")
            }
        }
        .padding(14)
    }

    /// A slide with no words, written as a line of its own so it survives the round trip.
    static let blankMark = "~"

    static func asLyrics(_ p: Presentation) -> String {
        p.groups.map { g in
            "[\(g.name)]\n" + g.slides.map { s in
                let words = s.elements.first(where: { $0.kind == .text })?.text ?? ""
                return words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? blankMark : words
            }.joined(separator: "\n\n")
        }.joined(separator: "\n\n")
    }

    /// Puts the edited words back. Each group is matched to the old one at the same place with the same
    /// name (else the next unused one of that name), and each slide to the old slide at the same place:
    /// only its first text box's words change, so chords, media, audio, actions, timing, transitions,
    /// other boxes and placed pictures all stay. Arrangements keep pointing at the right groups.
    private func applyText() {
        let pres = Self.merge(text: draftText, linesPerSlide: linesPerSlide, into: p.wrappedValue)
        p.wrappedValue = pres
        asText = false
        groupID = pres.groups.first?.id
        slideID = pres.groups.first?.slides.first?.id
    }

    static func merge(text: String, linesPerSlide: Int, into old: Presentation) -> Presentation {
        var pres = old
        let parsed = LyricParser.parse(text, linesPerSlide: linesPerSlide)
        var used = Set<UUID>()
        pres.groups = parsed.enumerated().map { gi, g in
            var g = g
            let sameSpot = old.groups.indices.contains(gi) && old.groups[gi].name == g.name && !used.contains(old.groups[gi].id) ? old.groups[gi] : nil
            guard let o = sameSpot ?? old.groups.first(where: { $0.name == g.name && !used.contains($0.id) }) else {
                for i in g.slides.indices where g.slides[i].plainText.trimmingCharacters(in: .whitespaces) == blankMark { g.slides[i].elements = [] }
                return g
            }
            used.insert(o.id)
            g.id = o.id; g.color = o.color
            g.slides = g.slides.enumerated().map { i, fresh in
                let words = fresh.plainText.trimmingCharacters(in: .whitespaces) == blankMark ? "" : fresh.plainText
                guard o.slides.indices.contains(i) else {
                    return words.isEmpty ? Slide(elements: []) : fresh
                }
                var s = o.slides[i]
                if let t = s.elements.firstIndex(where: { $0.kind == .text }) {
                    if words.isEmpty, s.elements[t].box == .safe, s.elements[t].style == nil { s.elements.remove(at: t) }
                    else {
                        // Formatted words keep their looks across the edit.
                        if let sp = s.elements[t].spans { s.elements[t].spans = RichText.reconcile(RichText.fit(sp, to: s.elements[t].text), to: words) }
                        s.elements[t].text = words
                    }
                } else if !words.isEmpty {
                    s.elements.insert(SlideElement(text: words), at: 0)
                }
                return s
            }
            return g
        }
        let ids = Set(pres.groups.map(\.id))
        for i in pres.arrangements.indices { pres.arrangements[i].groupIDs.removeAll { !ids.contains($0) } }
        return pres
    }

    // MARK: Groups

    private var groupList: some View {
        VStack(spacing: 0) {
            List {
                ForEach(p.groups) { $g in
                    Section {
                        ForEach(Array(g.slides.enumerated()), id: \.element.id) { i, s in
                            HStack {
                                Text("\(i + 1)").font(Brand.font(11, .bold)).foregroundStyle(Brand.dim).frame(width: 18)
                                Text(s.plainText.isEmpty ? "(empty)" : s.plainText.replacingOccurrences(of: "\n", with: " / "))
                                    .lineLimit(1).font(Brand.font(12))
                                    .foregroundStyle(s.enabled ? Brand.grey : Brand.dim)
                                if hasBuild(s) {
                                    Spacer(minLength: 4)
                                    Image(systemName: "sparkles").font(.system(size: 10)).foregroundStyle(Signal.accent)
                                        .help("This slide has a build")
                                }
                            }
                            .padding(.vertical, 2)
                            .listRowBackground(slideID == s.id ? Brand.refresh.opacity(0.18) : Color.clear)
                            .dropDestination(for: SlideCommand.self) { items, _ in
                                groupID = g.id; slideID = s.id
                                return store.drop(items, onSlide: s.id, in: presentationID)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { groupID = g.id; slideID = s.id }
                            .contextMenu {
                                Button("Duplicate slide") { var c = s; c.id = UUID(); g.slides.insert(c, at: i + 1) }
                                Button("Delete slide", role: .destructive) { g.slides.remove(at: i) }
                            }
                        }
                        .onMove { g.slides.move(fromOffsets: $0, toOffset: $1) }
                        Button { let s = Slide.text(""); g.slides.append(s); groupID = g.id; slideID = s.id } label: {
                            Label("Slide", systemImage: "plus").font(Brand.font(11))
                        }.buttonStyle(.borderless).help("Add a slide to \(g.name)")
                    } header: {
                        HStack(spacing: 6) {
                            ColorPicker("", selection: Binding(get: { g.color.color }, set: { g.color = RGBA($0) }))
                                .labelsHidden().fixedSize()     // its own width; a fixed 24 let it cover the name
                                .help("Group colour")
                            TextField("Group", text: $g.name).textFieldStyle(.plain).font(Brand.font(12, .bold))
                            Menu {
                                Button("Move up") { moveGroup(g.id, -1) }
                                Button("Move down") { moveGroup(g.id, 1) }
                                Button("Delete group", role: .destructive) { p.wrappedValue.groups.removeAll { $0.id == g.id } }
                            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize()
                                .help("Move or delete this group")
                        }
                    }
                }
            }
            .listStyle(.sidebar).scrollContentBackground(.hidden)
            HStack {
                Menu("Add group") {
                    ForEach(["Verse", "Pre-Chorus", "Chorus", "Bridge", "Tag", "Intro", "Ending", "Title", "Point"], id: \.self) { name in
                        Button(name) { addGroup(name) }
                    }
                }.fixedSize()
                .help("Add a section, such as a verse or chorus")
                Spacer()
            }
            .padding(10)
        }
        .background(Brand.panel)
    }

    private func addGroup(_ base: String) {
        let count = p.wrappedValue.groups.filter { $0.name.hasPrefix(base) }.count
        let name = ["Verse", "Point"].contains(base) ? "\(base) \(count + 1)" : (count == 0 ? base : "\(base) \(count + 1)")
        let g = SlideGroup(name: name, color: SlideGroup.defaultColor(for: base), slides: [.text("")])
        p.wrappedValue.groups.append(g)
        groupID = g.id; slideID = g.slides[0].id
    }

    private func moveGroup(_ id: UUID, _ d: Int) {
        var gs = p.wrappedValue.groups
        guard let i = gs.firstIndex(where: { $0.id == id }), gs.indices.contains(i + d) else { return }
        gs.swapAt(i, i + d)
        p.wrappedValue.groups = gs
    }

    // MARK: Slide

    private var slideBinding: Binding<Slide>? {
        guard let gi = p.wrappedValue.groups.firstIndex(where: { $0.id == groupID }),
              let si = p.wrappedValue.groups[gi].slides.firstIndex(where: { $0.id == slideID }) else { return nil }
        return p.groups[gi].slides[si]
    }

    private func mediaBinding(_ t: MediaTarget, in s: Binding<Slide>) -> Binding<MediaRef>? {
        switch t {
        case .slideBackground:
            guard let m = s.wrappedValue.media else { return nil }
            return Binding(get: { s.wrappedValue.media ?? m }, set: { s.wrappedValue.media = $0 })
        case .element(let id):
            guard let i = s.wrappedValue.elements.firstIndex(where: { $0.id == id }), let m = s.wrappedValue.elements[i].media else { return nil }
            return Binding(get: { s.wrappedValue.elements.first { $0.id == id }?.media ?? m },
                           set: { v in if let j = s.wrappedValue.elements.firstIndex(where: { $0.id == id }) { s.wrappedValue.elements[j].media = v } })
        }
    }

    private func placedSize(_ t: MediaTarget, in s: Slide) -> CGSize? {
        if case .element(let id) = t, let e = s.elements.first(where: { $0.id == id }) { return CGSize(width: e.box.w, height: e.box.h) }
        return nil
    }

    // MARK: Simple editor

    private var allSlides: [(group: UUID, slide: UUID)] {
        p.wrappedValue.groups.flatMap { g in g.slides.map { (g.id, $0.id) } }
    }

    private func step(_ d: Int) {
        let all = allSlides
        guard let i = all.firstIndex(where: { $0.slide == slideID }), all.indices.contains(i + d) else { return }
        groupID = all[i + d].group; slideID = all[i + d].slide
    }

    /// The slide full width at 16:9, every slide in a strip below it, then layers, stage notes and
    /// chords side by side. Formatting shows once something on the slide is picked.
    @ViewBuilder private var simpleBody: some View {
        let theme = store.theme(for: p.wrappedValue)
        if let s = slideBinding {
            // Always there. With nothing picked it formats every text box on the slide.
            FormatBar(slide: s, presentation: p, selection: $selection, theme: theme)
                .frame(minHeight: 40)
            Divider().overlay(Brand.line)
            GeometryReader { geo in
                let pad: CGFloat = 12, stripH: CGFloat = 128, panelsMin: CGFloat = 110
                let slideW = max(320, geo.size.width - pad * 2)
                let slideH = min(slideW * 9 / 16, max(180, geo.size.height - stripH - panelsMin - pad * 3))
                VStack(spacing: 0) {
                    SlideCanvasEditor(slide: s, theme: theme, selection: $selection, previewStart: previewStart, snapping: snapping, guides: guides)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .frame(maxWidth: .infinity)
                        .frame(height: slideH)
                        .padding(pad)
                    Divider().overlay(Brand.line)
                    HStack(spacing: 0) {
                        stripArrow("chevron.left", help: "Previous slide") { step(-1) }
                        SlideThumbRail(presentation: p, groupID: $groupID, slideID: $slideID, theme: theme, horizontal: true)
                        stripArrow("chevron.right", help: "Next slide") { step(1) }
                    }
                    .frame(height: stripH)
                    .background(Brand.panel)
                    Divider().overlay(Brand.line)
                    HStack(spacing: pad) {
                        LayersPanel(slide: s, selection: $selection)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Brand.panel))
                        noteBox("Notes · stage display", text: s.notes, mono: false)
                        noteBox("Chords" + (p.wrappedValue.key.map { " · key \($0)" } ?? ""),
                                text: Binding(get: { s.wrappedValue.chords ?? "" },
                                              set: { s.wrappedValue.chords = $0.isEmpty ? nil : $0 }), mono: true)
                    }
                    .padding(pad)
                    .frame(maxHeight: .infinity)
                }
            }
        } else {
            Text("Choose a slide").foregroundStyle(Brand.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func stripArrow(_ icon: String, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                .frame(width: 30).frame(maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(Signal.inkMuted).help(help)
    }

    private func noteBox(_ title: String, text: Binding<String>, mono: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Caps(title)
            TextEditor(text: text)
                .font(mono ? .system(size: 12, design: .monospaced) : Signal.sans(12))
                .scrollContentBackground(.hidden)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Brand.panel))
    }

    @ViewBuilder private var slideDetail: some View {
        if let s = slideBinding {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    CanvasToolbar(slide: s, selection: $selection, snapping: $snapping, guides: $guides,
                                  canUndo: !undoStack.isEmpty, canRedo: !redoStack.isEmpty,
                                  undo: undo, redo: redo,
                                  previewBuild: hasBuild(s.wrappedValue) ? { previewStart = Date() } : nil,
                                  buildLabel: buildButtonLabel(s.wrappedValue),
                                  showBuild: { if let id = buildTarget(s.wrappedValue) { selection = [id]; buildScroll += 1 } })
                        .frame(maxWidth: 900)
                    SlideCanvasEditor(slide: s, theme: store.theme(for: p.wrappedValue), selection: $selection,
                                      previewStart: previewStart, snapping: snapping, guides: guides)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .frame(maxWidth: 900)
                    Text("Click to select, Shift-click or drag across to select more. Drag to move, handles to size (Shift keeps the shape), arrows to nudge (Shift for 10), double-click words to type on the slide. Hold Command to move without snapping.")
                        .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).frame(maxWidth: 900, alignment: .leading)
                    ObjectList(slide: s, selection: $selection, themeText: store.theme(for: p.wrappedValue).text,
                               onBuild: { id in selection = [id]; buildScroll += 1 })
                        .frame(maxWidth: 900, alignment: .leading)
                    if selection.count == 1, let i = s.wrappedValue.elements.firstIndex(where: { selection.contains($0.id) }) {
                        let id = s.wrappedValue.elements[i].id
                        ObjectInspector(element: s.elements[i], theme: store.theme(for: p.wrappedValue),
                                        onDelete: { s.wrappedValue.elements.removeAll { $0.id == id }; selection = [] },
                                        onEditMedia: { editingMedia = .element(id) },
                                        previewBuild: { previewStart = Date() },
                                        whole: wholeBuild)
                            .frame(maxWidth: 900, alignment: .leading)
                    } else if selection.count > 1 {
                        Text("\(selection.count) objects selected. Use Align and Arrange above, or drag them together.")
                            .font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
                    }
                    Caps("Slide").padding(.top, 6)
                    Form {
                        TextField("Label", text: s.label)
                        HStack {
                            Toggle("Background color", isOn: Binding(get: { s.wrappedValue.background != nil },
                                                                     set: { s.wrappedValue.background = $0 ? .black : nil }))
                            if let bg = s.wrappedValue.background {
                                ColorPicker("", selection: Binding(get: { bg.color }, set: { s.wrappedValue.background = RGBA($0) })).labelsHidden()
                            }
                        }
                        .help("A color behind this slide's objects, over the theme's background")
                        Toggle("Enabled", isOn: s.enabled)
                        HStack {
                            Toggle("Advance after", isOn: Binding(get: { s.wrappedValue.autoAdvance != nil },
                                                                  set: { s.wrappedValue.autoAdvance = $0 ? 8 : nil }))
                            if s.wrappedValue.autoAdvance != nil {
                                TextField("", value: Binding(get: { s.wrappedValue.autoAdvance ?? 8 }, set: { s.wrappedValue.autoAdvance = $0 }),
                                          format: .number).frame(width: 60)
                                Text("seconds")
                            }
                        }
                        HStack {
                            Text("Media behind the words")
                            Picker("", selection: s.media) {
                                Text("None").tag(MediaRef?.none)
                                ForEach(store.show.media.filter { $0.kind != .audio }) { Text($0.name).tag(Optional($0)) }
                                if let m = s.wrappedValue.media, !store.show.media.contains(m) { Text(m.name).tag(Optional(m)) }
                            }.labelsHidden()
                            Button("Choose…") {
                                if let path = pickFile(), let m = MediaRef.from(url: URL(fileURLWithPath: path)), m.kind != .audio { s.wrappedValue.media = m }
                            }
                            if s.wrappedValue.media != nil {
                                Button("Edit…") { editingMedia = .slideBackground }
                            }
                        }
                        HStack {
                            Text("Audio")
                            Picker("", selection: s.audio) {
                                Text("None").tag(MediaRef?.none)
                                ForEach(store.show.media.filter { $0.kind == .audio }) { Text($0.name).tag(Optional($0)) }
                                if let a = s.wrappedValue.audio, !store.show.media.contains(a) { Text(a.name).tag(Optional(a)) }
                            }.labelsHidden()
                            Button("Choose…") {
                                let panel = NSOpenPanel(); panel.allowedContentTypes = [.audio]
                                if panel.runModal() == .OK, let u = panel.url, let m = MediaRef.from(url: u) { s.wrappedValue.audio = m }
                            }
                            if let a = s.wrappedValue.audio {
                                Toggle("Loop", isOn: Binding(get: { a.loop }, set: { s.wrappedValue.audio?.loop = $0 })).toggleStyle(.checkbox)
                            }
                        }
                        Text("The media and audio both start when this slide goes live. Audio keeps playing through later slides until it ends, is cleared, or another slide fires audio.")
                            .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                        InheritedTransitionEditor(title: "Words come in with", transition: s.transition,
                                                  inherited: p.wrappedValue.slideTransition ?? store.show.slideTransition,
                                                  inheritedFrom: p.wrappedValue.slideTransition == nil ? "the show's" : "this presentation's", opaque: false)
                        if s.wrappedValue.media != nil {
                            InheritedTransitionEditor(title: "Its media comes in with", transition: s.mediaTransition,
                                                      inherited: p.wrappedValue.mediaTransition ?? store.show.mediaTransition,
                                                      inheritedFrom: p.wrappedValue.mediaTransition == nil ? "the show's" : "this presentation's")
                        }
                        TextField("Notes for the stage", text: s.notes, axis: .vertical).lineLimit(2...6)
                    }
                    .formStyle(.grouped).scrollDisabled(true).frame(maxWidth: 720)
                    if p.wrappedValue.kind == .song || s.wrappedValue.chords != nil {
                        ChordEditor(slide: s, presentation: p.wrappedValue)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("WHEN THIS SLIDE GOES LIVE").font(Brand.font(11, .bold)).tracking(1).foregroundStyle(Brand.dim)
                        ActionListEditor(actions: s.actions)
                    }
                    .frame(maxWidth: 720)
                }
                .padding(14)
            }
            .onChange(of: buildScroll) { withAnimation { proxy.scrollTo("buildCard", anchor: .top) } }
            }
        } else {
            Text("Choose a slide").foregroundStyle(Brand.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct ElementEditor: View {
    @Binding var element: SlideElement
    var onDelete: () -> Void
    var onEditMedia: () -> Void = {}
    var store = Store.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(element.kind == .text ? "TEXT" : element.kind == .media ? (element.media?.kind == .video ? "VIDEO" : "PICTURE") : "IMAGE")
                    .font(Brand.font(11, .bold)).tracking(1).foregroundStyle(Brand.dim)
                if element.kind == .media, let m = element.media {
                    Text(m.name).font(Brand.font(11)).foregroundStyle(Brand.dim).lineLimit(1)
                }
                Spacer()
                if element.kind == .media {
                    Button("Edit media…", action: onEditMedia).buttonStyle(.link).font(Brand.font(11))
                    Button("Full screen") { element.box = Box(x: 0, y: 0, w: canvasSize.width, h: canvasSize.height) }.buttonStyle(.link).font(Brand.font(11))
                    if let m = element.media, element.media?.kind == .video {
                        Toggle("Loop", isOn: Binding(get: { m.endBehavior == .loop }, set: { v in
                            var a = m.adjust ?? MediaAdjust(); a.end = v ? .loop : .hold; element.media?.adjust = a; element.media?.loop = v
                        })).toggleStyle(.checkbox).font(Brand.font(11))
                    }
                }
                if element.kind == .text {
                    Toggle("Own style", isOn: Binding(get: { element.style != nil },
                                                      set: { element.style = $0 ? store.defaultTheme.text : nil }))
                        .toggleStyle(.checkbox).font(Brand.font(11))
                        .help("Give this text its own style instead of the theme's")
                }
                Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }.buttonStyle(.borderless)
                    .help("Delete this object")
            }
            if element.kind == .text {
                TextEditor(text: $element.text)
                    .font(.custom("Figtree", size: 16))
                    .frame(minHeight: 90)
                    .scrollContentBackground(.hidden)
                    .padding(6).background(RoundedRectangle(cornerRadius: 6).fill(Brand.raised))
                if element.style != nil {
                    TextStyleEditor(style: Binding(get: { element.style ?? TextStyle() }, set: { element.style = $0 }))
                }
            }
            if element.box != .safe || element.kind != .text {
                BoxEditor(box: $element.box)
            } else {
                Button("Position it myself") { element.box = Box(x: 120, y: 90, w: 1680, h: 899) }.buttonStyle(.link).font(Brand.font(11))
            }
        }
        .frame(maxWidth: 720)
    }
}

struct BoxEditor: View {
    @Binding var box: Box
    var body: some View {
        HStack(spacing: 8) {
            field("X", $box.x); field("Y", $box.y); field("W", $box.w); field("H", $box.h)
        }
        .font(Brand.font(11))
    }
    private func field(_ l: String, _ v: Binding<Double>) -> some View {
        HStack(spacing: 3) {
            Text(l).foregroundStyle(Brand.dim)
            TextField("", value: v, format: .number.precision(.fractionLength(0))).frame(width: 58)
        }
    }
}

struct ArrangementEditor: View {
    @Binding var presentation: Presentation

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("ARRANGEMENT").font(Brand.font(11, .bold)).tracking(1).foregroundStyle(Brand.dim)
                Spacer()
                Button("New") {
                    let a = Arrangement(name: "Arrangement \(presentation.arrangements.count + 1)", groupIDs: presentation.groups.map(\.id))
                    presentation.arrangements.append(a)
                    presentation.arrangementID = a.id
                }.buttonStyle(.link).font(Brand.font(11))
            }
            Picker("", selection: $presentation.arrangementID) {
                Text("Groups as written").tag(UUID?.none)
                ForEach(presentation.arrangements) { Text($0.name).tag(Optional($0.id)) }
            }.labelsHidden()
            if let ai = presentation.arrangements.firstIndex(where: { $0.id == presentation.arrangementID }) {
                TextField("Name", text: $presentation.arrangements[ai].name).textFieldStyle(.roundedBorder)
                FlowChips(ids: $presentation.arrangements[ai].groupIDs, groups: presentation.groups)
                Menu("Add group") {
                    ForEach(presentation.groups) { g in
                        Button(g.name) { presentation.arrangements[ai].groupIDs.append(g.id) }
                    }
                }.fixedSize()
                Button("Delete arrangement", role: .destructive) {
                    presentation.arrangements.remove(at: ai); presentation.arrangementID = nil
                }.buttonStyle(.link).font(Brand.font(11))
            }
        }
    }
}

struct FlowChips: View {
    @Binding var ids: [UUID]
    var groups: [SlideGroup]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 70), spacing: 4)], alignment: .leading, spacing: 4) {
            ForEach(Array(ids.enumerated()), id: \.offset) { i, id in
                if let g = groups.first(where: { $0.id == id }) {
                    HStack(spacing: 2) {
                        Text(g.name).font(Brand.font(10, .bold)).lineLimit(1)
                        Button { ids.remove(at: i) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                            .buttonStyle(.plain).help("Take this section out of the arrangement")
                    }
                    .foregroundStyle(g.color.textOn)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 4).fill(g.color.color))
                    .contextMenu {
                        if i > 0 { Button("Move left") { ids.swapAt(i, i - 1) } }
                        if i < ids.count - 1 { Button("Move right") { ids.swapAt(i, i + 1) } }
                    }
                }
            }
        }
    }
}

func pickFile(images: Bool = false) -> String? {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = images ? [.image] : [.image, .movie, .audio]
    return panel.runModal() == .OK ? panel.url?.path : nil
}

// MARK: - New song from pasted lyrics

struct LyricPasteSheet: View {
    @Environment(\.dismiss) private var dismiss
    var store = Store.shared
    @State private var name = ""
    @State private var text = ""
    @State private var lines = 2
    @State private var ccli = ""
    @State private var author = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("New song from lyrics").font(Brand.font(18, .bold))
            TextField("Song title", text: $name).textFieldStyle(.roundedBorder)
            HStack {
                TextField("CCLI song number", text: $ccli).textFieldStyle(.roundedBorder)
                TextField("Author", text: $author).textFieldStyle(.roundedBorder)
            }
            Text("Paste the lyrics. Section names like [Verse 1] or Chorus on their own line start a group.")
                .font(Brand.font(12)).foregroundStyle(Brand.dim)
            TextEditor(text: $text).font(.custom("Figtree", size: 14)).frame(minHeight: 280)
                .scrollContentBackground(.hidden).padding(6).background(RoundedRectangle(cornerRadius: 6).fill(Brand.raised))
            HStack {
                Picker("Lines per slide", selection: $lines) {
                    Text("As written").tag(0)
                    ForEach(1...6, id: \.self) { Text("\($0)").tag($0) }
                }.frame(width: 220)
                let groups = LyricParser.parse(text, linesPerSlide: lines)
                Text("\(groups.count) groups, \(groups.reduce(0) { $0 + $1.slides.count }) slides").font(Brand.font(12)).foregroundStyle(Brand.dim)
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Create") {
                    var p = Presentation(name: name.isEmpty ? "Untitled Song" : name, kind: .song, groups: groups)
                    p.ccli.songNumber = ccli; p.ccli.author = author
                    store.update(p)
                    UIState.shared.presentationID = p.id
                    UIState.shared.playlistID = nil
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20).frame(width: 620)
    }
}

/// The build for every slide of the presentation, from the editor's header: the theme's, none, or its own.
/// A slide can still have its own on its Build card.
struct PresentationBuildButton: View {
    @Binding var presentation: Presentation
    @Binding var open: Bool
    var preview: () -> Void
    var store = Store.shared

    private enum Mode: Hashable { case theme, off, own }
    private var name: String { presentation.kind.title.lowercased() }
    private var base: Theme { store.baseTheme(for: presentation) }

    private var mode: Binding<Mode> {
        Binding(get: {
            switch presentation.build { case nil, .theme?: .theme; case .off?: .off; case .own?: .own }
        }, set: { m in
            switch m {
            case .theme: presentation.build = nil
            case .off: presentation.build = .off
            case .own: presentation.build = .own(store.theme(for: presentation).text.animation ?? TextAnimation.presets[0].1); preview()
            }
        })
    }

    private var own: Binding<TextAnimation?> {
        Binding(get: { if case .own(let a)? = presentation.build { a } else { nil } },
                set: { presentation.build = $0.map { .own($0) } ?? .off })
    }

    /// Text boxes with a build of their own, which don't follow the whole presentation's.
    private var slidesOwn: Int {
        presentation.groups.flatMap(\.slides).filter { s in s.elements.contains { $0.kind == .text && $0.buildChoice != .theme } }.count
    }

    private var label: String {
        guard let a = store.theme(for: presentation).text.animation else { return "Build: none" }
        return "Build: \(a.short)"
    }

    var body: some View {
        Button { open.toggle() } label: { Label(label, systemImage: "sparkles") }
            .help("The build for every slide of this \(name). A slide can have its own on its Build card.")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    Caps("Build for the whole \(name)")
                    Picker("", selection: mode) {
                        Text("Theme's (\(base.name))").tag(Mode.theme)
                        Text("None").tag(Mode.off)
                        Text("Its own").tag(Mode.own)
                    }.pickerStyle(.segmented).labelsHidden()
                    switch mode.wrappedValue {
                    case .theme:
                        Text(base.text.animation.map { "The \(base.name) theme's build. \($0.sentence)" }
                             ?? "The \(base.name) theme has no build, so the words appear with each slide.")
                            .font(Signal.bodySm).fixedSize(horizontal: false, vertical: true)
                    case .off:
                        Text("No build: the words appear with each slide.").font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
                    case .own:
                        TextBuildInspector(animation: own, preview: preview, embedded: true)
                    }
                    Divider()
                    if slidesOwn == 0 {
                        Text("Every slide follows this.").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                    } else {
                        Text(slidesOwn == 1 ? "1 slide has its own build." : "\(slidesOwn) slides have their own build.")
                            .font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
                        Button("Make every slide follow this") { Self.everySlideFollows($presentation) }
                            .help("Clears each slide's own build, so the whole \(name) builds alike")
                    }
                }
                .padding(14).frame(width: 380)
            }
    }

    /// Every text box follows the whole presentation's build, including boxes whose build was saved in
    /// their own style in older libraries.
    static func everySlideFollows(_ p: Binding<Presentation>) {
        for g in p.wrappedValue.groups.indices {
            for s in p.wrappedValue.groups[g].slides.indices {
                for e in p.wrappedValue.groups[g].slides[s].elements.indices where p.wrappedValue.groups[g].slides[s].elements[e].kind == .text {
                    p.wrappedValue.groups[g].slides[s].elements[e].build = .theme
                }
            }
        }
    }
}

/// The presentation's own transitions, from the editor's header.
struct PresentationTransitionsButton: View {
    @Binding var presentation: Presentation
    var store = Store.shared
    @State private var open = false

    var body: some View {
        Button("Transitions") { open.toggle() }
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 14) {
                    InheritedTransitionEditor(title: "Slides (words)", transition: $presentation.slideTransition,
                                              inherited: store.show.slideTransition, inheritedFrom: "the show's", opaque: false)
                    InheritedTransitionEditor(title: "Media its slides fire", transition: $presentation.mediaTransition,
                                              inherited: store.show.mediaTransition, inheritedFrom: "the show's")
                    Text("Each slide can also have its own, below its notes.").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                }
                .padding(14).frame(width: 360)
            }
    }
}

/// Pictures and videos placed on a slide.
enum PlacedMedia {
    /// A box sized to the file's shape, centred, at most two thirds of the canvas.
    @MainActor static func element(for m: MediaRef) -> SlideElement {
        var aspect = 16.0 / 9.0
        if let img = Thumbnails.shared.image(for: m), img.size.height > 0 { aspect = img.size.width / img.size.height }
        var w = canvasSize.width * 0.6, h = w / aspect
        if h > canvasSize.height * 0.66 { h = canvasSize.height * 0.66; w = h * aspect }
        var media = m
        if media.kind == .video { media.muted = true }
        return SlideElement(kind: .media, box: Box(x: (canvasSize.width - w) / 2, y: (canvasSize.height - h) / 2, w: w, h: h), media: media)
    }
}

/// A presentation's theme: its type's (the usual) or one of its own.
struct ThemePicker: View {
    var presentation: Presentation
    var set: (UUID?) -> Void
    var store = Store.shared

    var body: some View {
        Picker("", selection: Binding(get: { presentation.themeID }, set: set)) {
            Text("\(presentation.kind.plural) theme (\(store.typeTheme(presentation.kind)?.name ?? store.defaultTheme.name))").tag(UUID?.none)
            Divider()
            ForEach(store.show.themes) { Text($0.name).tag(Optional($0.id)) }
        }
        .labelsHidden()
        .help("Theme. Leave it on the \(presentation.kind.plural.lowercased()) theme to follow the type; pick another to override it for this one.")
    }
}

/// How long each announcement slide stays up before the next.
struct AdvanceMenu: View {
    @Binding var presentation: Presentation

    var body: some View {
        let all = presentation.groups.flatMap(\.slides).map(\.autoAdvance)
        let same = Set(all.map { $0 ?? 0 }).count == 1 ? all.first ?? nil : nil
        Menu {
            Button("Off") { setAll(nil) }
            ForEach([5.0, 8, 10, 15, 20, 30], id: \.self) { s in Button("Every \(Int(s)) seconds") { setAll(s) } }
        } label: {
            Text(same.map { "Every \(Int($0)) s" } ?? (all.allSatisfy { $0 == nil } ? "Advance off" : "Advance mixed"))
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("How long each slide stays up before the next one")
    }

    private func setAll(_ s: Double?) {
        for g in presentation.groups.indices {
            for i in presentation.groups[g].slides.indices { presentation.groups[g].slides[i].autoAdvance = s }
        }
    }
}
