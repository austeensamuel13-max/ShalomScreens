import SwiftUI

/// Churchfront Sync, for the operator: which playback app is connected, the
/// song and section it is in, and the switches for following and recording.
struct SyncTool: View {
    var sync = PlaybackSync.shared
    var store = Store.shared
    @State private var adjusting = false
    @State private var listening: String? = nil
    @State private var listenNote: String? = nil
    @State private var confirmTidy = false

    /// The song to time: the one playing, else the one open.
    /// The song to time: the one open in the slide grid, else the one Director has loaded; never one since deleted
    /// (after replacing Great Things, Time from audio aimed at the deleted copy).
    private var songID: UUID? {
        [UIState.shared.presentationID, sync.presentationID].compactMap { $0 }
            .first { Store.shared.presentation($0).map { $0.kind == .song } ?? false }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                let all = sync.directors + sync.peers
                Badge(text: all.isEmpty ? "No playback app" : "Connected", tone: all.isEmpty ? .neutral : .success, dot: true)
                Spacer()
                Text(all.joined(separator: ", ")).font(Signal.sans(11)).foregroundStyle(Signal.inkMuted).lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(sync.song ?? "Nothing cued").font(Signal.sans(15, .semibold)).lineLimit(1)
                    Spacer()
                    Text(Self.time(sync.position)).font(Signal.mono(15)).foregroundStyle(sync.playing ? Signal.ink : Signal.inkMuted)
                }
                HStack(spacing: 10) {
                    if let s = sync.section { LabelText(s, size: 11).foregroundStyle(Signal.accent) }
                    if let k = sync.songKey { Text("Key \(k)").font(Signal.sans(11)).foregroundStyle(Signal.inkMuted) }
                    if let b = sync.bpm { Text("\(Int(b.rounded())) BPM").font(Signal.sans(11)).foregroundStyle(Signal.inkMuted) }
                    Spacer()
                    Text(sync.playing ? "Playing" : "Stopped").font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
                }
                if sync.song != nil && sync.presentationID == nil {
                    Text("This song isn't in the library, so no slides will follow it.")
                        .font(Signal.sans(11)).foregroundStyle(Signal.warning)
                }
            }
            .padding(10).background(RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceRaised))

            Toggle("Slides follow the tracks", isOn: Binding(get: { store.show.control.followPlayback },
                                                            set: { v in store.editShow { $0.control.followPlayback = v } }))
                .toggleStyle(.switch).controlSize(.small).font(Signal.bodySm)
            Toggle("Services follow Churchfront Tracks' setlists", isOn: Binding(get: { store.show.control.syncServicesWithDirector },
                                                                      set: { v in store.editShow { $0.control.syncServicesWithDirector = v } }))
                .toggleStyle(.switch).controlSize(.small).font(Signal.bodySm)
                .help("Churchfront Tracks owns the set. Each Churchfront Tracks setlist is a service here: its songs fill the service's Worship section, in Churchfront Tracks' order, matched by Churchfront Tracks' link, then CCLI number, then title. Changes there come back from Churchfront Tracks; everything else in the service stays yours.")
            // Services whose Director setlist was deleted ("(not in Director)"): tidied away on request, after a
            // confirmation (A2: they piled up).
            let orphans = store.show.playlists.filter { $0.directorSetlistID == nil && $0.name.hasSuffix(ServiceSync.orphanSuffix) }
            if !orphans.isEmpty {
                HStack {
                    Text("\(orphans.count) service\(orphans.count == 1 ? "" : "s") no longer in Churchfront Tracks").font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
                    Spacer()
                    PillButton(title: "Remove", quiet: true) { confirmTidy = true }
                }
                .confirmationDialog("Remove \(orphans.count) service\(orphans.count == 1 ? "" : "s") whose setlist was deleted in Churchfront Tracks?",
                                    isPresented: $confirmTidy) {
                    Button("Remove \(orphans.count)", role: .destructive) {
                        let ids = Set(orphans.map(\.id))
                        store.editShow { $0.playlists.removeAll { ids.contains($0.id) } }
                    }
                } message: { Text(orphans.map(\.name).prefix(6).joined(separator: ", ") + (orphans.count > 6 ? ", ..." : "") + ". Songs and slides are not touched.") }
            }
            // The Director address and the guide and MIDI setup are in Settings,
            // Automation and Control. Here: the switches, and the slide lead, which gets nudged mid-song.
            HStack(spacing: 6) {
                Text("Slides come up").font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
                Stepper(value: Binding(get: { store.show.control.slideLead }, set: { v in store.editShow { $0.control.slideLead = (v * 10).rounded() / 10 } }),
                        in: 0...3, step: 0.1) {
                    Text(String(format: "%.1f s early", store.show.control.slideLead)).font(Signal.mono(11))
                }
                .help("How far ahead of the singing every timed slide comes up. Raise it if words appear late, lower it if they come up too soon. Applies to every song.")
            }
            Toggle("Follow the guide track", isOn: Binding(get: { store.show.control.guideEnabled },
                                                           set: { v in store.editShow { $0.control.guideEnabled = v }; GuideInput.shared.apply() }))
                .toggleStyle(.switch).controlSize(.small).font(Signal.bodySm)
            if store.show.control.guideEnabled {
                Text(GuideInput.shared.status).font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle)
            }
            Toggle("Sections from MIDI", isOn: Binding(get: { store.show.control.midiSectionsEnabled },
                                                       set: { v in store.editShow { $0.control.midiSectionsEnabled = v } }))
                .toggleStyle(.switch).controlSize(.small).font(Signal.bodySm)
            HStack {
                Spacer()
                OpenSettingsButton(title: "Set up in Settings", page: .automation)
            }
            HStack(spacing: 8) {
                PillButton(title: sync.recording ? "Stop recording" : "Record timing", active: sync.recording) { sync.recording.toggle() }
                    .disabled(sync.presentationID == nil)
                PillButton(title: listening == nil ? "Time \(songID.flatMap { store.presentation($0)?.name } ?? "the song") from audio…" : "Listening…", quiet: true) { chooseAudio() }
                    .disabled(songID == nil || listening != nil || sync.recording)
                    .help("Listen to the song's vocal stems or recording once, and time every slide to where it's sung")
                if songID != nil {
                    PillButton(title: "Adjust timing…", quiet: true) { adjusting = true }
                        .sheet(isPresented: $adjusting) { if let id = songID { TimingEditor(presentationID: id) } }
                }
                if sync.timedSlides > 0 {
                    PillButton(title: "Clear timing", quiet: true) { sync.clearTiming() }
                }
                Spacer()
            }
            if let note = listening ?? listenNote {
                Text(note).font(Signal.sans(11)).foregroundStyle(listening == nil ? Signal.ink : Signal.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(sync.recording
                 ? "Click each slide as the band reaches it. Each one saves its time in the track."
                 : (sync.timedSlides > 0
                    ? (sync.timedFromMap
                       ? "\(sync.timedSlides) slides are timed from the playback app's song map. Jump anywhere in the track and the slides follow."
                       : "\(sync.timedSlides) slides are timed by hand to this song's track.")
                    : "Untimed songs follow the playback app's sections (Verse 1, Chorus). Record timing to land every slide."))
                .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)

            Text(sync.status).font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle)
        }
    }

    /// Choose the song's stem folder (Director's own copy when it runs here) and, optionally, its original
    /// recording, then listen.
    private func chooseAudio() {
        guard let id = songID else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        panel.message = "Choose the song's stem folder, its original recording, or both. Vocal stems and the recording are heard; click, guide and instruments are skipped."
        panel.prompt = "Listen"
        if let f = DirectorFeed.shared.songFolder { panel.directoryURL = f.deletingLastPathComponent(); panel.nameFieldStringValue = f.lastPathComponent }
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        listen(id, panel.urls)
    }

    private func listen(_ id: UUID, _ urls: [URL]) {
        listening = "Getting ready to listen"; listenNote = nil
        Task { @MainActor in
            do {
                let r = try await LyricTiming.run(presentation: id, picked: urls, bpm: sync.presentationID == id ? sync.bpm : nil) { listening = $0 }
                listenNote = "Timed \(r.cues.count) of \(r.total) slides: \(r.heard) of \(r.worded) sung slides placed where they're sung, the rest between them."
                    + (r.offset.map { String(format: " The recording was lined up %.2f s to the track.", $0) } ?? "")
            } catch {
                listenNote = error.localizedDescription
            }
            listening = nil
        }
    }

    static func time(_ t: Double) -> String {
        let s = max(0, Int(t))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Following any track app by its guide track: which input the guide comes in on, and when a call's
/// section starts.
struct GuideSection: View {
    var store = Store.shared
    var guide = GuideInput.shared
    @State private var devices: [AudioInputs.Device] = []

    private func edit(_ body: @escaping (inout ControlSettings) -> Void) {
        store.editShow { body(&$0.control) }
        GuideInput.shared.apply()
    }

    var body: some View {
        let c = store.show.control
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Follow the guide track", isOn: Binding(get: { c.guideEnabled }, set: { v in edit { $0.guideEnabled = v } }))
                .toggleStyle(.switch).controlSize(.small).font(Signal.bodySm)
                .help("For MultiTracks Playback, Prime, Ableton or any track app: route its guide (cue) output into this Mac. Churchfront Screens hears the section calls (\"Verse 2\", \"Chorus, two, three, four\") on this Mac and puts up each section of the open song.")
            if c.guideEnabled {
                // The input is set in Settings, Audio; here it's shown, with the way there.
                HStack(spacing: 6) {
                    Text("Input").font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
                    Text((c.guideDevice.isEmpty ? "Mac default" : devices.first { $0.uid == c.guideDevice }?.name ?? "Not connected")
                         + (c.guideChannel == 0 ? ", all channels" : ", channel \(c.guideChannel)"))
                        .font(Signal.sans(11, .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    OpenSettingsButton(title: "Change", page: .audio)
                }
                HStack(spacing: 6) {
                    Text("Section starts").font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
                    Picker("", selection: Binding(get: { c.guideTiming }, set: { v in edit { $0.guideTiming = v } })) {
                        Text("After the count").tag("count")
                        Text("Bars after the call").tag("bars")
                        Text("Seconds after the call").tag("seconds")
                        Text("On the call").tag("call")
                    }.labelsHidden().frame(maxWidth: 170)
                    if c.guideTiming == "bars" {
                        Stepper(value: Binding(get: { c.guideBars }, set: { v in edit { $0.guideBars = v } }), in: 0.5...4, step: 0.5) {
                            Text(String(format: "%.1f", c.guideBars)).font(Signal.mono(11))
                        }
                    } else if c.guideTiming != "call" {
                        Stepper(value: Binding(get: { c.guideSeconds }, set: { v in edit { $0.guideSeconds = (v * 10).rounded() / 10 } }), in: 0...8, step: 0.25) {
                            Text(String(format: "%.2f s", c.guideSeconds)).font(Signal.mono(11))
                        }
                        .help(c.guideTiming == "count" ? "For a guide that names the section without counting: this long after the call (or a bar, when the tempo is known)." : "")
                    }
                }
                .help("The guide speaks a bar or so before the section. After the count: on the beat after \"two, three, four\" (MultiTracks), or for a guide that doesn't count, a bar after the call at the song's tempo, else the seconds set here.")
                Toggle("A count with no name moves to the next section", isOn: Binding(get: { c.guideCountAdvances }, set: { v in edit { $0.guideCountAdvances = v } }))
                    .toggleStyle(.switch).controlSize(.mini).font(Signal.sans(11))
                    .help("When the section's name isn't heard but the count is, the next section of the song goes up.")
                Text(guide.status).font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle)
                ForEach(Array(guide.calls.enumerated()), id: \.offset) { _, line in
                    Text(line).font(Signal.mono(10)).foregroundStyle(Signal.inkMuted).lineLimit(1)
                }
            }
        }
        .onAppear { devices = AudioInputs.inputs() }
    }
}

/// MIDI section markers and MIDI clock: notes or program changes from a track app put up sections.
struct MIDISectionsSection: View {
    var store = Store.shared
    @State private var showTable = false

    private func edit(_ body: @escaping (inout ControlSettings) -> Void) { store.editShow { body(&$0.control) } }

    var body: some View {
        let c = store.show.control
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Sections from MIDI", isOn: Binding(get: { c.midiSectionsEnabled }, set: { v in edit { $0.midiSectionsEnabled = v } }))
                .toggleStyle(.switch).controlSize(.small).font(Signal.bodySm)
                .help("A note or program change from the track app (MultiTracks Playback, Prime, Ableton) at each section puts up that section of the open song. Any MIDI source Churchfront Screens listens to; the IAC bus works on one Mac.")
            if c.midiSectionsEnabled {
                HStack(spacing: 6) {
                    Text("Channel").font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
                    Picker("", selection: Binding(get: { c.midiSectionChannel }, set: { v in edit { $0.midiSectionChannel = v } })) {
                        Text("Any").tag(0)
                        ForEach(1...16, id: \.self) { Text("\($0)").tag($0) }
                    }.labelsHidden().frame(maxWidth: 70)
                    PillButton(title: showTable ? "Hide notes" : "Notes and sections…", quiet: true) { showTable.toggle() }
                    PillButton(title: "Defaults", quiet: true) { edit { $0.midiSections = MIDISections.defaultNames } }
                }
                if showTable {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(c.midiSections.enumerated()), id: \.offset) { i, name in
                            HStack(spacing: 6) {
                                Text("\(i)").font(Signal.mono(11)).frame(width: 28, alignment: .trailing).foregroundStyle(Signal.inkMuted)
                                TextField("", text: Binding(get: { name }, set: { v in edit { if $0.midiSections.indices.contains(i) { $0.midiSections[i] = v } } }))
                                    .textFieldStyle(.roundedBorder).font(Signal.sans(11))
                            }
                        }
                        HStack {
                            PillButton(title: "Add", quiet: true) { edit { if $0.midiSections.count < 128 { $0.midiSections.append("") } } }
                            PillButton(title: "Remove last", quiet: true) { edit { if !$0.midiSections.isEmpty { $0.midiSections.removeLast() } } }
                        }
                    }
                    Text("Note or program number, then the section. \"Next\" is the song's next section; blank does nothing.")
                        .font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle)
                }
            }
            Toggle("Tempo from MIDI clock", isOn: Binding(get: { c.midiClockTempo }, set: { v in edit { $0.midiClockTempo = v } }))
                .toggleStyle(.switch).controlSize(.mini).font(Signal.sans(11))
            if c.midiClockTempo {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(MIDIClock.shared.bpm.map { String(format: "MIDI clock %.1f BPM", $0) } ?? "No MIDI clock")
                        .font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle)
                }
            }
        }
    }
}

