import SwiftUI
import AppKit
import AVFoundation

/// Settings is about getting sound, pictures and control into and out of the app, in a
/// sidebar like the Mac's System Settings. What's built for a show (looks, themes, macros,
/// timers, messages, overlays) sits below, on its way to its own windows.
struct SettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case video, audio, automation, connections, library, general, looks, macros, items
        var id: String { rawValue }
        var title: String {
            switch self {
            case .video: "Video Outputs"
            case .audio: "Audio"
            case .automation: "Automation and Control"
            case .connections: "Connections"
            case .library: "Library and Backups"
            case .general: "General"
            case .looks: "Looks and Themes"
            case .macros: "Macros"
            case .items: "Timers, Messages, Overlays"
            }
        }
        var icon: String {
            switch self {
            case .video: "display.2"
            case .audio: "hifispeaker.2"
            case .automation: "dot.radiowaves.left.and.right"
            case .connections: "link"
            case .library: "externaldrive"
            case .general: "gearshape"
            case .looks: "square.3.layers.3d"
            case .macros: "bolt"
            case .items: "timer"
            }
        }
        static let system: [Page] = [.video, .audio, .automation, .connections, .library, .general]
        static let show: [Page] = [.looks, .macros, .items]
    }

    /// Opens on the page last shown (Video Outputs at first), or the one a "Change in Settings" link asks
    /// for; the window says Settings whatever the page.
    @AppStorage("settingsPage") private var pageName = Page.video.rawValue
    private var page: Page {
        get { Page(rawValue: pageName) ?? .video }
        nonmutating set { pageName = newValue.rawValue }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Signal.line).frame(width: 1)
            Group {
                switch page {
                case .video: ScreenSetupView()
                case .audio: AudioSettings()
                case .automation: ControlSettingsView()
                case .connections: ConnectionsSettings()
                case .library: LibrarySettings()
                case .general: GeneralSettings()
                case .looks: DesignWindowLink()
                case .macros: MacrosSettings()
                case .items: ItemsSettings()
                }
            }
            // The page takes what's left beside the sidebar and never pushes it off the window.
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            .layoutPriority(1)
        }
        .font(Brand.font(13))
        .background(Signal.bg)
        .background(WindowTitle(title: "Shalom Screens Settings", tick: page.rawValue))
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Caps("System").padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 6)
            ForEach(Page.system) { row($0) }
            Caps("Show").padding(.horizontal, 12).padding(.top, 20).padding(.bottom, 6)
            ForEach(Page.show) { row($0) }
            Spacer()
        }
        .padding(.horizontal, 8)
        .frame(width: 220)
        .background(Signal.surface)
    }

    private func row(_ p: Page) -> some View {
        let on = page == p
        return Button { page = p } label: {
            HStack(spacing: 10) {
                Image(systemName: p.icon).font(.system(size: 13)).frame(width: 18)
                    .foregroundStyle(on ? Signal.accent : Signal.inkMuted)
                Text(p.title).font(Signal.sans(13, on ? .semibold : .regular)).lineLimit(1)
                    .foregroundStyle(on ? Signal.ink : Signal.inkMuted)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(on ? Signal.accentSoft : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A small link that opens Settings on one page, for a tool whose setup lives there.
struct OpenSettingsButton: View {
    var title: String
    var page: SettingsView.Page
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Button(title) {
            UserDefaults.standard.set(page.rawValue, forKey: "settingsPage")
            openSettings()
        }
        .buttonStyle(.link).font(Signal.sans(11))
    }
}

/// The Audio page. Where the sound goes out, and the inputs: the guide track the
/// Sync tool follows, and the sound the Record tool records and streams.
struct AudioSettings: View {
    var out = AudioOutput.shared
    var store = Store.shared
    var guide = GuideInput.shared
    var broadcast = Broadcast.shared
    @State private var inputs: [AudioInputs.Device] = []
    @State private var captureDevices: [AVCaptureDevice] = []
    @Environment(\.embeddedPage) private var embedded
    /// One part on its own, for a Setup page's inspector.
    enum Piece { case output, guide, vocal, record }
    var piece: Piece? = nil

    private func editGuide(_ body: @escaping (inout ControlSettings) -> Void) {
        store.editShow { body(&$0.control) }
        GuideInput.shared.apply()
    }

    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        let c = content()
        // Side by side where there's room, stacked in Setup's narrower inspector.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Text(label.uppercased()).font(Signal.label).tracking(12 * 0.09).foregroundStyle(Signal.inkMuted)
                    .frame(width: 110, alignment: .leading)
                c
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(label.uppercased()).font(Signal.label).tracking(12 * 0.09).foregroundStyle(Signal.inkMuted)
                HStack(spacing: 8) { c }
            }
        }
    }

    private var inputsSection: some View {
        let c = store.show.control
        return VStack(alignment: .leading, spacing: 14) {
            Caps("Inputs")
            guideCard(c)

            vocalCard(c)

            recordCard
        }
        .onAppear { inputs = AudioInputs.inputs(); captureDevices = Broadcast.audioDevices }
    }


    private var outputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Caps("Output")
            HStack(spacing: 12) {
                Text("Music, slide audio and video sound play through").foregroundStyle(Signal.inkMuted)
                Picker("", selection: Binding(get: { out.resolvedUID ?? (out.chosenName.isEmpty ? "" : "missing") },
                                              set: { v in if v != "missing" { out.choose(v.isEmpty ? nil : out.devices.first { $0.uid == v }) } })) {
                    Text("Mac default (\(out.defaultName))").tag("")
                    if out.missing { Text("\(out.chosenName) (not connected)").tag("missing") }
                    ForEach(out.devices) { d in
                        Text(d.channels == 2 ? d.name : "\(d.name) (\(d.channels) channels)").tag(d.uid)
                    }
                }.labelsHidden().fixedSize()
            }
            if out.missing {
                Notice(tone: .warning, title: "\(out.chosenName) isn't connected",
                       text: "The sound is playing through the Mac's default output. It moves back on its own when the device returns.")
            } else {
                Text("Dante Virtual Soundcard's channels 1 and 2 are left and right. The Audio tab at the bottom of the main window has the same choice.")
                    .font(Signal.bodySm).foregroundStyle(Signal.inkSubtle)
            }
        }
    }

    /// The inputs one at a time, for Setup's Audio inspector.
    private func guideCard(_ c: ControlSettings) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Guide track").font(Signal.sans(14, .semibold))
                Badge(text: c.guideEnabled ? "Following" : "Off", tone: c.guideEnabled ? .success : .neutral)
                Spacer()
                Toggle("Follow the guide track", isOn: Binding(get: { c.guideEnabled }, set: { v in editGuide { $0.guideEnabled = v } }))
                    .toggleStyle(.switch).controlSize(.small)
            }
            Text("A track app's guide (cue) output, routed into this Mac. Shalom Screens hears the section calls and puts up each section of the open song. When a section starts is set in Automation and Control.")
                .font(Signal.bodySm).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
            row("Input") {
                Picker("", selection: Binding(get: { c.guideDevice }, set: { v in editGuide { $0.guideDevice = v } })) {
                    Text("Mac default input").tag("")
                    if !c.guideDevice.isEmpty && !inputs.contains(where: { $0.uid == c.guideDevice }) {
                        Text("Not connected").tag(c.guideDevice)
                    }
                    ForEach(inputs) { d in Text(d.channels == 2 ? d.name : "\(d.name) (\(d.channels) channels)").tag(d.uid) }
                }.labelsHidden().fixedSize()
                Picker("", selection: Binding(get: { c.guideChannel }, set: { v in editGuide { $0.guideChannel = v } })) {
                    Text("All channels").tag(0)
                    let n = inputs.first { $0.uid == c.guideDevice }?.channels ?? 2
                    ForEach(1...max(1, n), id: \.self) { Text("Channel \($0)").tag($0) }
                }.labelsHidden().fixedSize()
            }
            if c.guideEnabled {
                Text(guide.status).font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surface))
        .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(Signal.line))
    }

    private var recordCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Record and stream").font(Signal.sans(14, .semibold))
                if broadcast.recording || broadcast.streaming { Badge(text: broadcast.streaming ? "Live" : "Recording", tone: .danger, dot: true) }
                Spacer()
            }
            Text("The sound that goes with the picture when the Record tool records or streams.")
                .font(Signal.bodySm).foregroundStyle(Signal.inkSubtle)
            row("Input") {
                Picker("", selection: Binding(get: { broadcast.audioDeviceID }, set: { broadcast.audioDeviceID = $0 })) {
                    Text("No sound").tag(String?.none)
                    ForEach(captureDevices, id: \.uniqueID) { Text($0.localizedName).tag(Optional($0.uniqueID)) }
                }.labelsHidden().fixedSize()
                .disabled(broadcast.recording || broadcast.streaming)
                if broadcast.recording || broadcast.streaming {
                    Text("Stop first to change it").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                }
            }
            if broadcast.audioDeviceID != nil && (broadcast.recording || broadcast.streaming) {
                LevelMeter(levels: broadcast.inputLevels).frame(width: 240, height: 12)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surface))
        .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(Signal.line))
    }

    /// Follow the singer on an isolated vocal mic.
    private func vocalCard(_ c: ControlSettings) -> some View {
        let vocal = VocalFollow.shared
        func edit(_ body: @escaping (inout ControlSettings) -> Void) { store.editShow { body(&$0.control) }; VocalFollow.shared.apply() }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Follow the singer").font(Signal.sans(14, .semibold))
                Badge(text: c.vocalEnabled ? (vocal.running ? "Listening" : "Starting") : "Off", tone: c.vocalEnabled && vocal.running ? .success : .neutral)
                Spacer()
                Toggle("Follow the singer", isOn: Binding(get: { c.vocalEnabled }, set: { v in edit { $0.vocalEnabled = v } }))
                    .toggleStyle(.switch).controlSize(.small)
            }
            Text("An isolated vocal mic (lead vocal, before effects), routed into this Mac. When a song is up, Shalom Screens hears where the singer is and puts up the next slide as they reach the end of this one; before a blank or instrumental slide it waits until the singing stops. Clicking a slide always wins. Speech recognition runs on this Mac.")
                .font(Signal.bodySm).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
            row("Input") {
                Picker("", selection: Binding(get: { c.vocalDevice }, set: { v in edit { $0.vocalDevice = v } })) {
                    Text("Mac default input").tag("")
                    if !c.vocalDevice.isEmpty && !inputs.contains(where: { $0.uid == c.vocalDevice }) { Text("Not connected").tag(c.vocalDevice) }
                    ForEach(inputs) { d in Text(d.channels == 2 ? d.name : "\(d.name) (\(d.channels) channels)").tag(d.uid) }
                }.labelsHidden().fixedSize()
                Picker("", selection: Binding(get: { c.vocalChannel }, set: { v in edit { $0.vocalChannel = v } })) {
                    Text("All channels").tag(0)
                    let n = inputs.first { $0.uid == c.vocalDevice }?.channels ?? 2
                    ForEach(1...max(1, n), id: \.self) { Text("Channel \($0)").tag($0) }
                }.labelsHidden().fixedSize()
            }
            row("Next slide") {
                Picker("", selection: Binding(get: { c.vocalFlipWords }, set: { v in edit { $0.vocalFlipWords = v } })) {
                    Text("At the last word").tag(1)
                    Text("At the second to last word").tag(2)
                    Text("At the third to last word").tag(3)
                }.labelsHidden().fixedSize()
            }
            if c.vocalEnabled {
                Text(vocal.status).font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle)
                if !vocal.state.isEmpty { Text(vocal.state).font(Signal.mono(11)).foregroundStyle(Signal.ink) }
                if !vocal.heardWords.isEmpty {
                    Text("Heard: " + vocal.heardWords.joined(separator: " ")).font(Signal.mono(11)).foregroundStyle(Signal.inkMuted)
                        .lineLimit(2).truncationMode(.head)
                }
                if !vocal.lastMove.isEmpty { Text(vocal.lastMove).font(Signal.mono(11)).foregroundStyle(Signal.accent) }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surface))
        .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(Signal.line))
    }

    var body: some View {
        if let piece {
            Group {
                switch piece {
                case .output: outputCard
                case .guide: guideCard(store.show.control)
                case .vocal: vocalCard(store.show.control)
                case .record: recordCard
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Signal.ink)
            .onAppear { inputs = AudioInputs.inputs(); captureDevices = Broadcast.audioDevices }
        } else {
            full
        }
    }

    private var full: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !embedded {
                    VStack(alignment: .leading, spacing: 4) {
                        Caps("System", color: Signal.accent)
                        Text("AUDIO").font(Signal.title).tracking(-0.28)
                    }
                }
                outputCard
                inputsSection
            }
            .padding(embedded ? 20 : 32)
            .frame(maxWidth: 980, alignment: .leading)
        }
        .background(Signal.bg)
        .foregroundStyle(Signal.ink)
    }
}

