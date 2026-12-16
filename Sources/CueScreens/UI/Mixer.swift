import SwiftUI
import CoreAudio

/// The operator's sound at a glance and in reach. A tall left and right meter stands beside the
/// output previews (the music and the videos together, as they go out); under it a button opens the
/// mixer below the previews: what comes in (the guide track, the record and stream input) and what
/// goes out (music, slides and video, and the main output), each with its meter and its device.

/// The meter beside the previews, and the button that opens the mixer.
struct MeterColumn: View {
    var deck = AudioDeck.shared
    @AppStorage("mixerOpen") private var mixerOpen = false

    var body: some View {
        VStack(spacing: 6) {
            VMeter(levels: deck.mainMuted ? (-80, -80) : deck.levels, width: 4)
                .frame(maxHeight: .infinity)
                .help("Sound going out: music, slide audio and videos")
            Button { withAnimation(.easeOut(duration: 0.15)) { mixerOpen.toggle() } } label: {
                Image(systemName: "slider.vertical.3").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(mixerOpen ? Signal.accent : Signal.inkMuted)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(mixerOpen ? Signal.accent.opacity(0.14) : .clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(mixerOpen ? "Hide the mixer" : "Show the mixer")
        }
        .frame(width: 24)
        .onAppear { deck.startMeter() }
    }
}

/// Two upright segmented bars, -60 to 0 dB, teal to amber to red.
struct VMeter: View {
    var levels: (Float, Float)
    var width: CGFloat = 5

    var body: some View {
        HStack(spacing: 2) { bar(levels.0); bar(levels.1) }
            .accessibilityLabel("Audio level \(Int(max(levels.0, levels.1))) dB")
    }

    private func bar(_ db: Float) -> some View {
        GeometryReader { g in
            let segs = max(8, Int(g.size.height / 4))
            let lit = Int(((Double(db) + 60) / 60 * Double(segs)).rounded(.down))
            VStack(spacing: 1) {
                ForEach((0..<segs).reversed(), id: \.self) { i in
                    let level = -60 + Double(i) / Double(segs) * 60
                    let c = level > -6 ? Signal.danger : (level > -18 ? Signal.warning : Signal.success)
                    RoundedRectangle(cornerRadius: 0.5).fill(i < lit ? c : Signal.surfaceSunken)
                }
            }
        }
        .frame(width: width)
    }
}

/// The mixer's meter laid on its side, for the Out meter under the Show mode outputs, in
/// the mixer's style and in stereo. Left on top,
/// right below, -60 to 0 dB, segmented teal to amber to red like `VMeter`, with a scale under it.
struct HMeter: View {
    var levels: (Float, Float)
    var height: CGFloat = 4

    var body: some View {
        VStack(spacing: 2) {
            channel("L", levels.0)
            channel("R", levels.1)
        }
        .accessibilityLabel("Audio level, left \(Int(levels.0)) dB, right \(Int(levels.1)) dB")
    }

    private func channel(_ name: String, _ db: Float) -> some View {
        HStack(spacing: 4) {
            Text(name).font(Signal.mono(8)).foregroundStyle(Signal.inkSubtle).frame(width: 7)
            GeometryReader { g in
                let segs = max(12, Int(g.size.width / 5))
                let lit = Int(((Double(db) + 60) / 60 * Double(segs)).rounded(.down))
                HStack(spacing: 1) {
                    ForEach(0..<segs, id: \.self) { i in
                        let level = -60 + Double(i) / Double(segs) * 60
                        let c = level > -6 ? Signal.danger : (level > -18 ? Signal.warning : Signal.success)
                        RoundedRectangle(cornerRadius: 0.5).fill(i < lit ? c : Signal.surfaceSunken)
                    }
                }
            }
            .frame(height: height)
        }
    }
}

/// The mixer under the previews.
struct MixerPanel: View {
    var deck = AudioDeck.shared
    var output = AudioOutput.shared
    var guide = GuideInput.shared
    var broadcast = Broadcast.shared
    var store = Store.shared
    @AppStorage("mixerOpen") private var mixerOpen = false
    /// The device lists, read when the mixer opens and every few seconds, not on every meter tick.
    @State private var ins: [AudioInputs.Device] = []
    @State private var recordDevs: [(id: String, name: String)] = []
    private let refresh = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private func readDevices() {
        ins = AudioInputs.inputs()
        recordDevs = Broadcast.audioDevices.map { ($0.uniqueID, $0.localizedName) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Caps("Audio")
                Spacer()
                Button { withAnimation(.easeOut(duration: 0.15)) { mixerOpen = false } } label: {
                    HStack(spacing: 3) { Image(systemName: "chevron.up").font(.system(size: 8, weight: .bold)); Text("Hide mixer") }
                        .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                }.buttonStyle(.plain)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    group("In") {
                        Strip(name: "Guide", device: guideMenu, levels: guide.running ? deck.guideLevels : (-80, -80),
                              state: guide.running ? "Listening" : "Off", stateOn: guide.running,
                              help: "The guide track from Playback, heard to follow the song sections. Set up in Settings > Automation.")
                        Strip(name: "Singer", device: AnyView(label(singerName, menu: false)),
                              levels: VocalFollow.shared.running ? deck.vocalLevels : (-80, -80),
                              state: VocalFollow.shared.running ? "Listening" : "Off", stateOn: VocalFollow.shared.running,
                              help: "The vocal mic Follow the singer hears (Settings > Audio): its channel, before anything else.")
                        Strip(name: "Record", device: recordMenu, levels: broadcast.recording || broadcast.streaming ? broadcast.inputLevels : (-80, -80),
                              state: broadcast.recording ? "Recording" : broadcast.streaming ? "Streaming" : "Off",
                              stateOn: broadcast.recording || broadcast.streaming,
                              help: "The sound recorded and streamed with the program.")
                    }
                    Rectangle().fill(Signal.line).frame(width: 1).padding(.vertical, 18)
                    group("Out") {
                        Strip(name: "Music", device: AnyView(label(deck.playing?.name ?? "Audio playlists", menu: false)),
                              levels: deck.musicLevels, fader: Binding(get: { deck.volume }, set: { deck.volume = $0 }),
                              muted: Binding(get: { deck.musicMuted }, set: { deck.musicMuted = $0 }),
                              help: "The audio bin: playlists and sound cues.")
                        Strip(name: "Video", device: AnyView(label("Slides and media", menu: false)),
                              levels: deck.videoLevels, fader: Binding(get: { deck.videoVolume }, set: { deck.videoVolume = $0 }),
                              muted: Binding(get: { deck.videoMuted }, set: { deck.videoMuted = $0 }),
                              help: "Sound from videos on the media layer.")
                        Strip(name: "Main", device: outputMenu, levels: deck.mainMuted ? (-80, -80) : deck.levels,
                              fader: Binding(get: { deck.master }, set: { deck.master = $0 }),
                              muted: Binding(get: { deck.mainMuted }, set: { deck.mainMuted = $0 }),
                              help: "Everything Churchfront Screens sends, on its way to the output device.", main: true)
                    }
                }
            }
            if output.missing {
                Text("\(output.chosenName) isn't connected; the sound is on \(output.defaultName).")
                    .font(Signal.sans(10)).foregroundStyle(Signal.warning)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Signal.surface)
        .onAppear { deck.startMeter(); output.start(); readDevices() }
        .onReceive(refresh) { _ in readDevices() }
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Caps(title)
            HStack(alignment: .top, spacing: 6) { c() }
        }
    }

