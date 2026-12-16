import SwiftUI
import AppKit

/// Screen Setup: which display or Blackmagic output each screen goes to.
/// Nothing is sent anywhere until a screen is given an output here.
struct ScreenSetupView: View {
    var store = Store.shared
    var live = Live.shared
    var deckLink = DeckLinkOutputs.shared
    @State private var displays = DisplayInfo.all()
    @State private var tick = 0
    @State private var showHidden = false
    @State private var keyHelp = false
    @Environment(\.embeddedPage) private var embedded

    // Video Outputs: what's going where first, then each screen in the order it sits in the
    // room, then the canvases, then the hardware (displays and Blackmagic connectors) at the bottom.
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !embedded { header }
                statusNotice
                screenList
                canvasList
                devices
            }
            .padding(embedded ? 20 : 32)
            .frame(maxWidth: 980, alignment: .leading)
        }
        .background(Signal.bg)
        .foregroundStyle(Signal.ink)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displays = DisplayInfo.all()
        }
        .onAppear { displays = DisplayInfo.all(); deckLink.refreshDevices() }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Caps("System", color: Signal.accent)
                Text("VIDEO OUTPUTS").font(Signal.title).tracking(-0.28)
            }
            Spacer()
            PillButton(title: "Identify displays", height: Signal.controlMD) { OutputWindows.shared.identify() }
            Menu {
                ForEach(store.show.screens.filter(\.enabled)) { sc in
                    Menu(sc.name) {
                        ForEach(TestPatterns.Kind.allCases, id: \.self) { k in
                            Button { TestPatterns.shared.set(sc.id, k) } label: {
                                if TestPatterns.shared.active[sc.id] == k { Label(k.title, systemImage: "checkmark") } else { Text(k.title) }
                            }
                        }
                        Divider()
                        Button("Off") { TestPatterns.shared.set(sc.id, nil) }
                    }
                }
                Divider()
                Button("All screens: grid") { for sc in store.show.screens where sc.enabled && sc.role == .audience { TestPatterns.shared.set(sc.id, .grid) } }
                Button("All off") { TestPatterns.shared.clear() }.disabled(TestPatterns.shared.active.isEmpty)
            } label: {
                Text(TestPatterns.shared.active.isEmpty ? "Test patterns" : "Test patterns (\(TestPatterns.shared.active.count) on)")
            }
            .fixedSize()
            .help("A grid, color bars, a gray ramp or the screen's name on a screen, over everything it shows, to line up projectors and walls")
            SignalSwitch(label: "Outputs", isOn: Binding(get: { live.showScreens }, set: { v in
                live.showScreens = v
                OutputWindows.shared.sync()
            }))
        }
    }

    private var presentationScreens: [ScreenConfig] { store.show.screens.filter { $0.role == .audience && $0.enabled } }

    @ViewBuilder private var statusNotice: some View {
        let live = presentationScreens.filter { $0.output != .none }
        if live.isEmpty {
            Notice(tone: .accent, title: "Choose your presentation screen",
                   text: "Nothing is sent to a display until you choose one. Click a display below and pick Front Screens, or send it to a Blackmagic output.")
        } else if !self.live.showScreens {
            Notice(tone: .warning, title: "Outputs are off",
                   text: "Your screens are set up but hidden. Turn Outputs on, or press Command 1.")
        } else {
            // Every enabled screen with an output, the stage included, one line each.
            let all = roomOrder(store.show.screens.filter { $0.enabled && $0.output != .none })
            VStack(alignment: .leading, spacing: 6) {
                ForEach(all) { s in
                    HStack(spacing: 10) {
                        Circle().fill(deckLinkProblem(s) ? Signal.warning : Signal.success).frame(width: 7, height: 7)
                        Text(s.name).font(Signal.sans(13, .semibold)).frame(width: 150, alignment: .leading).lineLimit(1)
                        Text(outputLabel(s.output)).font(Signal.mono(12)).foregroundStyle(Signal.inkMuted).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
                Text("Command 1 hides or shows every output.").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).padding(.top, 2)
            }
            .padding(.vertical, 12).padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.successSoft))
        }
    }

    /// A Blackmagic screen whose output hasn't opened.
    private func deckLinkProblem(_ s: ScreenConfig) -> Bool {
        switch s.output {
        case .decklink, .decklinkFillKey, .decklinkGroup: return deckLink.builtWithSDK && deckLink.running[s.id] == nil
        default: return false
        }
    }

    /// The order screens sit in the room: presentation screens on a canvas left to right, other
    /// presentation screens, stage screens, then the feeds for switchers and the network (fill and
    /// key, NDI). Ties keep the order they were added in.
    func roomOrder(_ screens: [ScreenConfig]) -> [ScreenConfig] {
        func rank(_ s: ScreenConfig) -> (Int, Double) {
            switch s.output {
            case .decklink(_, _, true), .decklinkFillKey, .ndi: return (3, 0)
            default: break
            }
            if s.role == .stage { return (2, 0) }
            if s.canvasID != nil { return (0, s.canvasPart?.x ?? 0) }
            return (1, 0)
        }
        return screens.enumerated().sorted { a, b in
            let (ra, rb) = (rank(a.element), rank(b.element))
            return ra.0 != rb.0 ? ra.0 < rb.0 : (ra.1 != rb.1 ? ra.1 < rb.1 : a.offset < b.offset)
        }.map(\.element)
    }

    // MARK: Canvases

    /// Content across several screens: a canvas plays one picture and each screen on it shows its part.
    private var canvasList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Caps("Canvases")
                Spacer()
                PillButton(title: "Add a canvas", height: Signal.controlSM) {
                    store.show.canvases.append(MediaCanvas(name: "Canvas \(store.show.canvases.count + 1)"))
                    store.showChanged()
                }
            }
            if store.show.canvases.isEmpty {
                Text("A canvas is one picture stretched across several screens (LED walls side by side, blended projectors), or a screen's own media apart from the rest. Add one, then choose it for each screen below.")
                    .font(Signal.bodySm).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(store.show.canvases.enumerated()), id: \.element.id) { i, c in
                HStack(spacing: 10) {
                    TextField("Name", text: Binding(get: { store.show.canvases.indices.contains(i) ? store.show.canvases[i].name : "" },
                                                    set: { if store.show.canvases.indices.contains(i) { store.show.canvases[i].name = $0; store.showChanged() } }))
                        .frame(width: 180)
                    TextField("Width", value: Binding(get: { store.show.canvases.indices.contains(i) ? store.show.canvases[i].width : 1920 },
                                                      set: { if store.show.canvases.indices.contains(i) { store.show.canvases[i].width = max(16, $0); store.showChanged() } }),
                              format: .number.grouping(.never)).frame(width: 70)
                    Text("×").foregroundStyle(Signal.inkSubtle)
                    TextField("Height", value: Binding(get: { store.show.canvases.indices.contains(i) ? store.show.canvases[i].height : 1080 },
                                                       set: { if store.show.canvases.indices.contains(i) { store.show.canvases[i].height = max(16, $0); store.showChanged() } }),
                              format: .number.grouping(.never)).frame(width: 70)
                    Toggle("Follows the main media", isOn: Binding(get: { store.show.canvases.indices.contains(i) ? store.show.canvases[i].followsMain : true },
                                                                  set: { if store.show.canvases.indices.contains(i) { store.show.canvases[i].followsMain = $0; store.showChanged() } }))
                        .toggleStyle(.checkbox)
                        .help("With no media of its own, the canvas shows the main media layer stretched across it.")
                    Toggle("Span across its screens", isOn: Binding(get: { store.show.canvases.indices.contains(i) ? store.show.canvases[i].spans : true },
                                                                   set: { if store.show.canvases.indices.contains(i) { Live.shared.perform(.spanCanvas(canvas: store.show.canvases[i].id, on: $0)) } }))
                        .toggleStyle(.checkbox)
                        .help("Off: each screen on this canvas shows its own media, as if it weren't on a canvas. Live command: span <canvas> on|off|toggle.")
                    Spacer()
                    let on = store.show.screens.filter { $0.canvasID == c.id }.count
                    Text(on == 0 ? "no screens" : "\(on) screen\(on == 1 ? "" : "s")").font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle)
                    Button("Split across its screens") { split(c.id) }.buttonStyle(.link).disabled(on == 0)
                        .help("Gives each screen on this canvas an equal slice, left to right, in the order they are listed.")
                    Button(role: .destructive) {
                        for k in store.show.screens.indices where store.show.screens[k].canvasID == c.id { store.show.screens[k].canvasID = nil; store.show.screens[k].canvasPart = nil }
                        store.show.canvases.removeAll { $0.id == c.id }; store.showChanged()
                    } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surface))
                CanvasMap(canvas: c, screens: store.show.screens.filter { $0.canvasID == c.id }).frame(height: 90)
            }
        }
    }

    private func split(_ id: UUID) {
        let idx = store.show.screens.indices.filter { store.show.screens[$0].canvasID == id }
        for (n, k) in idx.enumerated() { store.show.screens[k].canvasPart = .slice(n, of: idx.count) }
        store.showChanged()
    }

    // MARK: Devices: the hardware, below the screens that use it

    private var devices: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Caps("Devices")
                Text("The displays and video outputs on this Mac. Click one to send a screen to it.")
                    .font(Signal.bodySm).foregroundStyle(Signal.inkSubtle)
            }
            arrangement
            blackmagic
        }
    }

    // MARK: Display arrangement

    private var arrangement: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Displays").font(Signal.sans(13, .semibold)).foregroundStyle(Signal.inkMuted)
            GeometryReader { geo in
                let union = displays.reduce(CGRect.null) { $0.union($1.frame) }
                let scale = union.isNull ? 1 : min((geo.size.width - 2) / union.width, (geo.size.height - 2) / union.height)
                let offsetX = (geo.size.width - union.width * scale) / 2
                ZStack(alignment: .topLeading) {
                    ForEach(displays) { d in
                        let r = CGRect(x: (d.frame.minX - union.minX) * scale + offsetX,
                                       y: (union.maxY - d.frame.maxY) * scale,     // AppKit's y runs up
                                       width: d.frame.width * scale, height: d.frame.height * scale)
                        displayTile(d)
                            .frame(width: max(40, r.width - 6), height: max(30, r.height - 6))
                            .position(x: r.midX, y: r.midY)
                    }
                }
            }
            .frame(height: 150)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surfaceSunken))
            .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(Signal.line))
            Text("Click a display to choose what it shows. Displays are arranged as they are in System Settings, Displays.")
                .font(Signal.bodySm).foregroundStyle(Signal.inkSubtle)
            // Identical displays can come up swapped after a restart.
            ForEach(Array(DisplayCheck.swappable.enumerated()), id: \.offset) { _, pair in
                let (d1, s1, d2, s2) = pair
                Notice(tone: .warning, title: "\(d1.name) \(d1.number) and \(d2.number) are the same model",
                       text: "The Mac can swap identical displays when it starts. Click Identify to see which is which. If \(s1.name) and \(s2.name) are the wrong way round, click Swap.")
                HStack(spacing: 8) {
                    PillButton(title: "Identify") { OutputWindows.shared.identify() }
                    PillButton(title: "Swap \(s1.name) and \(s2.name)") { DisplayCheck.swap(s1.id, s2.id) }
                }
                .help("\(d1.name) \(d1.number) shows \(s1.name); \(d2.name) \(d2.number) shows \(s2.name)")
            }
        }
    }

    private func screens(on d: DisplayInfo) -> [ScreenConfig] {
        store.show.screens.filter { if case .display(let s) = $0.output { return DisplayInfo.find(s)?.id == d.id }; return false }
    }

    private func displayTile(_ d: DisplayInfo) -> some View {
        let assigned = screens(on: d)
        let isOperator = d.id == OutputWindows.operatorDisplay?.id
        return Menu {
            ForEach(store.show.screens) { s in
                Button((assigned.contains(s) ? "✓ " : "") + "Show \(s.name) here") { assign(s.id, to: d) }
            }
            Divider()
            Button("Don't use this display") {
                for s in assigned { setOutput(s.id, .none) }
            }
            .disabled(assigned.isEmpty)
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: Signal.rSM)
                    .fill(assigned.isEmpty ? Signal.surface : Signal.surfaceRaised)
                RoundedRectangle(cornerRadius: Signal.rSM)
                    .stroke(assigned.isEmpty ? Signal.line : Signal.success, lineWidth: assigned.isEmpty ? 1 : 2)
                VStack(spacing: 6) {
                    Text("\(d.number)").font(Signal.sans(28, .bold)).foregroundStyle(Signal.inkSubtle)
                    Text(d.name).font(Signal.sans(13, .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    Text(verbatim: "\(Int(d.pixels.width)) × \(Int(d.pixels.height))").font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle)
                    HStack(spacing: 4) {
                        if isOperator { Badge(text: "Operator") }
                        ForEach(assigned) { Badge(text: $0.name, tone: .success, dot: true) }
                    }
                }
                .padding(8)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }

    // MARK: Blackmagic

    private var blackmagic: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Blackmagic outputs").font(Signal.sans(13, .semibold)).foregroundStyle(Signal.inkMuted)
                Button { keyHelp.toggle() } label: {
                    Image(systemName: "questionmark.circle").foregroundStyle(Signal.inkSubtle)
                }
                .buttonStyle(.plain).help("Lower thirds into a switcher")
                .popover(isPresented: $keyHelp, arrowEdge: .bottom) {
                    Text("Lower thirds into a switcher: give the screen a look with only the slide and overlay layers and a lower third theme, then send it as fill and key. A card with a keyer (Fill + key) puts fill on its first connector and key on its second, frame locked. Without one, send the fill to one output and the key to the next. On an ATEM, use a luma key with Pre Multiplied on.")
                        .font(Signal.bodySm).frame(width: 360).fixedSize(horizontal: false, vertical: true).padding(14)
                }
            }
            if !deckLink.builtWithSDK {
                Notice(tone: .neutral, title: "Blackmagic output is not set up on this Mac",
                       text: "Install Blackmagic Desktop Video, and build Churchfront Screens with the Desktop Video SDK (see Vendor/DeckLinkSDK/README.md). Then DeckLink and UltraStudio outputs appear here.")
            } else if deckLink.devices.isEmpty {
                Notice(tone: .neutral, title: "No Blackmagic devices found",
                       text: "Connect a DeckLink or UltraStudio and make sure Desktop Video sees it. " + (deckLink.lastError ?? ""))
            } else {
                // The card doesn't say which connector a hardware keyer sends its key on, so say it in words.
                ForEach(store.show.screens.filter { s in s.enabled && { if case .decklink(_, _, true) = s.output { return true }; return false }() }) { s in
                    if case .decklink(let d, _, _) = s.output {
                        Text("\(s.name) uses \(deckLink.name(d))'s keyer: its key comes out of the connector paired with it. Leave that one free.")
                            .font(Signal.bodySm).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let e = deckLink.lastError { Text(e).font(Signal.bodySm).foregroundStyle(Signal.warning) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                    ForEach(deckLink.devices, id: \.index) { dev in
                        let assigned = store.show.screens.filter { DeckLinkOutputs.uses($0.output, dev.index) }
                        Menu {
                            ForEach(store.show.screens) { s in
                                Button("Send \(s.name) here") { setOutput(s.id, .decklink(device: dev.index, mode: "1080p2997", keyer: false)) }
                                if dev.supportsKeying {
                                    Button("Send \(s.name) here, fill and key") { setOutput(s.id, .decklink(device: dev.index, mode: "1080p2997", keyer: true)) }
                                }
                                if let partner = deckLink.devices.first(where: { $0.index == dev.index + 1 }) {
                                    Button("Send \(s.name) fill here, key on \(partner.name)") {
                                        setOutput(s.id, .decklinkFillKey(fill: dev.index, key: partner.index, mode: "1080p2997"))
                                    }
                                }
                            }
                            if let p = dev.keyingProfile {
                                Divider()
                                Button("Switch the card to its keying profile (\(p))…") { switchProfile(dev) }
                            }
                            Divider()
                            Button("Don't use this output") { for s in assigned { setOutput(s.id, .none) } }.disabled(assigned.isEmpty)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "rectangle.connected.to.line.below").foregroundStyle(Signal.inkSubtle)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(dev.name).font(Signal.sans(13, .semibold))
                                    HStack(spacing: 4) {
                                        if dev.supportsKeying { Badge(text: "Fill + key") }
                                        else if dev.keyingProfile != nil { Badge(text: "Keyer in another profile") }
                                        ForEach(assigned) { Badge(text: $0.name, tone: .success, dot: true) }
                                        if assigned.isEmpty { Text("Free").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle) }
                                    }
                                }
                                Spacer()
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surface))
                            .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(assigned.isEmpty ? Signal.line : Signal.success))
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    }
                }
            }
        }
    }

    // MARK: Screens

    private var screenList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Caps("Screens")
                Spacer()
                PillButton(title: "Add presentation screen") {
                    store.editShow { $0.screens.append(ScreenConfig(name: "Screen \($0.screens.count + 1)", role: .audience)) }
                }
                PillButton(title: "Add stage screen") {
                    store.editShow { s in
                        var sc = ScreenConfig(name: "Stage \(s.screens.filter { $0.role == .stage }.count + 1)", role: .stage)
                        sc.stageLayoutID = s.stageLayouts.first?.id
                        s.screens.append(sc)
                    }
                }
            }
            // On screens in the order they sit in the room; turned-off ones folded away below.
            let on = roomOrder(store.show.screens.filter(\.enabled)).map(\.id)
            let off = store.show.screens.filter { !$0.enabled }.map(\.id)
            VStack(spacing: 12) {
                ForEach(on, id: \.self) { id in screenCard(id) }
            }
            if !off.isEmpty {
                DisclosureGroup(isExpanded: $showHidden) {
                    VStack(spacing: 12) {
                        ForEach(off, id: \.self) { id in screenCard(id) }
                    }
                    .padding(.top, 8)
                } label: {
                    Text("Turned off (\(off.count)): " + store.show.screens.filter { !$0.enabled }.map(\.name).joined(separator: ", "))
                        .font(Signal.sans(12, .semibold)).foregroundStyle(Signal.inkMuted)
                }
            }
        }
    }

    @ViewBuilder private func screenCard(_ id: UUID) -> some View {
        if let i = store.show.screens.firstIndex(where: { $0.id == id }) {
            ScreenRow(screen: store.showBinding.screens[i], displays: displays, onAssign: { assign(id, to: $0) }, onDelete: {
                store.editShow { $0.screens.removeAll { $0.id == id } }
            })
            .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surface))
            .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(Signal.line))
        }
    }

    // MARK: Assigning

    private func assign(_ screenID: UUID, to d: DisplayInfo) {
        if d.id == OutputWindows.operatorDisplay?.id {
            let a = NSAlert()
            a.messageText = "Use the screen you're working on?"
            a.informativeText = "\(d.name) is where Churchfront Screens is open. The output will cover it. Press Command 1 at any time to hide every output."
            a.addButton(withTitle: "Use this display")
            a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        // One screen per display: whatever was there moves off.
        store.editShow { s in
            for i in s.screens.indices {
                if case .display(let stored) = s.screens[i].output, DisplayInfo.find(stored)?.id == d.id, s.screens[i].id != screenID {
                    s.screens[i].output = .none
                }
            }
            if let i = s.screens.firstIndex(where: { $0.id == screenID }) {
                s.screens[i].output = d.target
                s.screens[i].width = Int(d.pixels.width)
                s.screens[i].height = Int(d.pixels.height)
                s.screens[i].enabled = true
            }
        }
        if !live.showScreens { live.showScreens = true }
        OutputWindows.shared.sync()
    }

    private func switchProfile(_ dev: DeckLinkDevice) {
        let a = NSAlert()
        a.messageText = "Switch \(dev.name) to \(dev.keyingProfile ?? "its keying profile")?"
        a.informativeText = "This changes the card's profile for every app on this Mac, the same as Desktop Video Setup does. Its connectors pair up for fill and key, so the outputs are numbered again: check each screen's output afterwards. Close other apps using the card first."
        a.addButton(withTitle: "Switch profile")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        deckLink.useKeyingProfile(dev.index)
    }

    private func setOutput(_ id: UUID, _ t: OutputTarget) {
        store.editShow { s in if let i = s.screens.firstIndex(where: { $0.id == id }) { s.screens[i].output = t } }
        OutputWindows.shared.sync()
    }

    func outputLabel(_ t: OutputTarget) -> String {
        switch t {
        case .none: "nothing"
        case .window: "a window on this Mac"
        case .display(let s): DisplayInfo.find(s)?.name ?? "\(DisplayInfo.name(of: s)) (not connected)"
        case .decklink(let i, let mode, let key):
            (deckLink.devices.first { $0.index == i }?.name ?? "Blackmagic \(i + 1)") + " \(mode)" + (key ? ", fill and key" : "")
        case .decklinkFillKey(let f, let k, let mode):
            "fill on \(deckLink.name(f)), key on \(deckLink.name(k)) \(mode)"
        case .ndi(let name, let alpha): "NDI as \"\(NDIOutputs.prefix)\(name)\"" + (alpha ? " with alpha" : "")
        case .decklinkGroup(let t): t.map { deckLink.name($0.device) }.joined(separator: " + ")
        }
    }
}

