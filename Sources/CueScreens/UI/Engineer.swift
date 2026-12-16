import SwiftUI
import AVFoundation

// Engineer mode is the patch bay: every physical and network port, what it is connected to, and
// whether signal is there. Screens, looks and canvases are made in Programmer; here a screen gets a port.

struct EngineerWorkspace: View {
    @Bindable var ui = UIState.shared
    var store = Store.shared
    var deckLink = DeckLinkOutputs.shared

    var body: some View {
        HStack(spacing: 0) {
            PageNav(title: "Setup", footnote: "App settings (library, account, connections) stay in Settings.") {
                ForEach(UIState.EngineerPage.allCases) { p in
                    let st = status(p)
                    Button { ui.engineerPage = p } label: {
                        HStack(spacing: 10) {
                            Circle().fill(st.tone == .off ? .clear : (st.tone == .warn ? Signal.warning : Signal.success))
                                .overlay(Circle().stroke(st.tone == .off ? Signal.lineStrong : .clear))
                                .frame(width: 8, height: 8)
                            Text(p.rawValue).font(Signal.sans(13, ui.engineerPage == p ? .semibold : .regular))
                            Spacer(minLength: 4)
                            Text(st.note).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
                        }
                        .foregroundStyle(ui.engineerPage == p ? Signal.accent : Signal.ink)
                        .padding(.horizontal, 8).frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(ui.engineerPage == p ? Signal.accentSoft : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Group {
                switch ui.engineerPage {
                case .videoOut: VideoOutPage()
                case .videoIn: VideoInPage()
                case .audio: AudioPage()
                case .midi: MIDIPage()
                case .network: NetworkPage()
                case .sync: SyncPage()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Signal.bg)
        }
    }

    /// Each page's dot and a word or two beside it in the menu.
    private func status(_ p: UIState.EngineerPage) -> (note: String, tone: StatusChip.Tone) {
        let c = store.show.control
        switch p {
        case .videoOut:
            let n = store.show.screens.filter { $0.enabled && $0.output != .none }.count
            return ("\(n) on", n > 0 ? .good : .off)
        case .videoIn:
            return (Broadcast.shared.enabled ? "stream on" : "inputs", Broadcast.shared.enabled ? .good : .off)
        case .audio:
            let out = AudioOutput.shared
            if out.missing { return ("not connected", .warn) }
            return (out.chosenName.lowercased().contains("dante") ? "Dante" : (out.chosenName.isEmpty ? "Mac" : "set"), .good)
        case .midi:
            return (c.midiEnabled ? "listening" : "off", c.midiEnabled ? .good : .off)
        case .network:
            let on = NetworkPage.list.filter { (ControlServices.shared.status[$0.key] ?? "").lowercased().hasPrefix("listening") || ($0.key == "Sync" && c.syncEnabled) }.count
            return ("\(on) on", c.remotePassword.isEmpty ? .warn : (on > 0 ? .good : .off))
        case .sync:
            let any = c.followPlayback || c.midiSectionsEnabled || c.guideEnabled || c.vocalEnabled
            return (any ? "following" : "off", any ? .good : .off)
        }
    }

    private func embedded<Content: View>(eyebrow: String, title: String, subtitle: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(eyebrow: "Setup", title: title, subtitle: subtitle).padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 4)
            content().environment(\.embeddedPage, true)
        }
    }
}

/// Words for an output target, shared by Engineer and Programmer's screen inspector.
@MainActor
enum EngineerText {
    static func output(_ t: OutputTarget) -> String {
        let d = DeckLinkOutputs.shared
        switch t {
        case .none: return "Not patched"
        case .window: return "A window on this Mac"
        case .display(let s): return "Display: " + (DisplayInfo.find(s)?.name ?? "\(DisplayInfo.name(of: s)) (not connected)")
        case .decklink(let i, let mode, let key): return "SDI · \(d.name(i)) · \(mode)" + (key ? " · fill and key" : "")
        case .decklinkFillKey(let f, let k, let mode): return "SDI · fill \(d.name(f)), key \(d.name(k)) · \(mode)"
        case .ndi(let name, let alpha): return "NDI · \(name)" + (alpha ? " with alpha" : "")
        case .decklinkGroup(let tiles): return "SDI · " + tiles.map { d.name($0.device) }.joined(separator: " + ")
        }
    }
}

// MARK: - Video out

struct VideoOutPage: View {
    var store = Store.shared
    var deckLink = DeckLinkOutputs.shared
    @State private var pick: Port?
    @State private var allSettings = false
    @State private var unpatching: ScreenConfig?

    enum Port: Hashable { case deck(Int), screen(UUID) }

    /// One row: a port and what feeds it.
    struct Row: Identifiable {
        var id: Port
        var kind: String
        var name: String
        var label: String
        var feeds: [(ScreenConfig, String)]
        var format: String
        var status: (String, StatusChip.Tone)
    }

    private var deckRows: [Row] {
        let indices = Set(deckLink.devices.map(\.index)).union(store.show.screens.flatMap { s -> [Int] in
            switch s.output {
            case .decklink(let d, _, _): [d]
            case .decklinkFillKey(let f, let k, _): [f, k]
            case .decklinkGroup(let t): t.map(\.device)
            default: []
            }
        })
        return indices.sorted().map { i in
            var feeds: [(ScreenConfig, String)] = []
            var format = ""
            // A screen keyed on the card sends its key out of the paired port: two along on a Duo 2 or Quad 2.
            for s in store.show.screens {
                if case .decklink(let d, let m, true) = s.output, d % 4 < 2, d + 2 == i, !store.show.screens.contains(where: { DeckLinkOutputs.uses($0.output, i) }) {
                    feeds.append((s, "key, from the card's keyer")); format = m
                }
            }
            for s in store.show.screens where DeckLinkOutputs.uses(s.output, i) {
                switch s.output {
                case .decklink(_, let m, let k): feeds.append((s, k ? "fill" : "")); format = m
                case .decklinkFillKey(let f, _, let m): feeds.append((s, f == i ? "fill" : "key")); format = m
                case .decklinkGroup(let tiles):
                    if let t = tiles.first(where: { $0.device == i }) { feeds.append((s, "x \(t.x) w \(t.w)")); format = t.mode }
                default: break
                }
            }
            let running = feeds.contains { deckLink.running[$0.0.id] != nil }
            let status: (String, StatusChip.Tone) = feeds.isEmpty ? ("Free", .off) : (running ? ("Sending", .good) : (feeds.allSatisfy { !$0.0.enabled } ? ("Screen off", .off) : ("Idle", .warn)))
            let connected = deckLink.devices.contains { $0.index == i }
            return Row(id: .deck(i), kind: "SDI", name: "DeckLink \(i)", label: connected ? deckLink.name(i) : "Not found on this Mac",
                       feeds: feeds, format: format, status: connected ? status : ("Missing", .bad))
        }
    }

    private var otherRows: [Row] {
        store.show.screens.compactMap { s in
            switch s.output {
            case .ndi(let name, let alpha):
                return Row(id: .screen(s.id), kind: "NDI", name: name, label: alpha ? "NDI send, with alpha" : "NDI send",
                           feeds: [(s, "")], format: "\(s.width) × \(s.height)", status: s.enabled ? ("Sending", .good) : ("Screen off", .off))
            case .display(let d):
                let found = DisplayInfo.find(d) != nil
                return Row(id: .screen(s.id), kind: "HDMI", name: DisplayInfo.find(d)?.name ?? DisplayInfo.name(of: d), label: "Display",
                           feeds: [(s, "")], format: "\(s.width) × \(s.height)", status: found ? (s.enabled ? ("On", .good) : ("Screen off", .off)) : ("Not connected", .bad))
            case .window:
                return Row(id: .screen(s.id), kind: "Window", name: "Window", label: "A window on this Mac", feeds: [(s, "")], format: "\(s.width) × \(s.height)", status: ("On", .good))
            default: return nil
            }
        }
    }

    private var unpatched: [ScreenConfig] { store.show.screens.filter { $0.output == .none } }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    PageHeader(eyebrow: "Setup", title: "Video out", subtitle: "Every output port and the screen that feeds it. Patches go to the room at once.") {
                        Button("All screen settings…") { allSettings = true }
                    }
                    HStack(spacing: 10) {
                        let sending = (deckRows + otherRows).filter { $0.status.1 == .good }.count
                        StatTile(label: "Sending", value: "\(sending)", unit: "ports", note: formats, tone: sending > 0 ? .good : nil)
                        StatTile(label: "Free", value: "\(deckRows.filter { $0.feeds.isEmpty }.count)", unit: "SDI ports",
                                 note: deckRows.filter { $0.feeds.isEmpty }.map(\.name).joined(separator: ", ").ifEmpty("None"))
                        StatTile(label: "Not patched", value: "\(unpatched.count)", unit: "screens", note: unpatched.map { $0.name + ($0.enabled ? "" : " (off)") }.joined(separator: ", ").ifEmpty("Every screen has a port"),
                                 tone: unpatched.contains(where: \.enabled) ? .warn : nil)
                        StatTile(label: "Hardware", value: "\(cardCount)", unit: cardCount == 1 ? "card" : "cards", note: deckLink.available ? "Desktop Video ok" : (deckLink.lastError ?? "No Blackmagic card found"))
                    }
                    if !deckRows.isEmpty { cards }
                    if !deckLink.available && deckLink.devices.isEmpty {
                        Notice(tone: .warning, title: "No Blackmagic card found", text: deckLink.lastError ?? "Install Blackmagic Desktop Video and connect the card. Displays and NDI still work.")
                    }
                    KitPanel(title: "Ports", padded: false) {
                        VStack(spacing: 0) {
                            header
                            if !deckRows.isEmpty { groupLabel("Blackmagic SDI", note: "\(deckLink.devices.count) found") }
                            ForEach(deckRows) { row($0) }
                            if !otherRows.isEmpty { groupLabel("Displays, NDI and windows", note: nil) }
                            ForEach(otherRows) { row($0) }
                        }
                    }
                    if !unpatched.isEmpty {
                        HStack(spacing: 8) {
                            Text("NOT PATCHED").font(Signal.sans(11, .bold)).tracking(1).foregroundStyle(Signal.warning)
                            ForEach(unpatched) { s in
                                Text(s.name + (s.enabled ? "" : " (off)")).font(Signal.sans(12))
                                    .foregroundStyle(s.enabled ? Signal.ink : Signal.inkSubtle)
                                    .padding(.horizontal, 10).frame(height: 24)
                                    .overlay(RoundedRectangle(cornerRadius: Signal.rSM).strokeBorder(s.enabled ? Signal.warning : Signal.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                            }
                            Text("Pick a free port and patch a screen to it.").font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle)
                        }
                    }
                }
                .padding(20)
            }
            PortInspector(row: (deckRows + otherRows).first { $0.id == pick }, unpatching: $unpatching)
        }
        .onAppear { deckLink.refreshDevices() }
        .sheet(isPresented: $allSettings) {
            VStack(spacing: 0) {
                HStack { PageHeader(eyebrow: "Video out", title: "All screen settings"); Button("Done") { allSettings = false }.keyboardShortcut(.defaultAction) }
                    .padding(20)
                Hairline()
                ScreenSetupView().environment(\.embeddedPage, true)
            }
            .frame(width: 980, height: 720)
            .background(Signal.bg)
        }
        .confirmationDialog("Unpatch \(unpatching?.name ?? "this screen")?", isPresented: Binding(get: { unpatching != nil }, set: { if !$0 { unpatching = nil } })) {
            Button("Unpatch", role: .destructive) {
                if let id = unpatching?.id { store.editShow { s in if let i = s.screens.firstIndex(where: { $0.id == id }) { s.screens[i].output = .none } }; OutputWindows.shared.sync() }
                unpatching = nil
            }
        } message: { Text("Its port goes black straight away. You can patch it again here.") }
    }

