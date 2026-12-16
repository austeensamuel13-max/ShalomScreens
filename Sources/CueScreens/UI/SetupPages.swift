import SwiftUI
import AppKit
import AVFoundation

// Setup's pages, each the same shape: a line of status up top, the ports or sources as rows (a switch,
// what it connects to, whether signal is there), and one inspector on the right with the editor for the
// picked row. The editors are the settings cards from before (`AudioSettings(piece:)`,
// `ControlSettingsView(piece:)`), so nothing that could be set before is lost.

// MARK: - Shared pieces

/// A small summary tile: a caps label, a number or word, and a line under it.
struct StatTile: View {
    var label: String
    var value: String
    var unit: String = ""
    var note: String
    var tone: StatusChip.Tone? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased()).font(Signal.sans(10, .bold)).tracking(1.4).foregroundStyle(tone == .warn ? Signal.warning : Signal.inkSubtle)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(Signal.mono(20)).foregroundStyle(tone == .good ? Signal.success : Signal.ink).lineLimit(1)
                if !unit.isEmpty { Text(unit).font(Signal.sans(12)).foregroundStyle(Signal.inkMuted) }
            }
            Text(note).font(Signal.sans(11)).foregroundStyle(tone == .warn ? Signal.ink : Signal.inkSubtle).lineLimit(2)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(tone == .warn ? Signal.warningSoft : Signal.surface))
        .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(tone == .warn ? Signal.warning : Signal.line))
    }
}

/// A switch with no label, for a row.
struct RowSwitch: View {
    @Binding var isOn: Bool
    var body: some View { Toggle("", isOn: $isOn).toggleStyle(.switch).controlSize(.mini).labelsHidden() }
}

/// A page's frame: header, then the scrolling body beside the inspector.
struct SetupPage<Body: View, Side: View, Trailing: View>: View {
    var title: String
    var subtitle: String
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Body
    @ViewBuilder var inspector: Side
    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PageHeader(eyebrow: "Setup", title: title, subtitle: subtitle) { trailing }
                    content
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            InspectorColumn(width: 420) { inspector }
        }
    }
}

/// A vertical fader for 0 to 1.
struct SetupFader: View {
    @Binding var value: Float
    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            ZStack(alignment: .bottom) {
                Capsule().fill(Signal.line).frame(width: 6).frame(maxWidth: .infinity)
                RoundedRectangle(cornerRadius: 2).fill(Signal.ink).frame(width: 22, height: 10)
                    .offset(y: -(h - 10) * CGFloat(value))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                value = Float(max(0, min(1, 1 - (v.location.y - 5) / max(1, h - 10))))
            })
        }
        .frame(width: 26)
    }
}

// MARK: - Video in

struct VideoInPage: View {
    var broadcast = Broadcast.shared
    var store = Store.shared
    @State private var cameras: [AVCaptureDevice] = []
    @State private var ndi: [String] = []
    @State private var pick: String?

    private struct Source: Identifiable { var id: String { ref.path }; var ref: MediaRef; var kind: String; var name: String; var detail: String }

    private var sources: [Source] {
        cameras.map { d in
            let n = d.localizedName.lowercased()
            return Source(ref: CameraFeed.ref(for: d), kind: n.contains("decklink") || n.contains("blackmagic") || n.contains("ultrastudio") ? "SDI" : "USB", name: d.localizedName, detail: d.manufacturer)
        } + ndi.map { Source(ref: NDIFeed.ref(for: $0), kind: "NDI", name: NDIFeed.shortName($0), detail: $0) }
    }