/// Keeps a window's title, which a settings TabView otherwise sets to the selected tab's name.
struct WindowTitle: NSViewRepresentable {
    var title: String
    var tick: String
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        let t = title
        DispatchQueue.main.async { v.window?.title = t }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { v.window?.title = t }
    }
}

/// A list on the left, an editor on the right.
struct MasterDetail<Item: Identifiable & Hashable, Detail: View>: View {
    var title: String
    @Binding var items: [Item]
    var name: (Item) -> String
    var make: () -> Item
    @ViewBuilder var detail: (Binding<Item>) -> Detail
    @State private var selection: Item.ID?

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(items) { Text(name($0)).tag($0.id) }
                        .onMove { items.move(fromOffsets: $0, toOffset: $1) }
                }
                HStack {
                    Button { let n = make(); items.append(n); selection = n.id } label: { Image(systemName: "plus") }
                    Button {
                        items.removeAll { $0.id == selection }
                        selection = items.first?.id
                    } label: { Image(systemName: "minus") }.disabled(selection == nil)
                    Spacer()
                }
                .buttonStyle(.borderless).padding(8)
            }
            .frame(minWidth: 180, idealWidth: 200, maxWidth: 260)
            Group {
                if let i = items.firstIndex(where: { $0.id == selection }) {
                    ScrollView { detail($items[i]).padding(16).frame(maxWidth: .infinity, alignment: .leading) }
                } else {
                    Text("Choose \(title.lowercased()) on the left").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 480)
        }
        .onAppear { if selection == nil { selection = items.first?.id } }
    }
}

