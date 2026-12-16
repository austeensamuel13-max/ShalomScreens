import Foundation

/// Turns pasted lyrics into groups and slides.
///
///     [Verse 1]            a line in brackets, or a line that is only a
///     Amazing grace...     known section name ("Chorus", "Verse 2:"),
///                          starts a group
///     (blank line)         starts a new slide in the same group
///
/// `linesPerSlide` splits long stanzas (0 keeps each stanza whole).
enum LyricParser {
    static let sectionWords = ["verse", "chorus", "pre-chorus", "prechorus", "pre chorus", "bridge", "tag",
                               "intro", "outro", "ending", "interlude", "instrumental", "vamp", "refrain",
                               "turnaround", "title", "hook"]

    static func sectionName(_ line: String) -> String? {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[") && t.hasSuffix("]") { return String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces) }
        if t.hasSuffix(":") { t.removeLast() }
        let lower = t.lowercased()
        for w in sectionWords where lower == w || lower.hasPrefix(w + " ") {
            let rest = lower.dropFirst(w.count).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty || rest.allSatisfy({ $0.isNumber || $0 == "x" || $0 == " " }) {
                return t.capitalized
            }
        }
        return nil
    }

    static func parse(_ text: String, linesPerSlide: Int = 0) -> [SlideGroup] {
        var groups: [SlideGroup] = []
        var current: SlideGroup? = nil
        var stanza: [String] = []
        var seen: [String: Int] = [:]

        func flushStanza() {
            guard !stanza.isEmpty else { return }
            if current == nil {
                current = SlideGroup(name: "Verse 1", color: SlideGroup.defaultColor(for: "Verse"))
            }
            let chunks: [[String]]
            if linesPerSlide > 0 {
                chunks = stride(from: 0, to: stanza.count, by: linesPerSlide).map {
                    Array(stanza[$0..<min($0 + linesPerSlide, stanza.count)])
                }
            } else {
                chunks = [stanza]
            }
            for c in chunks { current!.slides.append(.text(c.joined(separator: "\n"))) }
            stanza = []
        }
        func flushGroup() {
            flushStanza()
            if let g = current, !g.slides.isEmpty { groups.append(g) }
            current = nil
        }

        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let name = sectionName(line) {
                flushGroup()
                seen[name, default: 0] += 1
                current = SlideGroup(name: name, color: SlideGroup.defaultColor(for: name))
            } else if line.isEmpty {
                flushStanza()
            } else {
                stanza.append(line)
            }
        }
        flushGroup()

        // A section sung twice ("Chorus" after verse 2 with no words) is the
        // same group; the arrangement repeats it.
        var merged: [SlideGroup] = []
        for g in groups {
            if let i = merged.firstIndex(where: { $0.name == g.name }), merged[i].slides.map(\.plainText) == g.slides.map(\.plainText) {
                _ = i
            } else {
                merged.append(g)
            }
        }
        return merged
    }
}

enum Defaults {
    static let lyricsThemeID = UUID(uuidString: "5E0F4C1A-0001-4000-8000-000000000001")!
    static let lowerThirdThemeID = UUID(uuidString: "5E0F4C1A-0001-4000-8000-000000000002")!
    static let messageThemeID = UUID(uuidString: "5E0F4C1A-0001-4000-8000-000000000003")!
    static let audienceID = UUID(uuidString: "5E0F4C1A-0002-4000-8000-000000000001")!
    static let streamID = UUID(uuidString: "5E0F4C1A-0002-4000-8000-000000000002")!
    static let stageID = UUID(uuidString: "5E0F4C1A-0002-4000-8000-000000000003")!
    static let countdownTimerID = UUID(uuidString: "5E0F4C1A-0003-4000-8000-000000000001")!
    static let serviceTimerID = UUID(uuidString: "5E0F4C1A-0003-4000-8000-000000000002")!