    private var formats: String {
        let f = Set(deckRows.filter { !$0.feeds.isEmpty }.map(\.format)).sorted()
        return f.isEmpty ? "Nothing sending" : (f.count == 1 ? "All at \(f[0])" : f.joined(separator: ", "))
    }
    private var cardCount: Int { max(1, Int(ceil(Double((deckRows.map { portIndex($0.id) }.max() ?? 0) + 1) / 4))) }
    private func portIndex(_ p: Port) -> Int { if case .deck(let i) = p { return i }; return 0 }

    /// The Blackmagic ports as jacks, four to a card (Duo 2, Quad 2), coloured by what they're doing.
    private var cards: some View {
        KitPanel(title: "The cards on this Mac", note: "Click a jack to pick its port") {
            HStack(alignment: .top, spacing: 14) {
                ForEach(0..<cardCount, id: \.self) { card in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Card \(card + 1)").font(Signal.sans(12, .bold))
                            Spacer()
                            Text("ports \(card * 4)–\(card * 4 + 3)").font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle)
                        }
                        HStack(spacing: 12) {
                            ForEach(deckRows.filter { portIndex($0.id) / 4 == card }) { r in jack(r) }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.bg))
                    .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(Signal.line))
                }
            }
        }
    }

    private func jack(_ r: Row) -> some View {
        let on = pick == r.id
        let free = r.feeds.isEmpty
        let tint: Color = on ? Signal.accent : (free ? Signal.lineStrong : (r.status.1 == .good ? Signal.success : (r.status.1 == .bad ? Signal.danger : Signal.warning)))
        return Button { pick = r.id } label: {
            VStack(spacing: 5) {
                ZStack {
                    Circle().strokeBorder(tint, style: StrokeStyle(lineWidth: 2, dash: free ? [3, 3] : []))
                    Circle().fill(free ? Signal.line : tint).frame(width: 10, height: 10)
                }
                .frame(width: 30, height: 30)
                .background(Circle().fill(on ? Signal.accentSoft : .clear).padding(-4))
                Text(String(portIndex(r.id))).font(Signal.mono(10)).foregroundStyle(Signal.inkMuted)
                Text(free ? "Free" : r.feeds.map { $0.0.name }.first ?? "").font(Signal.sans(10)).foregroundStyle(free ? Signal.inkSubtle : Signal.ink)
                    .lineLimit(2).multilineTextAlignment(.center).frame(width: 66)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(r.name + (free ? ", free" : ": " + r.feeds.map { $0.0.name }.joined(separator: ", ")))
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("PORT").frame(maxWidth: .infinity, alignment: .leading)
            Text("NOW").frame(width: 56, alignment: .leading)
            Text("FED BY").frame(maxWidth: .infinity, alignment: .leading)
            Text("FORMAT").frame(width: 110, alignment: .leading)
            Text("SIGNAL").frame(width: 100, alignment: .leading)
        }
        .font(Signal.sans(10, .bold)).tracking(1).foregroundStyle(Signal.inkSubtle)
        .padding(.horizontal, 14).frame(height: 32)
        .overlay(alignment: .bottom) { Hairline() }
    }

    private func groupLabel(_ title: String, note: String?) -> some View {
        HStack(spacing: 10) {
            SectionLabel(title)
            if let note { Text(note).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle) }
            Spacer()
        }
        .padding(.horizontal, 14).frame(height: 30)
        .background(Signal.bg)
        .overlay(alignment: .bottom) { Hairline() }
    }

    private func row(_ r: Row) -> some View {
        Button { pick = r.id } label: {
            HStack(spacing: 12) {
                HStack(spacing: 10) {
                    KindTag(r.kind)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(r.name).font(Signal.sans(13, .semibold)).lineLimit(1)
                        Text(r.label).font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // What the port is sending, small.
                Group {
                    if let s = r.feeds.first?.0 {
                        ScreenComposite(screenID: s.id).aspectRatio(16 / 9, contentMode: .fit)
                    } else { Signal.surfaceSunken }
                }
                .frame(width: 52, height: 29).background(Signal.surfaceSunken)
                .clipShape(RoundedRectangle(cornerRadius: 3)).overlay(RoundedRectangle(cornerRadius: 3).stroke(Signal.line))
                .frame(width: 56, alignment: .leading)
                HStack(spacing: 6) {
                    if r.feeds.isEmpty {
                        Text("Free").font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle)
                            .padding(.horizontal, 9).frame(height: 24)
                            .overlay(RoundedRectangle(cornerRadius: Signal.rSM).strokeBorder(Signal.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    }
                    ForEach(Array(r.feeds.enumerated()), id: \.offset) { _, f in
                        Text(f.0.name + (f.1.isEmpty ? "" : ", \(f.1)")).font(Signal.sans(12, .semibold)).lineLimit(1)
                            .padding(.horizontal, 9).frame(height: 24)
                            .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceRaised))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(r.format).font(Signal.mono(11)).foregroundStyle(Signal.inkMuted).frame(width: 110, alignment: .leading)
                StatusChip(r.status.0, r.status.1).frame(width: 100, alignment: .leading)
            }
            .listRow(selected: pick == r.id)
        }
        .buttonStyle(.plain)
    }
}

/// The picked port: what feeds it, and patching a screen to it.
struct PortInspector: View {
    var row: VideoOutPage.Row?
    @Binding var unpatching: ScreenConfig?
    var store = Store.shared
    var live = Live.shared

    var body: some View {
        InspectorColumn {
            if let row {
                InspectorTitle(eyebrow: row.kind + " port", title: row.name)
                if let s = row.feeds.first?.0 {
                    ScreenComposite(screenID: s.id)
                        .aspectRatio(CGFloat(s.width) / CGFloat(max(1, s.height)), contentMode: .fit)
                        .background(Signal.surfaceSunken)
                        .clipShape(RoundedRectangle(cornerRadius: Signal.rMD))
                        .overlay(alignment: .bottomLeading) { Text("What \(s.name) shows now").font(Signal.sans(10, .semibold)).padding(5).background(Signal.bg.opacity(0.8)).padding(6) }
                }
                VStack(alignment: .leading, spacing: 10) {
                    FieldRow("Label") { Text(row.label) }
                    FieldRow("Format") { Text(row.format.isEmpty ? "None" : row.format).font(Signal.mono(12)) }
                    FieldRow("Signal") { StatusChip(row.status.0, row.status.1) }
                }
                if let s = row.feeds.first?.0 {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel("Test this port", trailing: TestPatterns.shared.active[s.id].map { "\($0.title) on" })
                        HStack(spacing: 6) {
                            ForEach(TestPatterns.Kind.allCases.prefix(4), id: \.self) { k in
                                Button(k.title) { TestPatterns.shared.set(s.id, TestPatterns.shared.active[s.id] == k ? nil : k) }.controlSize(.small)
                            }
                            if TestPatterns.shared.active[s.id] != nil { Button("Off") { TestPatterns.shared.set(s.id, nil) }.controlSize(.small) }
                        }
                        Text("A pattern goes out on \(s.name)'s ports in place of the picture until you turn it off.")
                            .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel("Fed by")
                    if row.feeds.isEmpty { Text("Nothing. Patch a screen to this port.").font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle) }
                    ForEach(Array(row.feeds.enumerated()), id: \.offset) { _, f in
                        HStack(spacing: 8) {
                            Text(f.0.name).font(Signal.sans(13, .semibold))
                            if !f.1.isEmpty { Text(f.1).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle) }
                            Spacer()
                            Button("Unpatch") { unpatching = f.0 }.buttonStyle(.borderless).font(Signal.sans(12))
                        }
                    }
                    if case .deck(let i) = row.id {
                        Menu("Patch a screen to DeckLink \(i)") {
                            ForEach(store.show.screens) { s in
                                Button(s.name + (s.output == .none ? "" : " (moves from \(EngineerText.output(s.output)))")) { patch(s.id, deck: i) }
                            }
                        }
                        .fixedSize()
                        Text("Fill and key pairs and screens split across several ports are set under All screen settings.")
                            .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                EmptyNote(text: "Pick a port to see what feeds it and to patch a screen to it.")
            }
        }
    }

    private func patch(_ id: UUID, deck i: Int) {
        store.editShow { s in
            guard let k = s.screens.firstIndex(where: { $0.id == id }) else { return }
            var mode = "1080p5994"
            if case .decklink(_, let m, _) = s.screens[k].output { mode = m }
            s.screens[k].output = .decklink(device: i, mode: mode, keyer: false)
        }
        OutputWindows.shared.sync()
    }
}

extension String {
    /// This string, or the fallback when it's empty.
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