// MARK: - Looks

struct LooksSettings: View {
    var store = Store.shared
    var body: some View {
        MasterDetail(title: "a look", items: store.showBinding.looks, name: \.name, make: { Look(name: "New Look") }) { $look in
            VStack(alignment: .leading, spacing: 14) {
                TextField("Name", text: $look.name).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                Text("Which layers each screen shows in this look, and the theme it draws slides with.")
                    .foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow {
                        Text("Screen").bold()
                        ForEach(Layer.allCases) { Text($0.title).bold() }
                        Text("Theme").bold()
                    }
                    ForEach(store.show.screens.filter { $0.role == .audience }) { screen in
                        GridRow {
                            Text(screen.name)
                            ForEach(Layer.allCases) { layer in
                                Toggle("", isOn: Binding(get: { look.look(for: screen.id).layers.contains(layer) }, set: { on in
                                    var sl = look.look(for: screen.id)
                                    if on { sl.layers.insert(layer) } else { sl.layers.remove(layer) }
                                    look.screens[screen.id] = sl
                                })).labelsHidden()
                            }
                            Picker("", selection: Binding(get: { look.look(for: screen.id).themeID }, set: { v in
                                var sl = look.look(for: screen.id); sl.themeID = v; look.screens[screen.id] = sl
                            })) {
                                Text("Presentation's own").tag(UUID?.none)
                                ForEach(store.show.themes) { Text($0.name).tag(Optional($0.id)) }
                            }.labelsHidden().frame(width: 180)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Themes

struct ThemesSettings: View {
    var store = Store.shared
    var body: some View {
        MasterDetail(title: "a theme", items: store.showBinding.themes, name: \.name, make: { Theme(name: "New Theme") }) { $t in
            VStack(alignment: .leading, spacing: 12) {
                TextField("Name", text: $t.name).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                CanvasFit(transparent: true) { SlideCanvas(slide: .text("Amazing grace how sweet the sound\nThat saved a wretch like me"), theme: t) }
                    .aspectRatio(16 / 9, contentMode: .fit).frame(maxWidth: 520)
                TextStyleEditor(style: $t.text)
                Text("Text box").font(.headline)
                BoxEditor(box: $t.textBox)
                HStack {
                    ColorPicker("Background", selection: Binding(get: { t.background.color }, set: { t.background = RGBA($0) }))
                    Button("Transparent") { t.background = .clear }
                }
                HStack {
                    Text("Background media: \(t.media?.name ?? "none")")
                    Button("Choose") { if let p = pickFile(), let url = Optional(URL(fileURLWithPath: p)) { t.media = MediaRef.from(url: url) } }
                    if t.media != nil { Button("Remove") { t.media = nil } }
                }
            }
        }
    }

}

struct TextStyleEditor: View {
    @Binding var style: TextStyle
    static let families = NSFontManager.shared.availableFontFamilies

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Font", selection: $style.font) {
                    ForEach(Self.families, id: \.self) { Text($0).tag($0) }
                }.frame(maxWidth: 260)
                Picker("Weight", selection: $style.weight) {
                    ForEach([300, 400, 500, 600, 700, 800, 900], id: \.self) { Text("\($0)").tag($0) }
                }.frame(width: 130)
                Toggle("Italic", isOn: $style.italic)
            }
            HStack {
                Text("Size")
                TextField("", value: $style.size, format: .number).frame(width: 60)
                Slider(value: $style.size, in: 20...200).frame(width: 160)
                ColorPicker("Color", selection: Binding(get: { style.color.color }, set: { style.color = RGBA($0) }))
            }
            HStack {
                Picker("Across", selection: $style.hAlign) {
                    Text("Left").tag(HAlign.leading); Text("Center").tag(HAlign.center); Text("Right").tag(HAlign.trailing)
                }.pickerStyle(.segmented).frame(width: 220)
                Picker("Down", selection: $style.vAlign) {
                    Text("Top").tag(VAlign.top); Text("Middle").tag(VAlign.middle); Text("Bottom").tag(VAlign.bottom)
                }.pickerStyle(.segmented).frame(width: 220)
            }
            HStack {
                Toggle("All caps", isOn: $style.uppercase)
                Toggle("Shadow", isOn: $style.shadow)
                Toggle("Shrink to fit", isOn: $style.shrinkToFit)
                Text("Line spacing")
                TextField("", value: $style.lineSpacing, format: .number).frame(width: 50)
            }
            HStack {
                Text("Outline")
                TextField("", value: $style.outline, format: .number).frame(width: 50)
                ColorPicker("", selection: Binding(get: { style.outlineColor.color }, set: { style.outlineColor = RGBA($0) })).labelsHidden()
            }
        }
    }
}

// MARK: - Stage layouts

struct StageSettings: View {
    var store = Store.shared
    var body: some View {
        MasterDetail(title: "a stage layout", items: store.showBinding.stageLayouts, name: \.name, make: { Defaults.stageLayout() }) { $layout in
            VStack(alignment: .leading, spacing: 12) {
                TextField("Name", text: $layout.name).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                StageLayoutEditor(layout: $layout)
            }
        }
    }
}

struct StagePreview: View {
    var layout: StageLayout
    var body: some View {
        CanvasFit(background: layout.background.color) {
            ZStack(alignment: .topLeading) {
                layout.background.color
                ForEach(layout.items) { item in
                    StageItemView(item: item)
                        .overlay(Rectangle().stroke(Color.gray.opacity(0.4), style: StrokeStyle(lineWidth: 2, dash: [8])))
                        .overlay(alignment: .topLeading) { Text(item.kind.title).font(.system(size: 22)).foregroundStyle(.gray).padding(4) }
                        .frame(width: item.box.w, height: item.box.h)
                        .position(x: item.box.x + item.box.w / 2, y: item.box.y + item.box.h / 2)
                }
            }
        }
    }
}

// MARK: - Macros

struct MacrosSettings: View {
    var store = Store.shared
    @AppStorage("macroToEdit") private var selectedKey = ""
    @State private var search = ""
    @State private var targeted = false

    private var selected: UUID? { UUID(uuidString: selectedKey) ?? store.show.macros.first?.id }

    var body: some View {
        HSplitView {
            list.frame(minWidth: 200, idealWidth: 230, maxWidth: 300)
            Group {
                if let id = selected, let i = store.show.macros.firstIndex(where: { $0.id == id }) {
                    HStack(alignment: .top, spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            editorHeader(store.showBinding.macros[i]).padding(.horizontal, 18).padding(.vertical, 14)
                            Rectangle().fill(Signal.line).frame(height: 1)
                            ScrollView { editor(store.showBinding.macros[i]).padding(18) }
                        }
                        .frame(minWidth: 380, maxWidth: .infinity)
                        Rectangle().fill(Signal.line).frame(width: 1)
                        ScrollView { addPanel(store.showBinding.macros[i]).padding(14) }.frame(width: 250)
                    }
                } else {
                    Text("Make a macro with + on the left").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 640)
        }
    }

    // MARK: The list

    private var list: some View {
        VStack(spacing: 0) {
            TextField("Search macros", text: $search).textFieldStyle(.roundedBorder).padding(8)
            List(selection: Binding(get: { selected }, set: { selectedKey = $0?.uuidString ?? "" })) {
                ForEach(store.show.macros.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { m in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(m.color.color).frame(width: 4, height: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.name).lineLimit(1)
                            Text("\(m.actions.count) step\(m.actions.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tag(m.id)
                }
                .onMove { from, to in if search.isEmpty { store.editShow { $0.macros.move(fromOffsets: from, toOffset: to) } } }
            }
            HStack {
                Button {
                    let m = Macro(name: "New Macro")
                    store.editShow { $0.macros.append(m) }
                    selectedKey = m.id.uuidString
                } label: { Image(systemName: "plus") }.help("New macro")
                Button {
                    guard let id = selected else { return }
                    store.editShow { s in
                        s.macros.removeAll { $0.id == id }
                        for i in s.macroCollections.indices { s.macroCollections[i].items.removeAll { $0 == id } }
                    }
                    selectedKey = store.show.macros.first?.id.uuidString ?? ""
                } label: { Image(systemName: "minus") }.disabled(selected == nil).help("Delete this macro")
                Button {
                    guard let m = store.show.macros.first(where: { $0.id == selected }) else { return }
                    var c = m; c.id = UUID(); c.name = m.name + " copy"
                    store.editShow { $0.macros.append(c) }
                    selectedKey = c.id.uuidString
                } label: { Image(systemName: "plus.square.on.square") }.disabled(selected == nil).help("Duplicate")
                Spacer()
            }
            .buttonStyle(.borderless).padding(8)
        }
    }

    // MARK: One macro

    private func editorHeader(_ m: Binding<Macro>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                TextField("Name", text: m.name).textFieldStyle(.roundedBorder).font(Signal.sans(15, .semibold)).frame(maxWidth: 320)
                ColorPicker("Color", selection: Binding(get: { m.wrappedValue.color.color }, set: { m.wrappedValue.color = RGBA($0) }))
                Spacer()
                Button("Run it now") { Live.shared.perform(.macro(m.wrappedValue.id)) }
            }
            collections(m.wrappedValue.id)
            HStack(spacing: 14) {
                Menu {
                    ForEach(Self.icons, id: \.self) { i in Button { m.wrappedValue.icon = i } label: { Label(i, systemImage: i) } }
                    Divider()
                    Button("No icon") { m.wrappedValue.icon = nil }
                } label: {
                    Label("Icon", systemImage: m.wrappedValue.icon ?? "bolt.fill")
                }
                .fixedSize()
                .help("The icon on its button in Show mode")
                Toggle("A moment of the service", isOn: m.moment).toggleStyle(.checkbox)
                    .help("Worship, Sermon, Walk-out: its button stays lit in Show mode until another moment runs.")
            }
            .font(Signal.sans(12))
        }
    }

    /// Icons for Show mode's macro buttons.
    static let icons = ["bolt.fill", "timer", "megaphone", "music.note", "music.mic", "text.book.closed", "film", "hands.sparkles",
                        "drop", "cup.and.saucer", "door.left.hand.open", "moon", "lightbulb", "figure.wave", "person.wave.2", "exclamationmark.triangle",
                        "heart", "sparkles", "camera", "rectangle.on.rectangle"]

    private func editor(_ m: Binding<Macro>) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Caps("Steps, in order")
                Text(m.wrappedValue.actions.isEmpty ? "Add steps from the list on the right, or drag a timer, overlay, message or look here from the main window."
                     : MacroTile.summary(m.wrappedValue))
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
                ActionListEditor(actions: m.actions)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(targeted ? Signal.accent.opacity(0.12) : .clear))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(targeted ? Signal.accent : Signal.line, style: StrokeStyle(lineWidth: 1, dash: targeted ? [] : [4])))
                    .dropDestination(for: SlideCommand.self) { items, _ in
                        for item in items {
                            m.wrappedValue.actions += item.actions
                            if let media = item.media { m.wrappedValue.actions.append(.playMedia(media)) }
                        }
                        return !items.isEmpty
                    } isTargeted: { targeted = $0 }
            }
        }
    }

    private func collections(_ id: UUID) -> some View {
        HStack(spacing: 6) {
            Text("In").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            if store.show.macroCollections.isEmpty {
                Text("no collections yet").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            }
            ForEach(store.show.macroCollections) { c in
                let on = c.items.contains(id)
                Button {
                    store.editShow { s in
                        guard let j = s.macroCollections.firstIndex(where: { $0.id == c.id }) else { return }
                        if on { s.macroCollections[j].items.removeAll { $0 == id } } else { s.macroCollections[j].items.append(id) }
                    }
                } label: {
                    Text(c.name).font(Signal.sans(11, .semibold))
                        .foregroundStyle(on ? Signal.accent : Signal.inkMuted)
                        .padding(.horizontal, 10).frame(height: 22)
                        .background(Capsule().fill(on ? Signal.accentSoft : Signal.surfaceRaised))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: What can be added

    private func addPanel(_ m: Binding<Macro>) -> some View {
        let add: (Action) -> Void = { m.wrappedValue.actions.append($0) }
        let s = store.show
        return VStack(alignment: .leading, spacing: 12) {
            Caps("Add a step")
            addGroup("Looks", s.looks.map { ("Look \($0.name)", Action.setLook($0.id)) }, add)
            addGroup("Music", s.audioPlaylists.map { ("Play \($0.name)", Action.playAudioPlaylist($0.id)) }
                     + [("Next track", .nextTrack), ("Stop music", .stopAudio)], add)
            addGroup("Clear", [("Clear all", .clearAll), ("Clear to logo", .clearToLogo)] + Layer.allCases.map { ("Clear \($0.title.lowercased())", Action.clear($0)) }, add)
            addGroup("Slides", [("Next slide", .next), ("Previous slide", .previous), ("Next playlist item", .nextItem), ("Previous playlist item", .previousItem)], add)
            addGroup("Overlays", s.props.map { ("Overlay \($0.name)", Action.toggleProp($0.id)) }, add)
            addGroup("Timers", s.timers.flatMap { [("Start \($0.name)", Action.startTimer($0.id)), ("Reset \($0.name)", Action.resetTimer($0.id))] }, add)
            addGroup("Media", [("Pause media", .pauseMedia), ("Resume media", .resumeMedia), ("Hide message", .hideMessage), ("Hide stage message", .hideStageMessage), ("Wait 1 second", .wait(1))], add)
            addGroup("Other macros", s.macros.filter { $0.id != m.wrappedValue.id }.map { ($0.name, Action.macro($0.id)) }, add)
            VStack(alignment: .leading, spacing: 4) {
                Caps("Everything else")
                Text("MIDI, OSC, Lightkey, network and more").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                AddActionMenu(add: add)
            }
        }
    }

    @ViewBuilder private func addGroup(_ title: String, _ items: [(String, Action)], _ add: @escaping (Action) -> Void) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Signal.sans(11, .semibold)).foregroundStyle(Signal.inkMuted)
                ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                    Button { add(it.1) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: CommandChip.icon(for: it.1)).font(.system(size: 10)).foregroundStyle(Signal.accent).frame(width: 14)
                            Text(it.0).font(Signal.sans(12)).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "plus").font(.system(size: 9, weight: .bold)).foregroundStyle(Signal.inkSubtle)
                        }
                        .padding(.horizontal, 6).frame(height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Timers, messages, props

struct ItemsSettings: View {
    var store = Store.shared
    @State private var tab = 0
    var body: some View {
        VStack {
            Picker("", selection: $tab) { Text("Timers").tag(0); Text("Messages").tag(1); Text("Overlays").tag(2) }
                .pickerStyle(.segmented).labelsHidden().frame(width: 320).padding(.top, 8)
            switch tab {
            case 0:
                MasterDetail(title: "a timer", items: store.showBinding.timers, name: \.name, make: { TimerDef(name: "New Timer") }) { $t in
                    Form {
                        TextField("Name", text: $t.name)
                        Picker("Kind", selection: $t.kind) {
                            Text("Countdown").tag(TimerKind.countdown)
                            Text("Count down to a time").tag(TimerKind.countdownToTime)
                            Text("Elapsed").tag(TimerKind.elapsed)
                            Text("Count down to the next service").tag(TimerKind.toNextService)
                        }
                        if t.kind == .toNextService {
                            Text(store.show.serviceTimes.isEmpty ? "Add your service times under General first." : "Counts to the next service time (General > Service times), picked when it starts or resets. Cued up to 20 minutes late, it still counts to that service and runs past zero.")
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if t.kind == .countdown {
                            HStack {
                                TextField("Minutes", value: Binding(get: { t.duration / 60 }, set: { t.duration = $0 * 60 }), format: .number)
                                Text("minutes")
                            }
                        }
                        if t.kind == .countdownToTime { DatePicker("Time", selection: $t.target, displayedComponents: .hourAndMinute) }
                        Toggle("Keep counting past zero", isOn: $t.allowsOverrun)
                        Section("Cues") {
                            if t.cues.isEmpty { Text("None. Ask Claude to add one: at 1:00 left, put up the big countdown slide.").foregroundStyle(.secondary) }
                            ForEach(Array(t.cues.enumerated()), id: \.offset) { i, cue in
                                HStack {
                                    Text("At \(Live.format(seconds: cue.at))\(t.kind == .elapsed ? "" : " left")").bold()
                                    Text(cue.actions.map(\.named).joined(separator: " · ")).foregroundStyle(.secondary).lineLimit(2)
                                    Spacer()
                                    Button(role: .destructive) { t.cues.remove(at: i) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                                }
                            }
                        }
                    }.formStyle(.grouped)
                }
            case 1:
                MasterDetail(title: "a message", items: store.showBinding.messages, name: \.name,
                             make: { MessageDef(name: "New Message", template: "{Name}") }) { $m in
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Name", text: $m.name).textFieldStyle(.roundedBorder)
                        TextField("Text, with {fields} filled in when shown", text: $m.template).textFieldStyle(.roundedBorder)
                        Text("Fields: \(m.tokens.joined(separator: ", ")). A field can start with words already in it: {Message=Owner of a } fills the box with \"Owner of a \" for whoever shows it to finish.").foregroundStyle(.secondary)
                        TextStyleEditor(style: $m.style)
                        BoxEditor(box: $m.box)
                        ColorPicker("Bar color", selection: Binding(get: { m.fill.color }, set: { m.fill = RGBA($0) }))
                    }
                }
            default:
                MasterDetail(title: "a prop", items: store.showBinding.props, name: \.name, make: { Prop(name: "New Prop") }) { $p in
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Name", text: $p.name).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                        HStack(spacing: 8) {
                            Toggle("Clears itself after", isOn: Binding(get: { p.autoClear != nil }, set: { p.autoClear = $0 ? 15 : nil }))
                                .toggleStyle(.checkbox)
                            if p.autoClear != nil {
                                TextField("", value: Binding(get: { p.autoClear ?? 15 }, set: { p.autoClear = max(1, $0) }), format: .number).frame(width: 50)
                                Text("seconds").foregroundStyle(.secondary)
                            }
                        }
                        PropCanvasEditor(prop: $p)
                    }
                }
            }
        }
    }
}

/// A prop on the same canvas as slides: drag, size, snap, and fill boxes with media,
/// another screen's output or the live slide, for multiviews.
struct PropCanvasEditor: View {
    @Binding var prop: Prop
    @State private var selection: Set<UUID> = []
    @State private var snapping = true
    var store = Store.shared

    private var slide: Binding<Slide> {
        Binding(get: { Slide(id: prop.id, elements: prop.elements) }, set: { prop.elements = $0.elements })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CanvasToolbar(slide: slide, selection: $selection, snapping: $snapping, canUndo: false, canRedo: false,
                          undo: {}, redo: {}, previewBuild: nil)
            SlideCanvasEditor(slide: slide, theme: store.defaultTheme, selection: $selection, snapping: snapping)
                .background(Color.black).clipShape(RoundedRectangle(cornerRadius: 6))
                .frame(maxWidth: 760)
            ObjectList(slide: slide, selection: $selection).frame(maxWidth: 760, alignment: .leading)
            if selection.count == 1, let i = prop.elements.firstIndex(where: { selection.contains($0.id) }) {
                let id = prop.elements[i].id
                ObjectInspector(element: $prop.elements[i], theme: store.defaultTheme,
                                onDelete: { prop.elements.removeAll { $0.id == id }; selection = [] },
                                onEditMedia: {}, previewBuild: {})
                    .frame(maxWidth: 760, alignment: .leading)
            }
        }
        .onChange(of: prop.id) { _, _ in selection = [] }
    }
}