struct ScreenRow: View {
    @Binding var screen: ScreenConfig
    var displays: [DisplayInfo]
    var onAssign: (DisplayInfo) -> Void
    var onDelete: () -> Void
    var store = Store.shared
    var deckLink = DeckLinkOutputs.shared

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ScreenComposite(screenID: screen.id)
                .aspectRatio(CGFloat(screen.width) / CGFloat(max(1, screen.height)), contentMode: .fit)
                .frame(width: 160)
                .clipShape(RoundedRectangle(cornerRadius: Signal.rSM))
                .overlay(RoundedRectangle(cornerRadius: Signal.rSM).stroke(Signal.line))
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    TextField("Name", text: $screen.name).textFieldStyle(.plain).font(Signal.subheading)
                    Badge(text: roleTitle, tone: screen.role == .stage ? .neutral : .accent)
                    Spacer()
                    SignalSwitch(label: "On", isOn: $screen.enabled)
                    Button(role: .destructive, action: onDelete) { Image(systemName: "trash").foregroundStyle(Signal.inkSubtle) }
                        .buttonStyle(.plain).help("Remove this screen")
                }
                HStack(spacing: 8) {
                    Text("OUTPUT").font(Signal.label).tracking(12 * 0.09).foregroundStyle(Signal.inkMuted).frame(width: 70, alignment: .leading)
                    Menu(currentLabel) {
                        Button("None") { screen.output = .none }
                        Section("Displays") {
                            ForEach(displays) { d in Button("\(d.number). \(d.name)") { onAssign(d) } }
                        }
                        if !deckLink.devices.isEmpty {
                            Section("Blackmagic") {
                                ForEach(deckLink.devices, id: \.index) { dev in
                                    Button(dev.name) { screen.output = .decklink(device: dev.index, mode: mode, keyer: false) }
                                    if dev.supportsKeying {
                                        Button("\(dev.name), fill and key") { screen.output = .decklink(device: dev.index, mode: mode, keyer: true) }
                                    }
                                }
                            }
                            if deckLink.devices.count > 1 {
                                Button("Split across outputs (LED walls)") {
                                    screen.output = .decklinkGroup(tiles: DeckLinkTile.split(width: screen.width, height: screen.height,
                                                                                             devices: deckLink.devices.prefix(2).map(\.index), mode: mode))
                                }
                                Menu("Fill and key on two outputs") {
                                    ForEach(deckLink.devices, id: \.index) { f in
                                        Menu("Fill on \(f.name)") {
                                            ForEach(deckLink.devices.filter { $0.index != f.index }, id: \.index) { k in
                                                Button("Key on \(k.name)") { screen.output = .decklinkFillKey(fill: f.index, key: k.index, mode: mode) }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        Section("NDI (to the network)") {
                            Button("NDI") { screen.output = .ndi(name: screen.name, alpha: false) }
                            Button("NDI with alpha (lower thirds into vMix, OBS)") { screen.output = .ndi(name: screen.name, alpha: true) }
                        }
                        Section("On this Mac") { Button("Window on this Mac") { screen.output = .window } }
                    }
                    .fixedSize()
                }
                if case .decklink(let d, let m, let k) = screen.output {
                    HStack(spacing: 8) {
                        Text("FORMAT").font(Signal.label).tracking(12 * 0.09).foregroundStyle(Signal.inkMuted).frame(width: 70, alignment: .leading)
                        Picker("", selection: Binding(get: { m }, set: { screen.output = .decklink(device: d, mode: $0, keyer: k) })) {
                            ForEach(DeckLinkOutputs.modes, id: \.self) { Text(DeckLinkOutputs.modeTitle($0)).tag($0) }
                        }.labelsHidden().fixedSize()
                        if let status = deckLink.running[screen.id] { Text(status).font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle) }
                    }
                }
                if case .decklinkFillKey(let f, let k, let m) = screen.output {
                    HStack(spacing: 8) {
                        Text("FORMAT").font(Signal.label).tracking(12 * 0.09).foregroundStyle(Signal.inkMuted).frame(width: 70, alignment: .leading)
                        Picker("", selection: Binding(get: { m }, set: { screen.output = .decklinkFillKey(fill: f, key: k, mode: $0) })) {
                            ForEach(DeckLinkOutputs.modes, id: \.self) { Text(DeckLinkOutputs.modeTitle($0)).tag($0) }
                        }.labelsHidden().fixedSize()
                        Button("Swap fill and key") { screen.output = .decklinkFillKey(fill: k, key: f, mode: m) }.buttonStyle(.link)
                        if let status = deckLink.running[screen.id] { Text(status).font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle) }
                    }
                }
                if case .decklinkGroup = screen.output {
                    OutputGroupEditor(screen: $screen, deckLink: deckLink)
                }
                if case .ndi(let n, let a) = screen.output {
                    HStack(spacing: 8) {
                        Text("NDI NAME").font(Signal.label).tracking(12 * 0.09).foregroundStyle(Signal.inkMuted).frame(width: 70, alignment: .leading)
                        TextField("", text: Binding(get: { n }, set: { screen.output = .ndi(name: $0, alpha: a) })).frame(width: 180)
                        Toggle("Alpha", isOn: Binding(get: { a }, set: { screen.output = .ndi(name: n, alpha: $0) })).toggleStyle(.checkbox)
                        Text(NDIFeed.runtime == nil ? "NDI isn't installed on this Mac" : "Appears as \"\(NDIOutputs.prefix)\(n)\"")
                            .font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle)
                        // NDI's license asks for a link to ndi.video wherever NDI is offered.
                        Link("NDI® at ndi.video", destination: URL(string: "https://ndi.video")!)
                            .font(Signal.mono(11))
                    }
                }
                // Every screen goes to CueLights on this Mac unless turned off here.
                HStack(spacing: 8) {
                    Text("CHURCHFRONT LIGHTS").font(Signal.label).tracking(12 * 0.09).foregroundStyle(Signal.inkMuted).lineLimit(2).minimumScaleFactor(0.6).frame(width: 70, alignment: .leading)
                    Picker("", selection: Binding(get: { screen.lightsShare == "words" || screen.lightsShare == "off" ? screen.lightsShare! : "" },
                                                  set: { screen.lightsShare = $0.isEmpty ? nil : $0 })) {
                        Text("Full picture").tag("")
                        Text("Words only").tag("words")
                        Text("Not shared").tag("off")
                    }.labelsHidden().fixedSize()
                    Text(screen.lightsShare == "off" ? "Churchfront Lights on this Mac won't see this screen (another Mac: NDI)" : "Churchfront Lights on this Mac shows it as \"\(screen.name)\"")
                        .font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle)
                }
                if screen.role == .audience {
                    HStack(spacing: 8) {
                        Text("CANVAS").font(Signal.label).tracking(12 * 0.09).foregroundStyle(Signal.inkMuted).frame(width: 70, alignment: .leading)
                        Picker("", selection: Binding(get: { screen.canvasID }, set: { screen.canvasID = $0; if $0 == nil { screen.canvasPart = nil } })) {
                            Text("Its own picture").tag(UUID?.none)
                            ForEach(store.show.canvases) { Text("\($0.name) (\($0.sizeText))").tag(Optional($0.id)) }
                        }.labelsHidden().fixedSize()
                        if screen.canvasID != nil {
                            let p = screen.canvasPart ?? CanvasPart()
                            Text("Part").font(Signal.bodySm).foregroundStyle(Signal.inkSubtle)
                            ForEach([("X", \CanvasPart.x), ("Y", \CanvasPart.y), ("W", \CanvasPart.w), ("H", \CanvasPart.h)], id: \.0) { label, kp in
                                Text(label).font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle)
                                TextField("", value: Binding(get: { (p[keyPath: kp] * 100).rounded() / 100 },
                                                             set: { var q = screen.canvasPart ?? CanvasPart(); q[keyPath: kp] = max(0, min(1, $0)); screen.canvasPart = q }),
                                          format: .number.precision(.fractionLength(0...3))).frame(width: 52)
                            }
                        }
                    }
                    ShapeEditor(shape: $screen.shape)
                }
                if screen.role == .stage {
                    HStack(spacing: 8) {
                        Text("LAYOUT").font(Signal.label).tracking(12 * 0.09).foregroundStyle(Signal.inkMuted).frame(width: 70, alignment: .leading)
                        Picker("", selection: $screen.stageLayoutID) {
                            ForEach(store.show.stageLayouts) { Text($0.name).tag(Optional($0.id)) }
                        }.labelsHidden().fixedSize()
                    }
                }
                if case .display(let s) = screen.output, DisplayInfo.find(s) == nil {
                    Text("\(DisplayInfo.name(of: s)) isn't connected. This screen comes back on its own when it is.")
                        .font(Signal.bodySm).foregroundStyle(Signal.warning)
                }
            }
        }
        .padding(16)
        .onChange(of: screen.output) { OutputWindows.shared.sync() }
        .onChange(of: screen.enabled) { OutputWindows.shared.sync() }
    }

    private var mode: String {
        if case .decklink(_, let m, _) = screen.output { return m }
        if case .decklinkFillKey(_, _, let m) = screen.output { return m }
        if case .decklinkGroup(let t) = screen.output, let m = t.first?.mode { return m }
        return "1080p2997"
    }

    /// A fill and key or NDI feed is for a switcher or the stream, not the room.
    private var roleTitle: String {
        if screen.role == .stage { return "Stage" }
        switch screen.output {
        case .decklink(_, _, true), .decklinkFillKey: return "Switcher feed"
        case .ndi: return "Network feed"
        default: return "Presentation"
        }
    }

    private var currentLabel: String {
        switch screen.output {
        case .none: "None"
        case .window: "Window on this Mac"
        case .display(let s): DisplayInfo.find(s).map { "\($0.number). \($0.name)" } ?? "\(DisplayInfo.name(of: s)) (not connected)"
        case .decklink(let i, _, let k): (deckLink.devices.first { $0.index == i }?.name ?? "Blackmagic \(i + 1)") + (k ? ", fill and key" : "")
        case .decklinkFillKey(let f, let k, _): "Fill \(deckLink.name(f)), key \(deckLink.name(k))"
        case .ndi(let name, let alpha): "NDI: \(name)" + (alpha ? ", alpha" : "")
        case .decklinkGroup(let t): "Split across \(t.count) outputs"
        }
    }
}