    private func label(_ text: String, menu: Bool = true) -> some View {
        HStack(spacing: 2) {
            Text(text).lineLimit(2).multilineTextAlignment(.center)
            if menu { Image(systemName: "chevron.down").font(.system(size: 6, weight: .bold)) }
        }
        .font(Signal.sans(9)).foregroundStyle(menu ? Signal.inkMuted : Signal.inkSubtle)
        .frame(maxWidth: .infinity, minHeight: 24)
    }

    private var outputName: String {
        if output.missing || output.resolvedUID == nil { return output.chosenName.isEmpty ? "Mac default: \(output.defaultName)" : output.defaultName }
        let d = output.devices.first { $0.uid == output.resolvedUID }
        return (d?.name ?? output.chosenName) + ((d?.channels ?? 0) > 2 ? " · 1–2" : "")
    }

    private var outputMenu: AnyView {
        AnyView(Menu {
            Button("The Mac's default (\(output.defaultName))") { output.choose(nil) }
            Divider()
            ForEach(output.devices) { d in
                Button((d.uid == output.resolvedUID ? "✓ " : "") + d.name) { output.choose(d) }
            }
        } label: { label(outputName) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help("Where Churchfront Screens sends its sound"))
    }

    /// The singer's input and channel, as a label.
    private var singerName: String {
        let c = store.show.control
        let name = c.vocalDevice.isEmpty ? "Default input" : (ins.first { $0.uid == c.vocalDevice }?.name ?? "Not connected")
        return name + (c.vocalChannel == 0 ? " · all" : " · ch \(c.vocalChannel)")
    }

    private var guideMenu: AnyView {
        let c = store.show.control
        let name = c.guideDevice.isEmpty ? "Default input" : (ins.first { $0.uid == c.guideDevice }?.name ?? "Not connected")
        let ch = c.guideChannel == 0 ? "all" : "ch \(c.guideChannel)"
        return AnyView(Menu {
            Button(c.guideEnabled ? "Stop listening" : "Listen for the guide") { setGuide { $0.guideEnabled.toggle() } }
            Divider()
            Button((c.guideDevice.isEmpty ? "✓ " : "") + "The Mac's default input") { setGuide { $0.guideDevice = "" } }
            ForEach(ins) { d in
                Button((d.uid == c.guideDevice ? "✓ " : "") + d.name) { setGuide { $0.guideDevice = d.uid } }
            }
            Divider()
            Menu("Channel: \(ch)") {
                Button("All, mixed") { setGuide { $0.guideChannel = 0 } }
                let max = ins.first { $0.uid == c.guideDevice }?.channels ?? 2
                ForEach(1...Swift.max(1, Swift.min(max, 64)), id: \.self) { n in Button("Channel \(n)") { setGuide { $0.guideChannel = n } } }
            }
        } label: { label(name + " · " + ch) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden))
    }

    private func setGuide(_ body: (inout ControlSettings) -> Void) {
        store.editShow { body(&$0.control) }
        GuideInput.shared.apply()
    }

    private var recordMenu: AnyView {
        let name = broadcast.audioDeviceID.flatMap { id in recordDevs.first { $0.id == id }?.name } ?? "No input"
        return AnyView(Menu {
            Button((broadcast.audioDeviceID == nil ? "✓ " : "") + "No sound") { broadcast.audioDeviceID = nil }
            ForEach(recordDevs, id: \.id) { d in
                Button((d.id == broadcast.audioDeviceID ? "✓ " : "") + d.name) { broadcast.audioDeviceID = d.id }
            }
        } label: { label(name) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help("The input recorded and streamed with the program (changes take effect on the next start)"))
    }
}

/// One channel strip: name, device, meter (with a fader for outputs), level, and mute or state.
private struct Strip: View {
    var name: String
    var device: AnyView
    var levels: (Float, Float)
    var fader: Binding<Float>? = nil
    var muted: Binding<Bool>? = nil
    var state: String? = nil
    var stateOn = false
    var help: String
    var main = false

    var body: some View {
        VStack(spacing: 5) {
            Text(name).font(Signal.sans(11, .semibold)).lineLimit(1)
            device
            HStack(alignment: .center, spacing: 7) {
                if let fader { VFader(value: fader).help("Drag to set the \(name) level. Double-click for 0 dB.") }
                VMeter(levels: (muted?.wrappedValue ?? false) ? (-80, -80) : levels, width: 4)
            }
            .frame(height: 84)
            Text(readout).font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle)
            if let muted {
                Button { muted.wrappedValue.toggle() } label: {
                    Text("M").font(Signal.sans(9, .bold)).frame(width: 26, height: 16)
                        .foregroundStyle(muted.wrappedValue ? Color.black : Signal.inkMuted)
                        .background(RoundedRectangle(cornerRadius: 3).fill(muted.wrappedValue ? Signal.warning : Signal.surfaceRaised))
                }.buttonStyle(.plain).help(muted.wrappedValue ? "Unmute \(name)" : "Mute \(name)")
            } else if let state {
                Text(state).font(Signal.sans(9, .semibold)).lineLimit(1)
                    .foregroundStyle(stateOn ? Signal.success : Signal.inkSubtle)
                    .padding(.horizontal, 5).frame(height: 16)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Signal.surfaceRaised))
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 8)
        .frame(width: 74)
        .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surfaceRaised.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(main ? Signal.lineStrong : .clear))
        .help(help)
    }

    /// The fader's setting in dB for outputs; the peak for inputs.
    private var readout: String {
        if let fader {
            if muted?.wrappedValue == true || fader.wrappedValue <= 0.001 { return "–∞" }
            let db = 20 * log10(fader.wrappedValue)
            return abs(db) < 0.05 ? "0.0" : String(format: "%.1f", db)
        }
        let p = max(levels.0, levels.1)
        return p <= -60 ? "–∞" : String(format: "%.0f", p)
    }
}

/// An upright fader, 0 to 1 (unity at the top), drag or scroll; double-click for unity.
private struct VFader: View {
    @Binding var value: Float

    var body: some View {
        GeometryReader { g in
            let h = g.size.height - 10
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 1.5).fill(Signal.surfaceSunken).frame(width: 3).frame(maxHeight: .infinity)
                RoundedRectangle(cornerRadius: 2).fill(Signal.ink.opacity(0.85))
                    .frame(width: 16, height: 10)
                    .offset(y: h * CGFloat(1 - pos))
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                let p = 1 - Float(max(0, min(1, (d.location.y - 5) / h)))
                value = Self.gain(p)
            })
            .onTapGesture(count: 2) { value = 1 }
        }
        .frame(width: 18)
    }

    /// Fader travel to gain on a dB curve: the top is 0 dB, three quarters down about -30, the foot silence.
    private var pos: Float { value <= 0.0001 ? 0 : max(0, min(1, (20 * log10(value) + 60) / 60)) }
    static func gain(_ p: Float) -> Float { p <= 0.01 ? 0 : pow(10, (p * 60 - 60) / 20) }
}
