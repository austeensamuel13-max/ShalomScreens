import SwiftUI
import AVFoundation

// Broadcast mode, for churches where this Mac is the live stream encoder: a camera, capture card or
// switcher comes in, the stream screen's look puts the graphics over it, and it goes out by RTMP to one or
// more destinations, with a copy recorded here. Off by default (Engineer, Video in); a church with its own
// encoder sends the Alpha Key to its switcher instead.

struct BroadcastWorkspace: View {
    @Bindable var ui = UIState.shared
    var b = Broadcast.shared

    var body: some View {
        HStack(spacing: 0) {
            PageNav(title: "Stream", footnote: b.enabled ? nil : "Stream is off on this Mac. Turn it on in Setup, Video in.") {
                NavRow(icon: "dot.radiowaves.left.and.right", title: "Live", selected: ui.broadcastPage == .live) { ui.broadcastPage = .live }
                NavRow(icon: "slider.horizontal.3", title: "Setup", selected: ui.broadcastPage == .setup) { ui.broadcastPage = .setup }
                NavRow(icon: "film", title: "Recordings", selected: false) { revealRecordings() }
            }
            Group {
                if !b.enabled {
                    VStack(alignment: .leading, spacing: 14) {
                        PageHeader(eyebrow: "Stream", title: "Off on this Mac",
                                   subtitle: "Turn it on when this Mac should encode the live stream itself. With a dedicated encoder, leave it off and send the Alpha Key to your switcher.")
                        Button("Turn on Stream") { b.enabled = true; ui.broadcastPage = .setup }
                        Spacer()
                    }
                    .padding(20)
                } else if ui.broadcastPage == .live {
                    BroadcastLivePage()
                } else {
                    BroadcastSetupPage()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Signal.bg)
        }
    }

    private func revealRecordings() {
        let dir = LibraryLocation.recordingsFolder
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }
}

// MARK: - Live

struct BroadcastLivePage: View {
    var b = Broadcast.shared
    var store = Store.shared
    var live = Live.shared
    @State private var error: String?
    @State private var confirmEnd = false

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PageHeader(eyebrow: "Stream", title: "Live", subtitle: subtitle) {
                        Tally(state: b.streaming ? .program : .off, label: b.streaming ? "On air · \(elapsed(b.streamStarted))" : "Off air")
                    }
                    if let s = b.streamScreen {
                        ScreenComposite(screenID: s.id)
                            .aspectRatio(16 / 9, contentMode: .fit)
                            .frame(maxWidth: 900)
                            .background(Signal.surfaceSunken)
                            .clipShape(RoundedRectangle(cornerRadius: Signal.rMD))
                            .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(b.streaming ? Signal.program : Signal.line, lineWidth: b.streaming ? 2 : 1))
                        Text("The stream: \(b.input?.name ?? "no input") with \(s.name)'s look over it (\(store.currentLook.name)).")
                            .font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle)
                    } else {
                        KitPanel {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Pick the stream screen and its input first.").font(Signal.sans(13))
                                Button("Open setup") { UIState.shared.broadcastPage = .setup }
                            }
                        }
                    }
                    if let error { Notice(tone: .danger, title: "The stream stopped", text: error) }
                    else if let e = b.lastError { Notice(tone: .warning, title: "Last stream problem", text: e) }
                }
                .padding(20)
            }
            InspectorColumn {
                HStack(spacing: 8) {
                    if b.streaming {
                        Button { confirmEnd = true } label: {
                            Text("END BROADCAST").font(Signal.sans(12, .bold)).tracking(1).frame(maxWidth: .infinity).frame(height: 40)
                                .foregroundStyle(Signal.danger)
                                .overlay(RoundedRectangle(cornerRadius: Signal.rSM).stroke(Signal.danger))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    } else {
                        PrimaryButton(title: "Go live", icon: "dot.radiowaves.left.and.right", height: Signal.controlLG) { goLive() }
                            .frame(maxWidth: .infinity)
                    }
                    PillButton(title: b.recording ? "Stop recording" : "Record", active: b.recording, height: Signal.controlLG) {
                        do { b.recording ? b.stopRecording() : try b.startRecording(); error = nil } catch { self.error = error.localizedDescription }
                    }
                }
                HStack(spacing: 8) {
                    stat("Bitrate", b.streaming ? String(format: "%.1f Mbps", b.outKbps / 1000) : "–", note: b.streaming ? "target \(b.bitrateKbps / 1000) Mbps" : "off air")
                    stat("Dropped", b.streaming ? "\(b.encoderDrops + b.framesDropped)" : "–", note: "frames")
                    stat("Recording", b.recording ? elapsed(b.recordStarted) : "–", note: b.recording ? "to Movies" : "off")
                }
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel("Destinations")
                    ForEach(Broadcast.Destination.allCases) { d in
                        let on = b.destinations.contains(d)
                        HStack(spacing: 10) {
                            Circle().fill(b.streaming && on ? Signal.program : .clear)
                                .overlay(Circle().stroke(b.streaming && on ? .clear : Signal.lineStrong))
                                .frame(width: 9, height: 9)
                            Text(d.rawValue).font(Signal.sans(13, .semibold))
                            Spacer()
                            Text(!on ? "Off" : (b.streaming ? "Sending" : (b.hasKey(d) ? "Ready" : "Needs a key"))).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                        }
                        .frame(height: 26)
                    }
                }
                graphics
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel("Stream sound", trailing: b.audioDeviceID.flatMap { id in Broadcast.audioDevices.first { $0.uniqueID == id }?.localizedName } ?? "None")
                    LevelMeter(levels: b.inputLevels).frame(height: 12)
                    Text("The meter moves while live or recording.").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                }
            }
        }
        .confirmationDialog("End the broadcast?", isPresented: $confirmEnd) {
            Button("End broadcast", role: .destructive) { b.stopStreaming() }
        } message: { Text("Every destination stops. The recording keeps going until you stop it.") }
    }

    private var subtitle: String {
        b.streaming ? "Sending to " + b.destinations.map(\.rawValue).sorted().joined(separator: " and ") + "." : "Ready when you are. Go live sends to every destination that's on."
    }

    /// What's on the stream: the words, and each overlay with a button to put it up or take it down.
    @ViewBuilder private var graphics: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Graphics on the stream")
            if let s = b.streamScreen {
                let look = store.currentLook
                let li = store.show.looks.firstIndex { $0.id == look.id }
                Toggle("Slide words follow the slides", isOn: Binding(get: { look.look(for: s.id).layers.contains(.slide) }, set: { on in
                    guard let li else { return }
                    store.editShow { sh in
                        var sl = sh.looks[li].look(for: s.id)
                        if on { sl.layers.insert(.slide) } else { sl.layers.remove(.slide) }
                        sh.looks[li].screens[s.id] = sl
                    }
                }))
                .toggleStyle(.switch).controlSize(.small).font(Signal.sans(12))
            }
            if store.show.props.isEmpty {
                Text("No overlays yet. Make lower thirds and a logo bug as overlays in Edit.").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            }
            ForEach(store.show.props) { p in
                let up = live.props.contains(p.id)
                HStack(spacing: 10) {
                    Text(p.name).font(Signal.sans(13, .semibold)).lineLimit(1)
                    Spacer()
                    Button(up ? "Clear" : "Take") { live.perform(.toggleProp(p.id), source: "broadcast") }.controlSize(.small)
                }
                .padding(.horizontal, 10).frame(height: 36)
                .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(up ? Signal.accentSoft : Signal.surfaceRaised))
                .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(up ? Signal.accent : .clear))
            }
        }
    }

    private func stat(_ label: String, _ value: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased()).font(Signal.sans(9, .bold)).tracking(1.2).foregroundStyle(Signal.inkSubtle)
            Text(value).font(Signal.mono(16)).lineLimit(1).minimumScaleFactor(0.7)
            Text(note).font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surfaceRaised))
    }

    private func goLive() {
        do { try b.startStreaming(); error = nil } catch { self.error = error.localizedDescription }
    }

    private func elapsed(_ t: Date?) -> String {
        guard let t else { return "0:00" }
        _ = live.now
        return Live.format(seconds: Date().timeIntervalSince(t))
    }
}