/// Signal's Notice: a full tinted block with an icon, calm words.
struct Notice: View {
    enum Tone { case accent, success, warning, danger, neutral }
    var tone: Tone
    var title: String
    var text: String
    var body: some View {
        let (icon, color, wash): (String, Color, Color) = {
            switch tone {
            case .accent: ("info.circle", Signal.accent, Signal.accentSoft)
            case .success: ("checkmark.circle", Signal.success, Signal.successSoft)
            case .warning: ("exclamationmark.circle", Signal.warning, Signal.warningSoft)
            case .danger: ("xmark.octagon", Signal.danger, Signal.dangerSoft)
            case .neutral: ("info.circle", Signal.inkSubtle, Signal.surface)
            }
        }()
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 16)).foregroundStyle(color).frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Signal.sans(14, .semibold))
                Text(text).font(Signal.body).foregroundStyle(Signal.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12).padding(.horizontal, 16)
        .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(wash))
    }
}


/// A screen's shape: which part of the canvas it shows,
/// edge blends for overlapping projectors, rounded corners and a mask image.
struct ShapeEditor: View {
    @Binding var shape: ScreenShape?
    @State private var open = false

    private var s: ScreenShape { shape ?? ScreenShape() }
    private func set(_ body: (inout ScreenShape) -> Void) {
        var v = s; body(&v); shape = v.isPlain ? nil : v
        OutputWindows.shared.sync(force: true)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Shows").foregroundStyle(Signal.inkMuted)
                    Menu(regionLabel) {
                        Button("The whole picture") { set { $0.region = nil; $0.blendLeft = 0; $0.blendRight = 0 } }
                        Divider()
                        Button("Left of two projectors") { split(left: true) }
                        Button("Right of two projectors") { split(left: false) }
                        Divider()
                        Button("A custom part") { set { $0.region = $0.region ?? Box(x: 0, y: 0, w: 1920, h: 1080) } }
                    }
                    .fixedSize()
                    Text("Overlap").foregroundStyle(Signal.inkMuted)
                    TextField("", value: Binding(get: { overlap }, set: { overlap = $0 }), format: .number).frame(width: 50)
                    Text("px").foregroundStyle(Signal.inkSubtle)
                }
                if s.region != nil {
                    BoxEditor(box: Binding(get: { s.region ?? Box(x: 0, y: 0, w: 1920, h: 1080) }, set: { v in set { $0.region = v } }))
                }
                HStack(spacing: 8) {
                    Text("Edge blend").foregroundStyle(Signal.inkMuted)
                    num("Left", \.blendLeft); num("Right", \.blendRight); num("Top", \.blendTop); num("Bottom", \.blendBottom)
                    num("Gamma", \.gamma)
                }
                HStack(spacing: 8) {
                    Text("Corners").foregroundStyle(Signal.inkMuted)
                    num("Radius", \.cornerRadius)
                    Text("Mask").foregroundStyle(Signal.inkMuted)
                    Button(s.maskPath.map { ($0 as NSString).lastPathComponent } ?? "Choose image") {
                        let p = NSOpenPanel(); p.allowedContentTypes = [.png, .image]
                        if p.runModal() == .OK, let u = p.url { set { $0.maskPath = u.path } }
                    }
                    if s.maskPath != nil { Button("Remove") { set { $0.maskPath = nil } }.buttonStyle(.link) }
                }
                Text("For an LED wall, a mask image shows the picture where it's white and hides it where it's black or clear. Edge blends fade each projector's overlap so the two add up to even light.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
            }
            .font(Signal.bodySm)
            .padding(.top, 6)
        } label: {
            Text(shape == nil ? "SHAPE: whole picture" : "SHAPE: " + regionLabel + (s.needsMask ? ", masked" : ""))
                .font(Signal.label).tracking(12 * 0.09).foregroundStyle(Signal.inkMuted)
        }
    }

    @AppStorage("screens.blendOverlap") private var overlap = 240.0

    /// Two projectors side by side: each shows a little over half the
    /// canvas, and the shared middle fades across the overlap.
    private func split(left: Bool) {
        let o = max(0, min(960, overlap))
        let w = 960 + o / 2
        let fade = o * 1920 / w                 // the overlap, in this screen's picture
        set {
            $0.region = Box(x: left ? 0 : 1920 - w, y: (1080 - w * 9 / 16) / 2, w: w, h: w * 9 / 16)
            $0.blendLeft = left ? 0 : fade
            $0.blendRight = left ? fade : 0
        }
    }

    private var regionLabel: String {
        guard let r = s.region else { return "The whole picture" }
        if r.x == 0 && r.w < 1920 { return "Left of two" }
        if abs(r.x + r.w - 1920) < 0.5 && r.x > 0 { return "Right of two" }
        return "A custom part"
    }

    private func num(_ label: String, _ kp: WritableKeyPath<ScreenShape, Double>) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(Signal.inkSubtle)
            TextField("", value: Binding(get: { s[keyPath: kp] }, set: { v in set { $0[keyPath: kp] = max(0, v) } }),
                      format: .number.precision(.fractionLength(0...1))).frame(width: 50)
        }
    }
}