    var body: some View {
        SetupPage(title: "Video in", subtitle: "Every picture this Mac can take in: cameras, capture card inputs and NDI on the network.") {
            Button("Look again") { refresh() }
        } content: {
            group("Cameras and capture cards", note: cameras.isEmpty ? "None found" : "Found on this Mac", items: sources.filter { $0.kind != "NDI" },
                  empty: "None found. A Blackmagic port shows here once it's set to input in Desktop Video Setup.")
            group("NDI sources", note: NDIFeed.runtime == nil ? "NDI runtime not installed" : "On the network", items: sources.filter { $0.kind == "NDI" },
                  empty: NDIFeed.runtime == nil ? "Install the NDI runtime to see sources on the network." : "No NDI sources on the network right now.")
            HStack(spacing: 12) {
                RowSwitch(isOn: Binding(get: { broadcast.enabled }, set: { broadcast.enabled = $0 }))
                VStack(alignment: .leading, spacing: 2) {
                    Text("This Mac encodes the live stream").font(Signal.sans(13, .semibold))
                    Text(broadcast.enabled ? "On: Stream is in the mode switch. Its input and destinations are under Stream, Setup."
                         : "Off: Stream stays out of the mode switch. A church with its own encoder sends the Alpha Key to its switcher instead.")
                        .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                }
                Spacer()
                if broadcast.enabled { Button("Open Stream setup") { UIState.shared.broadcastPage = .setup; UIState.shared.mode = .broadcast } }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surface))
            .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(Signal.line))
        } inspector: {
            if let s = sources.first(where: { $0.id == pick }) {
                InspectorTitle(eyebrow: s.kind == "NDI" ? "NDI source" : "Camera or capture input", title: s.name)
                ZStack {
                    Signal.surfaceSunken
                    Image(systemName: s.kind == "NDI" ? "network" : "video").font(.system(size: 28)).foregroundStyle(Signal.inkSubtle)
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: Signal.rMD))
                VStack(alignment: .leading, spacing: 10) {
                    FieldRow("Kind") { Text(s.kind) }
                    FieldRow("From") { Text(s.detail).lineLimit(2) }
                    FieldRow("Used by") { Text(usedBy(s.ref)) }
                }
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel("Use it as")
                    Button(store.show.media.contains { $0.path == s.ref.path } ? "In the media bin" : "Add to the media bin") {
                        if !store.show.media.contains(where: { $0.path == s.ref.path }) { store.editShow { $0.media.append(s.ref) } }
                    }
                    .disabled(store.show.media.contains { $0.path == s.ref.path })
                    if broadcast.enabled {
                        Button(broadcast.input?.path == s.ref.path ? "The stream's input" : "Make it the stream's input") { broadcast.setInput(s.ref) }
                            .disabled(broadcast.input?.path == s.ref.path)
                    }
                }
                Text("Its picture shows wherever it's used: as media on a slide, or under the stream's graphics.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
            } else {
                EmptyNote(text: "Pick a source to see where it's used and to put it to work.")
            }
        }
        .onAppear { refresh() }
    }

    private func refresh() {
        cameras = CameraFeed.devices()
        ndi = NDIFeed.runtime == nil ? [] : NDIFeed.shared.sources()
    }

    /// A Blackmagic port that sends a screen can't take a picture in at the same time.
    private func busyAsOutput(_ name: String) -> String? {
        let label = name.replacingOccurrences(of: "Blackmagic ", with: "")
        guard let d = DeckLinkOutputs.shared.devices.first(where: { $0.name == label }),
              let s = store.show.screens.first(where: { DeckLinkOutputs.uses($0.output, d.index) }) else { return nil }
        return "Sending \(s.name) (DeckLink \(d.index))"
    }

    private func usedBy(_ ref: MediaRef) -> String {
        var uses: [String] = []
        if let s = sources.first(where: { $0.ref.path == ref.path }), let busy = busyAsOutput(s.name) { return busy }
        if store.show.media.contains(where: { $0.path == ref.path }) { uses.append("the media bin") }
        if broadcast.enabled && broadcast.input?.path == ref.path { uses.append("the stream") }
        if ref.kind == .ndi, store.show.screens.contains(where: { if case .ndi(let n, _) = $0.output { return ref.path.hasSuffix(n) } else { return false } }) { uses.append("this Mac's own send") }
        return uses.isEmpty ? "Nothing yet" : uses.joined(separator: ", ")
    }

    private func group(_ title: String, note: String, items: [Source], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                LabelText(title, size: 11)
                Text(note).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            }
            if items.isEmpty {
                Text(empty).font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle)
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surface))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
                ForEach(items) { s in tile(s) }
            }
        }
    }

    private func tile(_ s: Source) -> some View {
        let on = pick == s.id
        return Button { pick = s.id } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    Signal.surfaceSunken
                    Image(systemName: s.kind == "NDI" ? "network" : "video").font(.system(size: 20)).foregroundStyle(Signal.inkSubtle)
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: Signal.rSM))
                HStack(spacing: 8) {
                    KindTag(s.kind, tint: s.kind == "NDI" ? Signal.success : Signal.accent)
                    Text(s.name).font(Signal.sans(13, .semibold)).lineLimit(1)
                }
                Text(usedBy(s.ref)).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(on ? Signal.accentSoft : Signal.surface))
            .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(on ? Signal.accent : Signal.line, lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Audio

struct AudioPage: View {
    var store = Store.shared
    var deck = AudioDeck.shared
    var out = AudioOutput.shared
    var broadcast = Broadcast.shared
    @State private var pick: AudioSettings.Piece = .output
    @State private var inputs: [AudioInputs.Device] = []

    var body: some View {
        let c = store.show.control
        SetupPage(title: "Audio", subtitle: "What the app sends to the console, and what it listens to.") {
            if out.missing { StatusChip("\(out.chosenName) not connected", .warn) }
            else { StatusChip((out.chosenName.isEmpty ? "Mac default (\(out.defaultName))" : out.chosenName) + " · running", .good) }
        } content: {
            KitPanel(title: "Out", note: "The app's own sound, mixed and sent to the console") {
                HStack(alignment: .center, spacing: 16) {
                    strip("Music", deck.musicLevels, Binding(get: { deck.volume }, set: { deck.volume = $0 }), muted: Binding(get: { deck.musicMuted }, set: { deck.musicMuted = $0 }))
                    strip("Video", deck.videoLevels, Binding(get: { deck.videoVolume }, set: { deck.videoVolume = $0 }), muted: Binding(get: { deck.videoMuted }, set: { deck.videoMuted = $0 }))
                    strip("Main", deck.levels, Binding(get: { deck.master }, set: { deck.master = $0 }), muted: Binding(get: { deck.mainMuted }, set: { deck.mainMuted = $0 }))
                    Image(systemName: "arrow.right").font(.system(size: 16)).foregroundStyle(Signal.lineStrong)
                    Button { pick = .output } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                KindTag(out.chosenName.lowercased().contains("dante") ? "Dante" : "Audio")
                                Text(out.chosenName.isEmpty ? "Mac default output" : out.chosenName).font(Signal.sans(13, .semibold))
                            }
                            channelRow("Channel 1", "Program, left", deck.levels.0)
                            channelRow("Channel 2", "Program, right", deck.levels.1)
                        }
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(pick == .output ? Signal.accentSoft : Signal.bg))
                        .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(pick == .output ? Signal.accent : Signal.line))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            KitPanel(title: "In", note: "What the app listens to, and what it does with it", padded: false) {
                VStack(spacing: 0) {
                    inputRow(.guide, "Guide track", "Section calls move the open song", on: Binding(get: { c.guideEnabled }, set: { v in store.editShow { $0.control.guideEnabled = v }; GuideInput.shared.apply() }),
                             device: deviceName(c.guideDevice), channel: c.guideChannel, levels: deck.guideLevels, state: c.guideEnabled ? GuideInput.shared.status : "Off", running: GuideInput.shared.running)
                    inputRow(.vocal, "Follow the singer", "The lead vocal moves lyric slides", on: Binding(get: { c.vocalEnabled }, set: { v in store.editShow { $0.control.vocalEnabled = v }; VocalFollow.shared.apply() }),
                             device: deviceName(c.vocalDevice), channel: c.vocalChannel, levels: deck.vocalLevels, state: c.vocalEnabled ? VocalFollow.shared.status : "Off", running: VocalFollow.shared.running)
                    inputRow(.record, "Record and stream", "Sound for recordings and the stream", on: nil,
                             device: broadcast.audioDeviceID.flatMap { id in Broadcast.audioDevices.first { $0.uniqueID == id }?.localizedName } ?? "No sound",
                             channel: nil, levels: broadcast.inputLevels, state: broadcast.streaming ? "Live" : (broadcast.recording ? "Recording" : (broadcast.audioDeviceID == nil ? "Not set" : "Ready")), running: broadcast.streaming || broadcast.recording)
                }
            }
        } inspector: {
            InspectorTitle(eyebrow: pick == .output ? "Output" : "Input", title: title(pick))
            if pick == .output {
                VStack(alignment: .leading, spacing: 10) {
                    FieldRow("Device") {
                        Picker("", selection: Binding(get: { out.resolvedUID ?? (out.chosenName.isEmpty ? "" : "missing") },
                                                      set: { v in if v != "missing" { out.choose(v.isEmpty ? nil : out.devices.first { $0.uid == v }) } })) {
                            Text("Mac default (\(out.defaultName))").tag("")
                            if out.missing { Text("\(out.chosenName) (not connected)").tag("missing") }
                            ForEach(out.devices) { d in Text(d.channels == 2 ? d.name : "\(d.name) (\(d.channels) channels)").tag(d.uid) }
                        }.labelsHidden()
                    }
                    FieldRow("Channels") { Text("1 left · 2 right").font(Signal.mono(12)) }
                    FieldRow("If it drops") { Text("Reconnects by itself") }
                }
                if out.missing {
                    Notice(tone: .warning, title: "\(out.chosenName) isn't connected", text: "The sound is playing through the Mac's default output. It moves back on its own when the device returns.")
                }
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel("In this mix")
                    Text("Music playlists, slide audio and video sound, through the Music, Video and Main faders.").font(Signal.sans(12)).foregroundStyle(Signal.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                AudioSettings(piece: pick)
            }
            if pick == .output {
                Text("The faders here are the same as the mixer in the main window.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { inputs = AudioInputs.inputs() }
    }

    private func title(_ p: AudioSettings.Piece) -> String {
        switch p { case .output: "Where the sound goes"; case .guide: "Guide track"; case .vocal: "Follow the singer"; case .record: "Record and stream" }
    }

    private func deviceName(_ uid: String) -> String { uid.isEmpty ? "Mac default input" : (inputs.first { $0.uid == uid }?.name ?? "Not connected") }

    private func strip(_ name: String, _ levels: (Float, Float), _ value: Binding<Float>, muted: Binding<Bool>) -> some View {
        VStack(spacing: 8) {
            Text(name).font(Signal.sans(12, .semibold))
            HStack(spacing: 10) { VMeter(levels: levels, width: 6); SetupFader(value: value) }.frame(height: 140)
            Text(value.wrappedValue <= 0.001 ? "-∞" : String(format: "%.0f%%", value.wrappedValue * 100)).font(Signal.mono(10)).foregroundStyle(Signal.inkMuted)
            Button(muted.wrappedValue ? "Muted" : "Mute") { muted.wrappedValue.toggle() }
                .buttonStyle(.plain).font(Signal.sans(10, .bold)).textCase(.uppercase)
                .foregroundStyle(muted.wrappedValue ? Signal.onDanger : Signal.inkSubtle)
                .padding(.horizontal, 8).frame(height: 20)
                .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(muted.wrappedValue ? Signal.danger : Signal.surfaceRaised))
        }
        .padding(.vertical, 10).frame(width: 92)
        .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.bg))
        .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(Signal.line))
    }

    private func channelRow(_ ch: String, _ what: String, _ db: Float) -> some View {
        HStack(spacing: 12) {
            Text(ch).font(Signal.mono(12)).frame(width: 74, alignment: .leading)
            Text(what).font(Signal.sans(12)).foregroundStyle(Signal.inkMuted)
            Spacer()
            LevelMeter(levels: (db, db)).frame(width: 180, height: 10)
        }
    }

    private func inputRow(_ piece: AudioSettings.Piece, _ name: String, _ does: String, on: Binding<Bool>?, device: String, channel: Int?, levels: (Float, Float), state: String, running: Bool) -> some View {
        Button { pick = piece } label: {
            HStack(spacing: 12) {
                if let on { RowSwitch(isOn: on) } else { Color.clear.frame(width: 26, height: 1) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(Signal.sans(13, .semibold))
                    Text(does).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                }
                .frame(width: 210, alignment: .leading)
                Text(device).font(Signal.sans(12)).lineLimit(1).frame(width: 200, alignment: .leading)
                Text(channel.map { $0 == 0 ? "All channels" : "Channel \($0)" } ?? "–").font(Signal.sans(12)).foregroundStyle(Signal.inkMuted).frame(width: 90, alignment: .leading)
                LevelMeter(levels: levels).frame(height: 10)
                StatusChip(state == "Off" || state == "Not set" ? state : (running ? (state.count > 14 ? "On" : state) : state), running ? .good : .off)
                    .frame(width: 110, alignment: .trailing)
            }
            .listRow(selected: pick == piece)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - MIDI

struct MIDIPage: View {
    var store = Store.shared
    var midi = MIDIService.shared
    var services = ControlServices.shared
    enum Pick: Hashable { case source, cuesMap, sections, tempo, triggers, out }
    @State private var pick: Pick = .sections

    /// Where macros send notes: each port and channel, and how many macros use it.
    struct Out: Hashable { var port: String; var channel: Int; var count: Int }
    private var outs: [Out] {
        var counts: [String: Int] = [:]
        for m in store.show.macros {
            var seen = Set<String>()
            for a in m.actions { if case .sendMIDI(let port, _, let ch, _, _) = a { seen.insert("\(port)\u{1}\(ch)") } }
            for k in seen { counts[k, default: 0] += 1 }
        }
        return counts.map { k, n in let p = k.split(separator: "\u{1}"); return Out(port: String(p[0]), channel: Int(p[1]) ?? 0, count: n) }
            .sorted { ($0.port, $0.channel) < ($1.port, $1.channel) }
    }

    var body: some View {
        let c = store.show.control
        SetupPage(title: "MIDI", subtitle: "The MIDI ports this app listens on and sends to, and what each note does.") {
            Toggle("Listen to MIDI", isOn: Binding(get: { c.midiEnabled }, set: { v in store.editShow { $0.control.midiEnabled = v } }))
                .toggleStyle(.switch).controlSize(.small)
        } content: {
            HStack(alignment: .top, spacing: 14) {
                KitPanel(title: "In", note: c.midiSources.isEmpty ? "Listening to every source" : "Listening to \(c.midiSources.count)", padded: false) {
                    VStack(spacing: 0) {
                        if midi.sourceNames.isEmpty { EmptyNote(text: "No MIDI sources on this Mac.") }
                        ForEach(midi.sourceNames, id: \.self) { n in
                            Button { pick = .source } label: {
                                HStack(spacing: 10) {
                                    KindTag(n.lowercased().contains("network") || n.lowercased().contains("session") ? "Net" : "Port")
                                    Text(n).font(Signal.sans(13, .semibold)).lineLimit(1)
                                    Spacer()
                                    Circle().fill(heard(n) ? Signal.success : .clear).overlay(Circle().stroke(heard(n) ? .clear : Signal.lineStrong)).frame(width: 8, height: 8)
                                        .help(heard(n) ? "Heard recently" : "Nothing heard recently")
                                    RowSwitch(isOn: sourceBinding(n))
                                }
                                .listRow(selected: pick == .source)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                KitPanel(title: "Out", note: "Where macros send notes", padded: false) {
                    VStack(spacing: 0) {
                        if outs.isEmpty { EmptyNote(text: "No macro sends MIDI yet.") }
                        ForEach(outs, id: \.self) { o in
                            Button { pick = .out } label: {
                                HStack(spacing: 10) {
                                    KindTag("Port")
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(o.port).font(Signal.sans(13, .semibold)).lineLimit(1)
                                        Text("\(o.count) macro\(o.count == 1 ? "" : "s")").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                                    }
                                    Spacer()
                                    Text("ch \(o.channel)").font(Signal.mono(11)).foregroundStyle(Signal.inkMuted)
                                    let found = midi.destinationNames.contains { $0 == o.port || $0.hasSuffix(o.port) || o.port.hasSuffix($0) }
                                    StatusChip(found ? "Found" : "Not found", found ? .good : .warn)
                                }
                                .listRow(selected: pick == .out)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            KitPanel(title: "What notes do", note: "Maps and triggers, one row each", padded: false) {
                VStack(spacing: 0) {
                    mapRow(.cuesMap, "MIDI note map", "Playlists, items, slides, clears, macros by note", on: Binding(get: { c.midiMap.enabled }, set: { v in store.editShow { $0.control.midiMap.enabled = v } }),
                           listens: "ch \(c.midiMap.channel) · " + (c.midiMap.source.isEmpty ? "any source" : c.midiMap.source), does: "Selects and fires slides by note velocity")
                    mapRow(.sections, "Sections from MIDI", "A note per song section", on: Binding(get: { c.midiSectionsEnabled }, set: { v in store.editShow { $0.control.midiSectionsEnabled = v } }),
                           listens: "ch \(c.midiSectionChannel)", does: "Puts up that section of the open song")
                    mapRow(.tempo, "Tempo from MIDI clock", "For builds that follow the beat", on: Binding(get: { c.midiClockTempo }, set: { v in store.editShow { $0.control.midiClockTempo = v } }),
                           listens: "any source", does: "Sets the tempo")
                    ForEach(store.show.mappings.filter(isMIDI)) { m in
                        mapRow(.triggers, m.trigger.title, "Trigger", on: Binding(get: { m.enabled }, set: { v in store.editShow { s in if let i = s.mappings.firstIndex(where: { $0.id == m.id }) { s.mappings[i].enabled = v } } }),
                               listens: "any source", does: m.action.named)
                    }
                    HStack {
                        Button("Add or edit triggers") { pick = .triggers }.buttonStyle(.borderless).font(Signal.sans(12))
                        Spacer()
                    }
                    .padding(.horizontal, 14).frame(height: 36)
                }
            }
            KitPanel(title: "Monitor", note: "Messages in, newest first", padded: false) {
                VStack(alignment: .leading, spacing: 0) {
                    if midi.recent.isEmpty { EmptyNote(text: "Nothing heard yet. Press a controller key or play a Playback cue and it shows here.") }
                    ForEach(Array(midi.recent.suffix(12).reversed().enumerated()), id: \.offset) { _, line in
                        Text(line).font(Signal.mono(11)).foregroundStyle(Signal.inkMuted)
                            .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                            .overlay(alignment: .bottom) { Hairline() }
                    }
                }
            }
        } inspector: {
            switch pick {
            case .source: InspectorTitle(eyebrow: "MIDI in", title: "Sources"); ControlSettingsView(piece: .midiIn)
            case .cuesMap: InspectorTitle(eyebrow: "Map", title: "MIDI note map"); ControlSettingsView(piece: .cuesMap)
            case .sections: InspectorTitle(eyebrow: "Map", title: "Sections from MIDI"); ControlSettingsView(piece: .sections)
            case .tempo:
                InspectorTitle(eyebrow: "Map", title: "Tempo from MIDI clock")
                Text("While on, MIDI clock from any source sets the tempo that beat-timed builds follow.").font(Signal.sans(12)).foregroundStyle(Signal.inkMuted)
            case .triggers: InspectorTitle(eyebrow: "Triggers", title: "Notes and messages that run an action"); ControlSettingsView(piece: .triggers)
            case .out:
                InspectorTitle(eyebrow: "MIDI out", title: "Where macros send notes")
                Text("Each Send MIDI step in a macro names its port and channel. Change them in the macro's steps, under Edit.").font(Signal.sans(12)).foregroundStyle(Signal.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
                if !midi.destinationNames.isEmpty {
                    SectionLabel("Ports on this Mac")
                    ForEach(midi.destinationNames, id: \.self) { Text($0).font(Signal.sans(12)) }
                }
            }
        }
    }

    private func isMIDI(_ m: ControlMapping) -> Bool {
        switch m.trigger { case .midiNote, .midiCC, .midiProgram: true; default: false }
    }
    private func heard(_ source: String) -> Bool { midi.recent.suffix(20).contains { $0.hasSuffix("(\(source))") } }
    private func sourceBinding(_ n: String) -> Binding<Bool> {
        Binding(get: { store.show.control.midiSources.isEmpty || store.show.control.midiSources.contains(n) }, set: { on in
            store.editShow { s in
                var list = s.control.midiSources.isEmpty ? midi.sourceNames : s.control.midiSources
                if on { if !list.contains(n) { list.append(n) } } else { list.removeAll { $0 == n } }
                s.control.midiSources = Set(list) == Set(midi.sourceNames) ? [] : list
            }
            services.settingsChanged()
        })
    }

    private func mapRow(_ p: Pick, _ name: String, _ sub: String, on: Binding<Bool>, listens: String, does: String) -> some View {
        Button { pick = p } label: {
            HStack(spacing: 12) {
                RowSwitch(isOn: on)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(Signal.sans(13, .semibold)).lineLimit(1)
                    Text(sub).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(listens).font(Signal.mono(11)).foregroundStyle(Signal.inkMuted).frame(width: 170, alignment: .leading)
                Text(does).font(Signal.sans(12)).foregroundStyle(Signal.inkMuted).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            .listRow(selected: pick == p)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Network

struct NetworkPage: View {
    var store = Store.shared
    var services = ControlServices.shared
    var merlin = MerlinBridge.shared
    @State private var pick = "HTTP"
    @State private var tryText = ""
    @State private var merlinToken = ""
    @State private var merlinCopied = false

    struct Service {
        var key: String
        var name: String
        var kind: String
        var on: WritableKeyPath<ControlSettings, Bool>
        var port: WritableKeyPath<ControlSettings, Int>
        var usedBy: String
        var sources: [String]
    }
    static let list: [Service] = [
        Service(key: "HTTP", name: "HTTP", kind: "HTTP", on: \.httpEnabled, port: \.httpPort, usedBy: "Claude's connector, the phone remote", sources: ["HTTP"]),
        Service(key: "Merlin", name: "Merlin", kind: "AI", on: \.merlinEnabled, port: \.merlinPort, usedBy: "Merlin (Muse) over Tailscale", sources: ["Merlin"]),
        Service(key: "OSC", name: "OSC", kind: "OSC", on: \.oscEnabled, port: \.oscPort, usedBy: "Companion, TouchOSC", sources: ["OSC"]),
        Service(key: "TCP", name: "TCP text", kind: "TCP", on: \.tcpEnabled, port: \.tcpPort, usedBy: "Stream Deck, Companion", sources: ["TCP"]),
        Service(key: "UDP", name: "UDP text", kind: "UDP", on: \.udpEnabled, port: \.udpPort, usedBy: "Lighting desks, scripts", sources: ["UDP"]),
        Service(key: "RossTalk", name: "RossTalk", kind: "Ross", on: \.rossTalkEnabled, port: \.rossTalkPort, usedBy: "A switcher's GPI and custom controls", sources: ["RossTalk"]),
        Service(key: "Sync", name: "Churchfront Sync", kind: "Sync", on: \.syncEnabled, port: \.syncPort, usedBy: "Churchfront Tracks and Lights", sources: []),
        Service(key: "Presentation API", name: "Presentation API", kind: "API", on: \.proPresenterAPIEnabled, port: \.proPresenterAPIPort, usedBy: "Playback and show apps built for ProPresenter's published API", sources: ["Presentation API"]),
    ]

    private func listening(_ s: Service) -> Bool {
        if s.key == "Sync" { return store.show.control.syncEnabled }
        return (services.status[s.key] ?? "Off").lowercased().hasPrefix("listening")
    }
    private func problem(_ s: Service) -> String? {
        let st = services.status[s.key] ?? "Off"
        return store.show.control[keyPath: s.on] && !st.lowercased().hasPrefix("listening") && st != "Off" ? st : nil
    }

    var body: some View {
        let c = store.show.control
        let on = Self.list.filter { listening($0) }.count
        SetupPage(title: "Network", subtitle: "The ways other apps and devices control this one: Companion, Stream Deck, a switcher, Claude, Merlin.") {
            EmptyView()
        } content: {
            HStack(spacing: 10) {
                StatTile(label: "This Mac", value: Host.current().localizedName ?? "This Mac", note: services.remoteURL ?? "Phone remote off")
                StatTile(label: "Listening", value: "\(on)", unit: "of \(Self.list.count)", note: on == Self.list.count ? "Every service is on" : "\(Self.list.count - on) off", tone: on == Self.list.count ? .good : .warn)
                if c.allowRemoteControl {
                    StatTile(label: "Other computers", value: c.allowedHosts.isEmpty ? "Any" : "\(c.allowedHosts.count) listed",
                             note: c.allowedHosts.isEmpty ? "Anything on this network can run the screens." : "Only the listed addresses.",
                             tone: c.allowedHosts.isEmpty ? .warn : .good)
                } else {
                    StatTile(label: "Other computers", value: "Off", note: "Only apps on this Mac can control it.", tone: .good)
                }
                if c.remotePassword.isEmpty {
                    StatTile(label: "Remote password", value: "None", note: "The phone remote works only on this Mac.", tone: .warn)
                } else {
                    StatTile(label: "Remote password", value: "Set", note: "The phone remote asks for it.")
                }
            }
            KitPanel {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Accept control from other computers", isOn: bind(\.allowRemoteControl)).toggleStyle(.switch).controlSize(.small)
                    Text("Off, only apps on this Mac (Companion, a Stream Deck, Claude) can control the screens. On, so can other computers and devices on this network: list their addresses to allow only them. Merlin always needs its address listed.")
                        .font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
                    if c.allowRemoteControl {
                        TextField("Allowed addresses, e.g. 192.168.1.20, 192.168.1.21 (blank is any)", text: Binding(
                            get: { store.show.control.allowedHosts.joined(separator: ", ") },
                            set: { v in store.editShow { $0.control.allowedHosts = v.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init).filter { !$0.isEmpty } } }))
                            .textFieldStyle(.roundedBorder).font(Signal.mono(12))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            KitPanel(padded: false) {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Color.clear.frame(width: 26, height: 1)
                        Text("SERVICE").frame(maxWidth: .infinity, alignment: .leading)
                        Text("PORT").frame(width: 70, alignment: .leading)
                        Text("USED BY").frame(maxWidth: .infinity, alignment: .leading)
                        Text("LAST COMMAND").frame(width: 170, alignment: .leading)
                        Text("STATUS").frame(width: 100, alignment: .leading)
                    }
                    .font(Signal.sans(10, .bold)).tracking(1).foregroundStyle(Signal.inkSubtle)
                    .padding(.horizontal, 14).frame(height: 32)
                    .overlay(alignment: .bottom) { Hairline() }
                    ForEach(Self.list, id: \.key) { s in row(s) }
                    Text("Every service but Merlin takes the same words: next, previous, clear all, look Service, macro Sermon, slide 3, stage Two minutes. OSC uses addresses: /next, /look/Service. Merlin uses the assistant tools, like Claude.")
                        .font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle).padding(14).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } inspector: {
            if let s = Self.list.first(where: { $0.key == pick }) {
                InspectorTitle(eyebrow: "Service", title: s.name)
                VStack(alignment: .leading, spacing: 10) {
                    FieldRow("On") { Toggle("Listening", isOn: bind(s.on)).toggleStyle(.switch).controlSize(.small) }
                    FieldRow("Port") { TextField("", value: bind(s.port), format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 90) }
                    FieldRow("Used by") { Text(s.usedBy) }
                    if let p = problem(s) { FieldRow("Problem") { Text(p).foregroundStyle(Signal.warning) } }
                }
                if s.key == "HTTP", let url = services.remoteURL { FieldRow("Address") { Text(url).font(Signal.mono(11)).textSelection(.enabled) } }
                if s.key == "Merlin" { merlinInspector }
                if s.key != "Merlin" {
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel("Try a command")
                    HStack {
                        TextField("next", text: $tryText).textFieldStyle(.roundedBorder).font(Signal.mono(12))
                        Button("Send") { TextCommand.run(tryText, source: "Setup"); tryText = "" }.disabled(tryText.isEmpty)
                    }
                    Text("Runs on the screens straight away.").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                }
                }
                VStack(alignment: .leading, spacing: 0) {
                    SectionLabel(s.key == "Merlin" ? "Recent Merlin tools" : "Recent commands").padding(.bottom, 6)
                    let recent = services.recent.filter { s.key == "Merlin" ? $0.source == "Merlin" : (s.sources.isEmpty || s.sources.contains($0.source) || $0.source == "Setup") }.suffix(8).reversed()
                    if recent.isEmpty { Text("None yet.").font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle) }
                    ForEach(Array(recent)) { r in
                        HStack(spacing: 10) {
                            Text(r.at.formatted(date: .omitted, time: .standard)).font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle).frame(width: 82, alignment: .leading)
                            Text(r.text).font(Signal.mono(11)).lineLimit(1)
                            Spacer()
                            Text(r.ok ? "ok" : "unknown").font(Signal.sans(11)).foregroundStyle(r.ok ? Signal.success : Signal.warning)
                        }
                        .padding(.vertical, 5).overlay(alignment: .top) { Hairline() }
                    }
                }
                if s.key != "Merlin" {
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel("Remote password")
                    SecureField("Needed for the phone remote", text: bind(\.remotePassword)).textFieldStyle(.roundedBorder)
                    Text("The phone remote and HTTP ask for it; from another computer they need one. Claude's connector keeps working.").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                }
                }
            }
        }
        .onChange(of: store.show.control) { services.settingsChanged() }
        .onChange(of: pick) { if pick == "Merlin" { merlinToken = MerlinBridge.pairingToken(); merlinCopied = false } }
        // Pairing rotates the token; keep the manual-fallback display honest.
        .onChange(of: merlin.pairingMessage) { merlinToken = MerlinBridge.pairingToken(); merlinCopied = false }
    }

    private func bind<T>(_ kp: WritableKeyPath<ControlSettings, T>) -> Binding<T> {
        Binding(get: { store.show.control[keyPath: kp] }, set: { v in store.editShow { $0.control[keyPath: kp] = v } })
    }

    /// Add to Merlin: everything the manual route made the operator do,
    /// minus the copying. Settings first (listener up), then the window.
    private func addToMerlin() {
        store.editShow { show in
            show.control.allowRemoteControl = true
            show.control.merlinEnabled = true
            if !(1...65535).contains(show.control.merlinPort) { show.control.merlinPort = 57135 }
        }
        services.settingsChanged()
        merlin.beginPairing()
    }

    /// Merlin pairing, one click like Add to Claude: the button turns on
    /// remote control and the bridge and opens a five-minute window; Merlin
    /// knocks from Tailscale, the operator Accepts the alert naming its
    /// address, and the token + allowed-address listing happen by themselves.
    /// The manual token below stays as the fallback.
    @ViewBuilder private var merlinInspector: some View {
        let c = store.show.control
        VStack(alignment: .leading, spacing: 10) {
            FieldRow("Status") { Text(merlin.status).font(Signal.sans(12)).fixedSize(horizontal: false, vertical: true) }
            if let last = merlin.lastTool { FieldRow("Last tool") { Text(last).font(Signal.mono(12)) } }
        }
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel("Connect Merlin")
            if let left = merlin.pairingSecondsLeft {
                HStack(spacing: 8) {
                    Text("Waiting for Merlin… \(left / 60):\(String(format: "%02d", left % 60))")
                        .font(Signal.sans(12, .semibold))
                    Button("Cancel") { merlin.cancelPairing() }
                }
                Text("Merlin has five minutes to knock from Tailscale. You'll get an Accept / Decline alert naming its address; nothing connects without your Accept.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
            } else {
                PillButton(title: "Add to Merlin", prominent: true, height: Signal.controlMD) { addToMerlin() }
                Text("Turns on \"Accept control from other computers\" and Merlin, then waits five minutes for Merlin to connect from Tailscale. You Accept the alert; the token and allowed address are set up for you. Claude keeps working either way.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
            }
            if let message = merlin.pairingMessage {
                Text(message).font(Signal.sans(11)).foregroundStyle(Signal.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
        }
        if merlin.pairingSecondsLeft == nil, !c.allowRemoteControl {
            Notice(tone: .warning, title: "Merlin can't reach this Mac yet",
                   text: "Click Add to Merlin above, or turn on \"Accept control from other computers\" and list only Merlin's Tailscale address (its 100.x address).")
        } else if merlin.pairingSecondsLeft == nil, c.allowedHosts.isEmpty {
            Notice(tone: .warning, title: "No allowed addresses listed",
                   text: "Merlin is refused while the allowed-address list is blank. Click Add to Merlin above to list it automatically, or list only Merlin's Tailscale address (its 100.x address); a blank list is not accepted for Merlin.")
        }
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel("Pairing token (manual fallback)")
            Text(merlinToken.isEmpty ? "…" : merlinToken)
                .font(Signal.mono(11)).textSelection(.enabled).lineLimit(2)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceSunken))
            HStack(spacing: 8) {
                Button(merlinCopied ? "Copied" : "Copy token") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(merlinToken, forType: .string)
                    merlinCopied = true
                }
                Button("Regenerate") {
                    merlinToken = merlin.regenerateToken()
                    merlinCopied = false
                }
            }
            Text("Only needed for manual pairing: give Merlin this token and this Mac's Tailscale address (its 100.x address), with Merlin's address listed above. Add to Merlin does all of this for you. Regenerating invalidates the old token at once.")
                .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { if merlinToken.isEmpty { merlinToken = MerlinBridge.pairingToken() } }
    }

    private func row(_ s: Service) -> some View {
        let live = listening(s)
        let last = services.recent.last { s.sources.contains($0.source) }
        return Button { pick = s.key } label: {
            HStack(spacing: 12) {
                RowSwitch(isOn: bind(s.on))
                HStack(spacing: 8) { KindTag(s.kind); Text(s.name).font(Signal.sans(13, .semibold)) }.frame(maxWidth: .infinity, alignment: .leading)
                Text(String(store.show.control[keyPath: s.port])).font(Signal.mono(12)).frame(width: 70, alignment: .leading)
                Text(s.usedBy).font(Signal.sans(12)).foregroundStyle(Signal.inkMuted).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text(last.map { "\($0.text) · \($0.at.formatted(date: .omitted, time: .shortened))" } ?? "–").font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle).lineLimit(1).frame(width: 170, alignment: .leading)
                Group {
                    if problem(s) != nil { StatusChip("Problem", .warn) } else { StatusChip(live ? "Listening" : "Off", live ? .good : .off) }
                }
                .frame(width: 100, alignment: .leading)
            }
            .listRow(selected: pick == s.key)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Sync and timecode

struct SyncPage: View {
    var store = Store.shared
    var sync = PlaybackSync.shared
    enum Pick: Hashable { case playback, sections, guide, vocal, proPresenter }
    @State private var pick: Pick = .playback

    var body: some View {
        let c = store.show.control
        let following = [c.followPlayback ? "the tracks" : nil, c.midiSectionsEnabled ? "MIDI sections" : nil, c.guideEnabled ? "the guide track" : nil,
                         c.vocalEnabled ? "the singer" : nil, c.proPresenterFollow ? "ProPresenter" : nil].compactMap { $0 }
        SetupPage(title: "Sync and timecode", subtitle: "What moves the slides besides a person clicking: the tracks, the guide, the singer, another app.") {
            EmptyView()
        } content: {
            HStack(spacing: 14) {
                Circle().fill(following.isEmpty ? .clear : Signal.success).overlay(Circle().stroke(following.isEmpty ? Signal.lineStrong : .clear, lineWidth: 2)).frame(width: 12, height: 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text(following.isEmpty ? "Right now, slides move only when someone clicks" : "Slides follow " + following.joined(separator: ", "))
                        .font(Signal.sans(15, .bold))
                    Text(following.isEmpty ? "Nothing below is on. Turn one on and it moves the open song's slides; a click always wins." : "A click always wins.")
                        .font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("SLIDES COME UP").font(Signal.sans(10, .bold)).tracking(1.4).foregroundStyle(Signal.inkSubtle)
                    Stepper(value: Binding(get: { c.slideLead }, set: { v in store.editShow { $0.control.slideLead = (v * 10).rounded() / 10 } }), in: 0...3, step: 0.1) {
                        Text(String(format: "%.1f s early", c.slideLead)).font(Signal.mono(13))
                    }
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surface))
            .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(Signal.line))
            KitPanel(title: "Followers", padded: false) {
                VStack(spacing: 0) {
                    follower(.playback, "Playback and Churchfront Tracks", "The song and its position move the slides", on: bind(\.followPlayback),
                             from: "Churchfront Sync, port \(c.syncPort)", page: .network, state: !(sync.peers + sync.directors).isEmpty ? "Following " + (sync.peers + sync.directors).joined(separator: ", ") : sync.status)
                    follower(.sections, "Sections from MIDI", "A note per section puts it up", on: bind(\.midiSectionsEnabled), from: "MIDI channel \(c.midiSectionChannel)", page: .midi, state: c.midiSectionsEnabled ? "On" : "Off")
                    follower(.guide, "Guide track", "Section calls on the guide put up each section", on: Binding(get: { c.guideEnabled }, set: { v in store.editShow { $0.control.guideEnabled = v }; GuideInput.shared.apply() }),
                             from: "Audio in: " + (c.guideDevice.isEmpty ? "Mac default" : "chosen input") + ", ch \(c.guideChannel)", page: .audio, state: c.guideEnabled ? GuideInput.shared.status : "Off")
                    follower(.vocal, "Follow the singer", "The lead vocal moves lyric slides", on: Binding(get: { c.vocalEnabled }, set: { v in store.editShow { $0.control.vocalEnabled = v }; VocalFollow.shared.apply() }),
                             from: "Audio in, ch \(c.vocalChannel)", page: .audio, state: c.vocalEnabled ? VocalFollow.shared.status : "Off")
                    follower(.proPresenter, "ProPresenter", "Shows the same song and slide ProPresenter has up", on: Binding(get: { c.proPresenterFollow }, set: { v in store.editShow { $0.control.proPresenterFollow = v }; ProPresenterFollow.shared.apply() }),
                             from: c.proPresenterFollowAddress.isEmpty ? "ProPresenter on this Mac" : c.proPresenterFollowAddress, page: .network, state: c.proPresenterFollow ? ProPresenterFollow.shared.status : "Off")
                    HStack(spacing: 12) {
                        LabelText("Tempo", size: 11)
                        Toggle("From MIDI clock", isOn: bind(\.midiClockTempo)).toggleStyle(.switch).controlSize(.small)
                        Text("for builds that follow the beat").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                        Spacer()
                    }
                    .padding(.horizontal, 14).frame(height: 44)
                }
            }
        } inspector: {
            switch pick {
            case .playback: InspectorTitle(eyebrow: "Follower", title: "Playback and Churchfront Tracks"); ControlSettingsView(piece: .playback)
            case .sections: InspectorTitle(eyebrow: "Follower", title: "Sections from MIDI"); ControlSettingsView(piece: .sections)
            case .guide: InspectorTitle(eyebrow: "Follower", title: "Guide track"); ControlSettingsView(piece: .guide)
            case .vocal: InspectorTitle(eyebrow: "Follower", title: "Follow the singer"); AudioSettings(piece: .vocal)
            case .proPresenter: InspectorTitle(eyebrow: "Follower", title: "ProPresenter"); ControlSettingsView(piece: .proPresenter)
            }
        }
    }

    private func bind<T>(_ kp: WritableKeyPath<ControlSettings, T>) -> Binding<T> {
        Binding(get: { store.show.control[keyPath: kp] }, set: { v in store.editShow { $0.control[keyPath: kp] = v } })
    }

    private func follower(_ p: Pick, _ name: String, _ does: String, on: Binding<Bool>, from: String, page: UIState.EngineerPage, state: String) -> some View {
        Button { pick = p } label: {
            HStack(spacing: 14) {
                RowSwitch(isOn: on)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(Signal.sans(13, .semibold))
                    Text(does).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    Text("LISTENS TO").font(Signal.sans(9, .bold)).tracking(1.2).foregroundStyle(Signal.inkSubtle)
                    Button(from) { UIState.shared.engineerPage = page }.buttonStyle(.link).font(Signal.sans(12)).lineLimit(1)
                }
                .frame(width: 230, alignment: .leading)
                StatusChip(on.wrappedValue ? (state.count > 16 ? "On" : state) : "Off", on.wrappedValue ? .good : .off)
                    .help(state).frame(width: 110, alignment: .trailing)
            }
            .listRow(selected: pick == p)
        }
        .buttonStyle(.plain)
    }
}