// MARK: - General

struct GeneralSettings: View {
    var store = Store.shared
    var body: some View {
        Form {
            Section("Service times") { ServiceTimesEditor() }
            Section("Transitions") {
                ShowTransitions()
            }
            HStack {
                Text("Logo: \(store.show.logo?.name ?? "none")")
                Button("Choose") { if let p = pickFile(), let m = MediaRef.from(url: URL(fileURLWithPath: p)) { store.editShow { $0.logo = m } } }
                if store.show.logo != nil { Button("Remove") { store.editShow { $0.logo = nil } } }
            }
            LabeledContent("Library folder") {
                Button(store.root.path) { NSWorkspace.shared.activateFileViewerSelecting([store.root]) }.buttonStyle(.link)
            }
            Text("Backups and missing media: Library and Backups.").font(.caption).foregroundStyle(.secondary)
            PlanningCenterSettings()
            PraiseChartsSettings()
            Section("About") {
                Text(Notices.text).font(Signal.sans(11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                // The license and notices travel inside the app (Apache 2.0, section 4).
                HStack(spacing: 16) {
                    ForEach(["LICENSE", "NOTICE"], id: \.self) { f in
                        if let url = Bundle.main.url(forResource: f, withExtension: "txt") {
                            Button(f == "LICENSE" ? "License (Apache 2.0)" : "Notices") { NSWorkspace.shared.open(url) }.buttonStyle(.link)
                        }
                    }
                }
            }
            Section("Keys") {
                Text("Right, down or space: next slide. Left or up: previous. F1 clear all, F2 slide, F3 media, F4 overlays, F5 messages, F6 logo. C, V, B, P, T, E, I jump to Chorus, Verse, Bridge, Pre-Chorus, Tag, Ending, Intro. Command up and down change playlist item. Command 1 shows or hides screens.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// When the church meets, for countdowns to the next service.
struct ServiceTimesEditor: View {
    var store = Store.shared
    var body: some View {
        ForEach(store.show.serviceTimes) { t in
            HStack {
                Picker("", selection: Binding(get: { t.weekday }, set: { v in edit(t.id) { $0.weekday = v } })) {
                    ForEach(1...7, id: \.self) { d in Text(Calendar.current.weekdaySymbols[d - 1]).tag(d) }
                }
                .labelsHidden().frame(width: 140)
                DatePicker("", selection: Binding(get: { date(t) }, set: { v in
                    let c = Calendar.current.dateComponents([.hour, .minute], from: v)
                    edit(t.id) { $0.hour = c.hour ?? 10; $0.minute = c.minute ?? 30 }
                }), displayedComponents: .hourAndMinute).labelsHidden()
                Spacer()
                Button(role: .destructive) { store.editShow { $0.serviceTimes.removeAll { $0.id == t.id } } } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
            }
        }
        Button("Add a service time") { store.editShow { $0.serviceTimes.append(ServiceTime()) } }
        Text("A timer set to count down to the next service counts to the nearest of these.").foregroundStyle(.secondary)
    }

    private func date(_ t: ServiceTime) -> Date {
        Calendar.current.date(bySettingHour: t.hour, minute: t.minute, second: 0, of: Date()) ?? Date()
    }

    private func edit(_ id: UUID, _ body: (inout ServiceTime) -> Void) {
        store.editShow { s in if let i = s.serviceTimes.firstIndex(where: { $0.id == id }) { body(&s.serviceTimes[i]) } }
    }
}

/// Planning Center: a Personal Access Token, kept in the keychain.
struct PlanningCenterSettings: View {
    @State private var appID = ""
    @State private var secret = ""
    @State private var status = PlanningCenter.signedIn ? "Connected" : "Not connected"
    @State private var working = false

    var body: some View {
        Section("Planning Center") {
            Text("Make a Personal Access Token at api.planningcenteronline.com/oauth/applications, then paste its Application ID and Secret here. They stay in this Mac's keychain.")
                .font(Signal.sans(12)).foregroundStyle(.secondary)
            TextField("Application ID", text: $appID)
            SecureField("Secret", text: $secret)
            HStack {
                Button("Save and test") {
                    PlanningCenter.save(appID: appID, secret: secret)
                    appID = ""; secret = ""
                    test()
                }
                .disabled(appID.isEmpty || secret.isEmpty)
                if PlanningCenter.signedIn { Button("Test") { test() } }
                Spacer()
                Text(working ? "Checking…" : status).foregroundStyle(.secondary)
            }
        }
    }

    private func test() {
        working = true
        Task { @MainActor in
            do {
                let types = try await PlanningCenter.serviceTypes()
                status = "Connected: " + types.map(\.name).joined(separator: ", ")
            } catch { status = error.localizedDescription }
            working = false
        }
    }
}

/// PraiseCharts: Churchfront's consumer key and secret, then the church signs in once in the browser.
struct PraiseChartsSettings: View {
    @State private var key = ""
    @State private var secret = ""
    @State private var status = PraiseCharts.signedIn ? "Signed in" : "Not signed in"
    @State private var working = false
    @State private var hasConsumer = PraiseCharts.hasConsumer
    @State private var signedIn = PraiseCharts.signedIn

    var body: some View {
        Section("PraiseCharts") {
            Text("Search PraiseCharts, make songs from its lyrics, and put the chords from charts in your PraiseCharts library on your songs. Sign in once; it stays in this Mac's keychain.")
                .font(Signal.sans(12)).foregroundStyle(.secondary)
            if !hasConsumer {
                TextField("Consumer key", text: $key)
                SecureField("Consumer secret", text: $secret)
                Button("Save") {
                    PraiseCharts.saveConsumer(key: key.trimmingCharacters(in: .whitespacesAndNewlines), secret: secret.trimmingCharacters(in: .whitespacesAndNewlines))
                    key = ""; secret = ""; hasConsumer = PraiseCharts.hasConsumer
                }
                .disabled(key.isEmpty || secret.isEmpty)
            }
            HStack {
                Button(signedIn ? "Sign in again" : "Sign in to PraiseCharts") { signIn() }.disabled(!hasConsumer || working)
                if signedIn {
                    Button("Test") { test() }.disabled(working)
                    Button("Sign out") { PraiseCharts.signOut(); signedIn = false; status = "Not signed in" }.disabled(working)
                }
                Spacer()
                Text(working ? "Waiting for PraiseCharts…" : status).foregroundStyle(.secondary)
            }
        }
    }

    private func signIn() {
        working = true
        Task { @MainActor in
            do { status = "Signed in: " + (try await PraiseCharts.signIn()); signedIn = true }
            catch { status = error.localizedDescription }
            working = false
        }
    }

    private func test() {
        working = true
        Task { @MainActor in
            do { status = "Signed in: " + (try await PraiseCharts.accountName()) } catch { status = error.localizedDescription }
            working = false
        }
    }
}

/// Trademark notices, shown in Settings, General.
enum Notices {
    static let text = """
        Churchfront Screens is an independent project by Churchfront. It isn't affiliated with, endorsed by or sponsored by \
        Renewed Vision. ProPresenter is a registered trademark of Renewed Vision, LLC; Churchfront Screens reads its files \
        only so churches can bring their own songs over. NDI is a registered trademark of Vizrt NDI AB. Planning Center, \
        PraiseCharts, MultiTracks, SongSelect and CCLI, YouTube, Facebook, Resi and Blackmagic Design are trademarks of their owners, \
        named here only to say what Churchfront Screens works with. The King James Version text is in the public domain \
        in most countries; in the United Kingdom the Crown holds rights in it.
        """
}

/// Settings points to the Looks, Themes and Stage window.
struct DesignWindowLink: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.3.layers.3d").font(.system(size: 34)).foregroundStyle(Signal.accent)
            Text("Looks, themes and stage layouts have their own window").font(Signal.sans(15, .semibold))
            Text("Keep it open beside the main window: switch between them, drag a theme onto a look's screen, and drag a stage layout onto a slide.")
                .multilineTextAlignment(.center).foregroundStyle(Signal.inkMuted).frame(maxWidth: 420)
            PrimaryButton(title: "Open Looks, Themes and Stage", icon: "macwindow") { DesignWindow.open() }.fixedSize()
            Text("Shift-Command-L").font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