/// A canvas drawn to its shape, with the part each screen shows outlined and named, so a wrong slice is obvious.
struct CanvasMap: View {
    var canvas: MediaCanvas
    var screens: [ScreenConfig]
    var body: some View {
        GeometryReader { g in
            let a = CGFloat(canvas.aspect)
            let w = min(g.size.width, g.size.height * a), h = w / a
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 3).fill(Signal.surfaceSunken).frame(width: w, height: h)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Signal.line))
                ForEach(screens) { s in
                    let p = s.canvasPart ?? CanvasPart()
                    Rectangle().fill(Signal.accent.opacity(0.12))
                        .overlay(Rectangle().stroke(Signal.accent, lineWidth: 1))
                        .overlay(Text(s.name).font(Signal.mono(10)).foregroundStyle(Signal.ink).lineLimit(1).padding(3), alignment: .topLeading)
                        .frame(width: max(2, w * p.w), height: max(2, h * p.h))
                        .offset(x: w * p.x, y: h * p.y)
                }
            }
            .frame(width: w, height: h)
        }
    }
}

/// A screen split across several Blackmagic outputs. Each part is a region of the screen, sent at its own
/// size in the top left corner of its output's signal (an LED wall's processor reads each half from there).
struct OutputGroupEditor: View {
    @Binding var screen: ScreenConfig
    var deckLink: DeckLinkOutputs