/// Follow ProPresenter: its live slide put up here, for one output beside ProPresenter. Reads ProPresenter's
/// published network API (GET only); nothing in ProPresenter is changed.
struct ProPresenterFollowSection: View {
    var store = Store.shared
    var follow = ProPresenterFollow.shared

    static let about = "ProPresenter keeps the room; Churchfront Screens shows the same song and slide on its own outputs (a stream, a stage display) when this library has the song. ProPresenter is only read, through its published network API, never changed."

    private func edit(_ body: @escaping (inout ControlSettings) -> Void) {
        store.editShow { body(&$0.control) }
        ProPresenterFollow.shared.apply()
    }

    var body: some View {
        let c = store.show.control
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Follow ProPresenter", isOn: Binding(get: { c.proPresenterFollow }, set: { v in edit { $0.proPresenterFollow = v } }))
                .toggleStyle(.switch).controlSize(.small).font(Signal.bodySm)
                .help(Self.about + " Needs Network enabled in ProPresenter's settings.")
            if c.proPresenterFollow {
                HStack(spacing: 6) {
                    Text("ProPresenter").font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
                    TextField("On this Mac", text: Binding(get: { c.proPresenterFollowAddress }, set: { v in edit { $0.proPresenterFollowAddress = v } }))
                        .textFieldStyle(.roundedBorder).font(Signal.sans(11))
                        .help("Blank for ProPresenter on this Mac (its port is found). On another Mac: its address and port from ProPresenter's Network settings, such as 192.168.1.15:49464.")
                }
                Text(follow.status).font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle)
                if let f = follow.following { Text(f).font(Signal.mono(10)).foregroundStyle(Signal.inkMuted).lineLimit(1) }
            }
        }
    }
}