// MARK: - Setup

struct BroadcastSetupPage: View {
    var b = Broadcast.shared
    var store = Store.shared
    @State private var cameras: [AVCaptureDevice] = []
    @State private var ndi: [String] = []
    @State private var keys: [Broadcast.Destination: String] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeader(eyebrow: "Stream", title: "Setup",
                           subtitle: "This Mac is the encoder: an input comes in, the stream screen's look puts graphics over it, and it goes out by RTMP.") {
                    Tally(state: b.streaming ? .program : (ready ? .preview : .off), label: b.streaming ? "On air" : (ready ? "Ready" : "Not ready"))
                }
                flow
                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 16) { inputPanel; destinationsPanel }
                    VStack(spacing: 16) { encoderPanel; soundPanel }
                }
            }
            .padding(20)
        }
        .onAppear {
            cameras = CameraFeed.devices()
            ndi = NDIFeed.runtime == nil ? [] : NDIFeed.shared.sources()
        }
    }

    private var ready: Bool { b.streamScreen != nil && b.input != nil && (try? b.targets())?.isEmpty == false }

    private var flow: some View {
        HStack(spacing: 8) {
            flowCard("1 · In", b.input?.name ?? "No input yet", b.input == nil ? "Pick a camera, capture card or NDI source." : "Under the graphics on the stream screen.")
            arrow
            flowCard("2 · Graphics", b.streamScreen.map { "\($0.name), look \(store.currentLook.name)" } ?? "No stream screen", "Lower thirds and overlays come from the screen's look, set in Edit.")
            arrow
            flowCard("3 · Encode", "\(b.preset.rawValue) · \(b.bitrateKbps / 1000) Mbps", "H.264 on the Mac's hardware encoder.")
            arrow
            flowCard("4 · Out", b.destinations.isEmpty ? "No destinations" : b.destinations.map(\.rawValue).sorted().joined(separator: " + "), "Record a copy from the Live page.")
        }
    }
    private var arrow: some View { Image(systemName: "arrow.right").font(.system(size: 13)).foregroundStyle(Signal.lineStrong) }

    private func flowCard(_ step: String, _ title: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(step.uppercased()).font(Signal.sans(10, .bold)).tracking(1.4).foregroundStyle(Signal.accent)
            Text(title).font(Signal.sans(13, .bold)).lineLimit(2)
            Text(sub).font(Signal.sans(11)).foregroundStyle(Signal.inkMuted).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12).frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surface))
        .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(Signal.line))
    }

    private var inputPanel: some View {
        KitPanel(title: "Input and stream screen") {
            VStack(alignment: .leading, spacing: 12) {
                FieldRow("Stream screen") {
                    HStack {
                        Picker("", selection: Binding(get: { b.screenID }, set: { b.screenID = $0; b.applyInput() })) {
                            Text("Pick one").tag(UUID?.none)
                            ForEach(store.show.screens.filter { $0.role == .audience }) { Text($0.name).tag(Optional($0.id)) }
                        }.labelsHidden()
                        if !store.show.screens.contains(where: { $0.name.lowercased() == "stream" }) {
                            Button("Make a Stream screen") { b.makeStreamScreen() }.buttonStyle(.borderless)
                        }
                    }
                }
                FieldRow("Input") {
                    Picker("", selection: Binding(get: { b.input?.path ?? "" }, set: { path in
                        b.setInput(path.isEmpty ? nil : (inputs.first { $0.path == path }))
                    })) {
                        Text("None").tag("")
                        ForEach(inputs, id: \.path) { m in Text((m.kind == .ndi ? "NDI · " : "") + m.name).tag(m.path) }
                    }.labelsHidden()
                }
                Text("Pick a screen with no output of its own, or make one. Its look decides what goes over the input: set it under Edit, Looks. The input's port is patched in Setup.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var inputs: [MediaRef] { cameras.map(CameraFeed.ref(for:)) + ndi.map(NDIFeed.ref(for:)) }

    private var destinationsPanel: some View {
        KitPanel(title: "Destinations", note: "All go live together", padded: false) {
            VStack(spacing: 0) {
                ForEach(Broadcast.Destination.allCases) { d in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Toggle("", isOn: Binding(get: { b.destinations.contains(d) }, set: { on in if on { b.destinations.insert(d) } else { b.destinations.remove(d) } }))
                                .toggleStyle(.switch).controlSize(.small).labelsHidden()
                            VStack(alignment: .leading, spacing: 1) {
                                Text(d.rawValue).font(Signal.sans(13, .semibold))
                                Text(d == .custom ? (b.customServer.isEmpty ? "No address yet" : b.customServer) : d.server).font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
                            }
                            Spacer()
                            StatusChip(b.hasKey(d) ? (d == .custom ? "Address saved" : "Key saved") : "Needs a key", b.hasKey(d) ? .good : .off)
                        }
                        if b.destinations.contains(d) {
                            HStack(spacing: 8) {
                                if d == .custom {
                                    TextField("rtmp://server/app", text: Binding(get: { b.customServer }, set: { b.customServer = $0 })).textFieldStyle(.roundedBorder)
                                }
                                SecureField(d == .custom ? "Stream key (optional)" : "Stream key", text: Binding(get: { keys[d] ?? "" }, set: { keys[d] = $0 }))
                                    .textFieldStyle(.roundedBorder)
                                Button("Save") { b.setKey(keys[d] ?? "", for: d); keys[d] = "" }.disabled((keys[d] ?? "").isEmpty)
                            }
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .overlay(alignment: .bottom) { Hairline() }
                }
                Text("Keys are kept in this Mac's keychain.").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var encoderPanel: some View {
        KitPanel(title: "Encoder") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("", selection: Binding(get: { b.preset }, set: { b.preset = $0 })) {
                    ForEach(Broadcast.Preset.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented)
                FieldRow("Video") { Text("H.264, Apple hardware encoder") }
                FieldRow("Bitrate") {
                    HStack(spacing: 6) {
                        TextField("kbps", value: Binding(get: { b.bitrateKbps }, set: { b.bitrateKbps = max(500, min(20000, $0)) }), format: .number)
                            .textFieldStyle(.roundedBorder).frame(width: 90)
                        Text("kbps").foregroundStyle(Signal.inkSubtle)
                    }
                }
                FieldRow("Keyframes") { Text("every 2 s").font(Signal.mono(12)) }
                FieldRow("Audio") { Text("AAC, 160 kbps, stereo") }
                FieldRow("Upload needed") { Text(uploadNeeded).font(Signal.mono(12)) }
                if Broadcast.ffmpeg == nil {
                    Notice(tone: .warning, title: "ffmpeg isn't on this Mac", text: "Streaming needs it: brew install ffmpeg, or place ffmpeg beside Churchfront Screens.")
                }
            }
        }
    }

    /// The upload speed the stream needs: video and audio bitrate per destination, with 50% headroom.
    private var uploadNeeded: String {
        let n = max(1, b.destinations.count)
        let kbps = Double(b.bitrateKbps + 160) * Double(n) * 1.5
        let mbps = Int((kbps / 1000).rounded())
        return "about \(mbps) Mbps for \(n) destination" + (n == 1 ? "" : "s")
    }

    private var soundPanel: some View {
        KitPanel(title: "Stream sound") {
            VStack(alignment: .leading, spacing: 10) {
                FieldRow("Input") {
                    Picker("", selection: Binding(get: { b.audioDeviceID ?? "" }, set: { b.audioDeviceID = $0.isEmpty ? nil : $0 })) {
                        Text("None (silent)").tag("")
                        ForEach(Broadcast.audioDevices, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    }.labelsHidden()
                }
                Text("Usually the console's stream mix, over Dante or USB. The same choice is on Setup, Audio.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