    private var tiles: [DeckLinkTile] {
        if case .decklinkGroup(let t) = screen.output { return t }
        return []
    }
    private func set(_ t: [DeckLinkTile]) { screen.output = .decklinkGroup(tiles: t) }
    private func field(_ i: Int, _ kp: WritableKeyPath<DeckLinkTile, Int>) -> Binding<Int> {
        Binding(get: { tiles.indices.contains(i) ? tiles[i][keyPath: kp] : 0 },
                set: { v in var t = tiles; if t.indices.contains(i) { t[i][keyPath: kp] = max(0, v); set(t) } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(tiles.indices), id: \.self) { i in
                HStack(spacing: 6) {
                    Text("PART \(i + 1)").font(Signal.label).tracking(12 * 0.09).foregroundStyle(Signal.inkMuted).frame(width: 70, alignment: .leading)
                    Picker("", selection: field(i, \.device)) {
                        ForEach(deckLink.devices, id: \.index) { Text($0.name).tag($0.index) }
                    }.labelsHidden().fixedSize()
                    Picker("", selection: Binding(get: { tiles[i].mode }, set: { v in var t = tiles; t[i].mode = v; set(t) })) {
                        ForEach(DeckLinkOutputs.modes, id: \.self) { Text(DeckLinkOutputs.modeTitle($0)).tag($0) }
                    }.labelsHidden().fixedSize()
                    Group {
                        Text("x"); TextField("", value: field(i, \.x), format: .number).frame(width: 52)
                        Text("y"); TextField("", value: field(i, \.y), format: .number).frame(width: 52)
                        Text("w"); TextField("", value: field(i, \.w), format: .number).frame(width: 52)
                        Text("h"); TextField("", value: field(i, \.h), format: .number).frame(width: 52)
                    }.font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle)
                    Button { var t = tiles; t.remove(at: i); t.isEmpty ? (screen.output = .none) : set(t) } label: {
                        Image(systemName: "minus.circle").foregroundStyle(Signal.inkSubtle)
                    }.buttonStyle(.plain).help("Remove this part")
                }
            }
            HStack(spacing: 12) {
                Button("Add output") {
                    let used = Set(tiles.map(\.device))
                    let next = deckLink.devices.first { !used.contains($0.index) }?.index ?? 0
                    set(tiles + [DeckLinkTile(device: next, mode: tiles.last?.mode ?? "1080p5994", x: 0, y: 0, w: screen.width, h: screen.height)])
                }.buttonStyle(.link)
                Button("Split \(screen.width) × \(screen.height) evenly across them") {
                    set(DeckLinkTile.split(width: screen.width, height: screen.height, devices: tiles.map(\.device), mode: tiles.first?.mode ?? "1080p5994"))
                }.buttonStyle(.link)
            }.padding(.leading, 78)
            if let status = deckLink.running[screen.id] {
                Text(status).font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle).padding(.leading, 78)
            }
        }
    }
}