    static func show() -> ShowConfig {
        var s = ShowConfig()

        var lyrics = Theme(name: "Worship Lyrics")
        lyrics.id = lyricsThemeID
        lyrics.text.size = 88
        lyrics.text.weight = 700
        lyrics.background = .clear          // lyrics sit over whatever the media layer plays

        var lower = Theme(name: "Lower Third")
        lower.id = lowerThirdThemeID
        lower.text.size = 58
        lower.text.vAlign = .bottom
        lower.textBox = Box(x: 160, y: 760, w: 1600, h: 250)
        lower.background = .clear

        var message = Theme(name: "Sermon")
        message.id = messageThemeID
        message.text.size = 76
        message.text.hAlign = .leading
        message.text.weight = 800
        message.background = .midnight

        s.themes = [lyrics, lower, message]

        s.screens = [
            ScreenConfig(id: audienceID, name: "Front Screens", role: .audience, output: .none),
            ScreenConfig(id: streamID, name: "Stream", role: .audience, output: .none),
            ScreenConfig(id: stageID, name: "Stage", role: .stage, output: .none),
        ]

        var service = Look(name: "Service")
        service.screens[streamID] = ScreenLook(layers: [.slide, .props, .messages], themeID: lowerThirdThemeID)
        var lyricsOnly = Look(name: "Lyrics only")
        lyricsOnly.screens[audienceID] = ScreenLook(layers: [.slide, .messages])
        lyricsOnly.screens[streamID] = ScreenLook(layers: [.slide], themeID: lowerThirdThemeID)
        var preservice = Look(name: "Pre-service")
        preservice.screens[streamID] = ScreenLook(layers: [.media, .announcements])
        s.looks = [service, lyricsOnly, preservice]
        s.lookID = service.id

        s.timers = [
            TimerDef(id: countdownTimerID, name: "Service Countdown", kind: .countdown, duration: 300),
            TimerDef(id: serviceTimerID, name: "Service Clock", kind: .elapsed),
        ]

        s.stageLayouts = [stageLayout()]
        s.screens[2].stageLayoutID = s.stageLayouts[0].id

        s.messages = [
            MessageDef(name: "Parent Page", template: "Parent of {Child}, please come to the kids check in"),
            MessageDef(name: "Vehicle", template: "{Message=Owner of a }"),
        ]

        var logo = Prop(name: "Corner Bug")
        logo.elements = [SlideElement(kind: .text, text: "LIVE", box: Box(x: 1680, y: 60, w: 180, h: 70),
                                      style: {
                                          var t = TextStyle(); t.size = 34; t.weight = 800; t.color = .midnight; t.shadow = false
                                          return t
                                      }(), fill: .refresh, cornerRadius: 12)]
        s.props = [logo]

        s.macros = [
            Macro(name: "Walk-in", color: .refresh, actions: [.setLook(preservice.id), .clear(.slide), .startTimer(countdownTimerID)]),
            Macro(name: "Service", color: .grey, actions: [.setLook(service.id), .clear(.announcements), .startTimer(serviceTimerID)]),
            Macro(name: "Clear all", color: .grey, actions: [.clearAll]),
        ]
        return s
    }

    static func stageLayout() -> StageLayout {
        var st = StageLayout(name: "Band")
        st.items = [
            StageItem(kind: .currentText, box: Box(x: 40, y: 40, w: 1180, h: 640), size: 72),
            StageItem(kind: .nextText, box: Box(x: 40, y: 700, w: 1180, h: 340), size: 48, color: .refresh),
            StageItem(kind: .groupName, box: Box(x: 1260, y: 40, w: 620, h: 100), size: 54, color: .refresh),
            StageItem(kind: .nextGroup, box: Box(x: 1260, y: 150, w: 620, h: 80), size: 38, color: .grey),
            StageItem(kind: .clock, box: Box(x: 1260, y: 260, w: 620, h: 140), size: 96),
            StageItem(kind: .timer, box: Box(x: 1260, y: 420, w: 620, h: 140), size: 96, color: .refresh, timerID: countdownTimerID),
            StageItem(kind: .stageMessage, box: Box(x: 1260, y: 600, w: 620, h: 440), size: 54, color: .refresh),
        ]
        return st
    }

    /// Fills anything a hand-edited or older show file is missing.
    static func repair(_ s: inout ShowConfig) {
        if s.themes.isEmpty { s.themes = show().themes }
        if s.screens.isEmpty { s.screens = show().screens }
        if s.looks.isEmpty { s.looks = [Look(name: "Service")] }
        if s.look(s.lookID) == nil { s.lookID = s.looks[0].id }
        if s.stageLayouts.isEmpty { s.stageLayouts = [stageLayout()] }
        // A stage item that runs off the canvas clips its words (a Band layout with its current slide at x 40 and
        // 1920 wide, test report): keep every box inside the 1920 by 1080 stage.
        for li in s.stageLayouts.indices {
            for ii in s.stageLayouts[li].items.indices {
                var b = s.stageLayouts[li].items[ii].box
                b.x = min(max(0, b.x), canvasSize.width - 40); b.y = min(max(0, b.y), canvasSize.height - 40)
                b.w = min(b.w, canvasSize.width - b.x); b.h = min(b.h, canvasSize.height - b.y)
                if b != s.stageLayouts[li].items[ii].box { s.stageLayouts[li].items[ii].box = b }
            }
        }
        // Earlier starter shows opened Front Screens in a test window at launch.
        // Nothing goes out now until a screen is chosen in Screen Setup.
        if !UserDefaults.standard.bool(forKey: "screensMigrated1") {
            for i in s.screens.indices where s.screens[i].id == audienceID && s.screens[i].output == .window {
                s.screens[i].output = .none
            }
            UserDefaults.standard.set(true, forKey: "screensMigrated1")
        }
    }

    static func presentations(themes: [Theme]) -> [Presentation] {
        let amazing = """
        [Verse 1]
        Amazing grace how sweet the sound
        That saved a wretch like me

        I once was lost but now am found
        Was blind but now I see

        [Verse 2]
        'Twas grace that taught my heart to fear
        And grace my fears relieved

        How precious did that grace appear
        The hour I first believed

        [Verse 3]
        Through many dangers toils and snares
        I have already come

        'Tis grace hath brought me safe thus far
        And grace will lead me home

        [Verse 4]
        When we've been there ten thousand years
        Bright shining as the sun

        We've no less days to sing God's praise
        Than when we'd first begun
        """
        let holy = """
        [Verse 1]
        Holy, holy, holy! Lord God Almighty!
        Early in the morning our song shall rise to Thee

        Holy, holy, holy! Merciful and mighty!
        God in three Persons, blessed Trinity!

        [Verse 2]
        Holy, holy, holy! All the saints adore Thee
        Casting down their golden crowns around the glassy sea

        Cherubim and seraphim falling down before Thee
        Which wert, and art, and evermore shalt be

        [Verse 3]
        Holy, holy, holy! Lord God Almighty!
        All Thy works shall praise Thy name in earth and sky and sea

        Holy, holy, holy! Merciful and mighty!
        God in three Persons, blessed Trinity!
        """
        let doxology = """
        [Verse]
        Praise God from whom all blessings flow
        Praise Him all creatures here below

        Praise Him above ye heavenly host
        Praise Father, Son and Holy Ghost

        [Tag]
        Amen, amen
        """
        var a = Presentation(name: "Amazing Grace", kind: .song, groups: LyricParser.parse(amazing))
        a.themeID = lyricsThemeID
        a.ccli = CCLIInfo(songNumber: "22025", author: "John Newton", publisher: "Public Domain", copyrightYear: "1779")
        var h = Presentation(name: "Holy, Holy, Holy", kind: .song, groups: LyricParser.parse(holy))
        h.themeID = lyricsThemeID
        h.ccli = CCLIInfo(songNumber: "1156", author: "Reginald Heber, John Bacchus Dykes", publisher: "Public Domain", copyrightYear: "1826")
        var d = Presentation(name: "Doxology", kind: .song, groups: LyricParser.parse(doxology))
        d.themeID = lyricsThemeID

        var welcome = Presentation(name: "Welcome", kind: .announcement)
        welcome.themeID = messageThemeID
        welcome.loops = true
        welcome.groups = [SlideGroup(name: "Announcements", color: SlideGroup.defaultColor(for: "Title"), slides: [
            .text("Welcome home", label: "Welcome"),
            .text("Connect Card\nScan the code on your seat", label: "Connect"),
            .text("Kids check in opens 20 minutes before service", label: "Kids"),
        ])]
        for i in welcome.groups[0].slides.indices { welcome.groups[0].slides[i].autoAdvance = 8 }

        var sermon = Presentation(name: "Sermon", kind: .message)
        sermon.themeID = messageThemeID
        sermon.groups = [
            SlideGroup(name: "Title", color: SlideGroup.defaultColor(for: "Title"), slides: [.text("Grace That Leads Us Home", label: "Title")]),
            SlideGroup(name: "Scripture", color: SlideGroup.defaultColor(for: "Scripture"), slides: [
                .text("For it is by grace you have been saved, through faith\n\nEphesians 2:8", label: "Ephesians 2:8"),
            ]),
            SlideGroup(name: "Point 1", color: SlideGroup.defaultColor(for: "Point"), slides: [.text("Grace finds us")]),
            SlideGroup(name: "Point 2", color: SlideGroup.defaultColor(for: "Point"), slides: [.text("Grace keeps us")]),
        ]
        return [a, h, d, welcome, sermon]
    }

    static func playlists(_ ps: [Presentation]) -> [Playlist] {
        func item(_ name: String) -> PlaylistItem? {
            ps.first { $0.name == name }.map { PlaylistItem(kind: .presentation($0.id)) }
        }
        var pl = Playlist(name: "Sunday", date: Date())
        pl.items = [
            PlaylistItem(kind: .header("Pre-service")), item("Welcome"),
            PlaylistItem(kind: .header("Worship")), item("Holy, Holy, Holy"), item("Amazing Grace"),
            PlaylistItem(kind: .header("Message")), item("Sermon"),
            PlaylistItem(kind: .header("Response")), item("Doxology"),
        ].compactMap { $0 }
        return [pl]
    }
}

extension ShowConfig {
    func look(_ id: UUID?) -> Look? { looks.first { $0.id == id } }
}
