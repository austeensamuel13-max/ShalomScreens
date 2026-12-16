import Foundation
import SwiftUI

// MARK: - Basics

/// Every size in a slide is in design points on a 1920 by 1080 canvas.
/// Screens scale that canvas to their own resolution.
let canvasSize = CGSize(width: 1920, height: 1080)

struct RGBA: Codable, Hashable {
    var r: Double, g: Double, b: Double, a: Double = 1

    static let white = RGBA(r: 1, g: 1, b: 1)
    static let black = RGBA(r: 0, g: 0, b: 0)
    static let clear = RGBA(r: 0, g: 0, b: 0, a: 0)
    // Brand
    static let midnight = RGBA(r: 9 / 255, g: 14 / 255, b: 20 / 255)
    static let grey = RGBA(r: 230 / 255, g: 231 / 255, b: 232 / 255)
    static let refresh = RGBA(r: 202 / 255, g: 231 / 255, b: 249 / 255)

    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
    var hexString: String { String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())) }

    init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
        self.init(r: Double(ns.redComponent), g: Double(ns.greenComponent),
                  b: Double(ns.blueComponent), a: Double(ns.alphaComponent))
    }

    /// "#RRGGBB" or "#RRGGBBAA"
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        if s.count == 6 {
            self.init(r: Double((v >> 16) & 0xff) / 255, g: Double((v >> 8) & 0xff) / 255, b: Double(v & 0xff) / 255)
        } else {
            self.init(r: Double((v >> 24) & 0xff) / 255, g: Double((v >> 16) & 0xff) / 255,
                      b: Double((v >> 8) & 0xff) / 255, a: Double(v & 0xff) / 255)
        }
    }
}

/// A rectangle in canvas points.
struct Box: Codable, Hashable {
    var x: Double, y: Double, w: Double, h: Double
    static let full = Box(x: 0, y: 0, w: canvasSize.width, h: canvasSize.height)
    static let safe = Box(x: 120, y: 90, w: 1680, h: 900)
    static let lowerThird = Box(x: 120, y: 760, w: 1680, h: 260)
    var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
}

enum HAlign: String, Codable, CaseIterable { case leading, center, trailing }
enum VAlign: String, Codable, CaseIterable { case top, middle, bottom }

struct TextStyle: Codable, Hashable {
    var font: String = "Figtree"
    var weight: Int = 700                 // 100 to 900
    var italic: Bool = false
    var size: Double = 88
    var color: RGBA = .white
    var hAlign: HAlign = .center
    var vAlign: VAlign = .middle
    var lineSpacing: Double = 8
    var uppercase: Bool = false
    var shadow: Bool = true
    var outline: Double = 0               // points, 0 is none
    var outlineColor: RGBA = .black
    var shrinkToFit: Bool = true
    // Text effects. Each is nil or zero for "none", so older libraries draw as before.
    var tracking: Double = 0              // letter spacing, points
    var shadowStyle: TextShadow? = nil    // the shadow's look when `shadow` is on; nil is the classic soft one
    var glow: TextGlow? = nil
    var gradient: TextGradient? = nil     // the color fades to this one
    var lineBox: LineBox? = nil           // a box behind each line, as captions and lower thirds do
    var animation: TextAnimation? = nil   // the build when the words go live
    var capitalization: Capitalization = .asTyped   // beside `uppercase` (All caps)
    var scroll: TextScroll? = nil         // the words run across or up the box, as a ticker
    var list: ListStyle = .none           // a bullet or a number before each paragraph

    init() {}

    init(from decoder: Decoder) throws {
        // Lenient: every field optional, so older libraries keep loading.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TextStyle()
        font = (try? c.decode(String.self, forKey: .font)) ?? d.font
        weight = (try? c.decode(Int.self, forKey: .weight)) ?? d.weight
        italic = (try? c.decode(Bool.self, forKey: .italic)) ?? d.italic
        size = (try? c.decode(Double.self, forKey: .size)) ?? d.size
        color = (try? c.decode(RGBA.self, forKey: .color)) ?? d.color
        hAlign = (try? c.decode(HAlign.self, forKey: .hAlign)) ?? d.hAlign
        vAlign = (try? c.decode(VAlign.self, forKey: .vAlign)) ?? d.vAlign
        lineSpacing = (try? c.decode(Double.self, forKey: .lineSpacing)) ?? d.lineSpacing
        uppercase = (try? c.decode(Bool.self, forKey: .uppercase)) ?? d.uppercase
        shadow = (try? c.decode(Bool.self, forKey: .shadow)) ?? d.shadow
        outline = (try? c.decode(Double.self, forKey: .outline)) ?? d.outline
        outlineColor = (try? c.decode(RGBA.self, forKey: .outlineColor)) ?? d.outlineColor
        shrinkToFit = (try? c.decode(Bool.self, forKey: .shrinkToFit)) ?? d.shrinkToFit
        tracking = (try? c.decode(Double.self, forKey: .tracking)) ?? d.tracking
        shadowStyle = try? c.decode(TextShadow.self, forKey: .shadowStyle)
        glow = try? c.decode(TextGlow.self, forKey: .glow)
        gradient = try? c.decode(TextGradient.self, forKey: .gradient)
        lineBox = try? c.decode(LineBox.self, forKey: .lineBox)
        animation = try? c.decode(TextAnimation.self, forKey: .animation)
        capitalization = (try? c.decode(Capitalization.self, forKey: .capitalization)) ?? .asTyped
        scroll = try? c.decode(TextScroll.self, forKey: .scroll)
        list = (try? c.decode(ListStyle.self, forKey: .list)) ?? .none
    }

    /// The words with this style's capitals.
    func cased(_ s: String) -> String {
        if uppercase { return s.uppercased() }
        switch capitalization {
        case .asTyped: return s
        case .lower: return s.lowercased()
        case .title: return s.capitalized
        case .sentence:
            // A capital at the start of each line.
            return s.split(separator: "\n", omittingEmptySubsequences: false).map { line in
                guard let f = line.first else { return String(line) }
                return f.uppercased() + line.dropFirst().lowercased()
            }.joined(separator: "\n")
        }
    }
}

// MARK: - Media

enum MediaKind: String, Codable { case image, video, audio, color, camera, ndi, window }   // camera: path is "camera:<device id>"; window: "window:<bundle id>|<app>|<title>"

struct MediaRef: Codable, Hashable, Identifiable {
    var id = UUID()
    var path: String                     // absolute path, or "#RRGGBB" for a color
    var kind: MediaKind
    var loop: Bool = true
    var muted: Bool = false
    var adjust: MediaAdjust? = nil       // fit, color, trim, speed; nil is as it is
    var name: String { kind == .color ? path : (kind == .camera ? CameraFeed.name(of: self) : (kind == .ndi ? NDIFeed.shortName(NDIFeed.name(of: self)) : (kind == .window ? WindowFeed.name(of: self) : (path as NSString).lastPathComponent))) }
    var url: URL { URL(fileURLWithPath: path) }

    /// What happens when a video reaches its end (or its out point).
    var endBehavior: MediaAdjust.End { adjust?.end ?? (loop ? .loop : .hold) }

    /// Two refs show the same thing when they are the same file with the
    /// same adjustments: a slide that fires the background already playing
    /// leaves it playing instead of starting it over.
    func showsSame(as o: MediaRef?) -> Bool {
        guard let o else { return false }
        return path == o.path && kind == o.kind && (adjust ?? MediaAdjust()) == (o.adjust ?? MediaAdjust())
    }

    static func from(url: URL) -> MediaRef? {
        let ext = url.pathExtension.lowercased()
        let images = ["jpg", "jpeg", "png", "heic", "tif", "tiff", "gif", "bmp", "webp"]
        let videos = ["mov", "mp4", "m4v", "avi", "mxf"]
        let audio = ["mp3", "m4a", "wav", "aif", "aiff", "caf", "aac"]
        if images.contains(ext) { return MediaRef(path: url.path, kind: .image, loop: false) }
        if videos.contains(ext) { return MediaRef(path: url.path, kind: .video) }
        if audio.contains(ext) { return MediaRef(path: url.path, kind: .audio, loop: false) }
        return nil
    }
}

// MARK: - Slides

enum ElementKind: String, Codable { case text, image, shape, media }   // media: a picture or video placed on the slide

/// A text box's build: the theme's (it changes when the theme does), none, or its own.
enum ElementBuild: Codable, Hashable {
    case theme, off
    case own(TextAnimation)
}

struct SlideElement: Codable, Hashable, Identifiable {
    var id = UUID()
    var kind: ElementKind = .text
    var text: String = ""
    var box: Box = .safe
    var style: TextStyle? = nil          // nil follows the theme
    var imagePath: String? = nil
    var fill: RGBA? = nil                // shape fill, or a box behind text
    var cornerRadius: Double = 0
    var media: MediaRef? = nil           // for `.media`: the picture or video in the box
    // Editing
    var shape: ShapeKind = .rectangle    // for `.shape`
    var stroke: RGBA? = nil              // an outline around a shape or a text box
    var strokeWidth: Double = 0
    var rotation: Double = 0             // degrees, about the box's center
    var opacity: Double = 1
    var locked: Bool = false             // can't be dragged or resized on the canvas
    var name: String = ""                // shown in the object list; empty uses the kind and text
    var source: FillSource? = nil        // fills the box: media, another screen's output, a live slide
    var spans: [TextSpan]? = nil         // words formatted one by one over `text`; nil is all as the style
    // Shape options
    var flipX = false
    var flipY = false
    var feather: Double = 0              // soft edges, points
    var dropShadow: TextShadow? = nil    // a shadow behind the whole object
    var sourceFillsText = false          // `source` fills the letters instead of the box behind them
    var keepsShape = false               // width and height change together
    var build: ElementBuild? = nil       // its build, apart from its font and look; nil in older libraries (`textStyle`)

    init(id: UUID = UUID(), kind: ElementKind = .text, text: String = "", box: Box = .safe, style: TextStyle? = nil,
         imagePath: String? = nil, fill: RGBA? = nil, cornerRadius: Double = 0, media: MediaRef? = nil) {
        self.id = id; self.kind = kind; self.text = text; self.box = box; self.style = style
        self.imagePath = imagePath; self.fill = fill; self.cornerRadius = cornerRadius; self.media = media
    }

    init(from decoder: Decoder) throws {
        // Lenient: a key an older library lacks takes its default instead of failing the whole slide.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        kind = (try? c.decode(ElementKind.self, forKey: .kind)) ?? .text
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        box = (try? c.decode(Box.self, forKey: .box)) ?? .safe
        style = try? c.decode(TextStyle.self, forKey: .style)
        imagePath = try? c.decode(String.self, forKey: .imagePath)
        fill = try? c.decode(RGBA.self, forKey: .fill)
        cornerRadius = (try? c.decode(Double.self, forKey: .cornerRadius)) ?? 0
        media = try? c.decode(MediaRef.self, forKey: .media)
        shape = (try? c.decode(ShapeKind.self, forKey: .shape)) ?? .rectangle
        stroke = try? c.decode(RGBA.self, forKey: .stroke)
        strokeWidth = (try? c.decode(Double.self, forKey: .strokeWidth)) ?? 0
        rotation = (try? c.decode(Double.self, forKey: .rotation)) ?? 0
        opacity = (try? c.decode(Double.self, forKey: .opacity)) ?? 1
        locked = (try? c.decode(Bool.self, forKey: .locked)) ?? false
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        source = try? c.decode(FillSource.self, forKey: .source)
        spans = try? c.decode([TextSpan].self, forKey: .spans)
        flipX = (try? c.decode(Bool.self, forKey: .flipX)) ?? false
        flipY = (try? c.decode(Bool.self, forKey: .flipY)) ?? false
        feather = (try? c.decode(Double.self, forKey: .feather)) ?? 0
        dropShadow = try? c.decode(TextShadow.self, forKey: .dropShadow)
        sourceFillsText = (try? c.decode(Bool.self, forKey: .sourceFillsText)) ?? false
        keepsShape = (try? c.decode(Bool.self, forKey: .keepsShape)) ?? false
        build = try? c.decode(ElementBuild.self, forKey: .build)
    }

    /// The style a text box draws with: its own or the theme's, with its build on top.
    func textStyle(_ themeText: TextStyle) -> TextStyle {
        var s = style ?? themeText
        switch build {
        case nil: break                                  // older libraries: the build lives in the style
        case .theme?: s.animation = themeText.animation
        case .off?: s.animation = nil
        case .own(let a)?: s.animation = a
        }
        return s
    }

    /// Where its build comes from, as the Build card shows it.
    var buildChoice: ElementBuild {
        if let build { return build }
        guard let style else { return .theme }
        return style.animation.map { .own($0) } ?? .off
    }

    /// What the object list calls it.
    var title: String {
        if !name.isEmpty { return name }
        switch kind {
        case .text:
            let first = text.split(separator: "\n").first.map(String.init) ?? ""
            return first.isEmpty ? "Text" : String(first.prefix(28))
        case .media: return media?.name ?? "Media"
        case .image: return "Picture"
        case .shape: return shape.title
        }
    }
}

/// What fills an object's box, beyond a color: media in the words or shape, and a screen's
/// output or the live slide for multiviews and confidence screens.
enum FillSource: Codable, Hashable {
    case media(MediaRef)                 // a picture or video
    case screen(UUID)                    // everything that screen shows
    case currentSlide
    case nextSlide

    @MainActor var title: String {
        switch self {
        case .media(let m): m.name
        case .screen(let id): "\(Store.shared.show.screens.first { $0.id == id }?.name ?? "A screen") output"
        case .currentSlide: "Current slide"
        case .nextSlide: "Next slide"
        }
    }
}

/// The shapes a slide can hold.
enum ShapeKind: String, Codable, CaseIterable {
    case rectangle, ellipse, line, triangle
    var title: String { switch self { case .rectangle: "Rectangle"; case .ellipse: "Ellipse"; case .line: "Line"; case .triangle: "Triangle" } }
    var icon: String { switch self { case .rectangle: "rectangle"; case .ellipse: "circle"; case .line: "line.diagonal"; case .triangle: "triangle" } }
}

struct Slide: Codable, Hashable, Identifiable {
    var id = UUID()
    var label: String = ""
    var elements: [SlideElement] = []
    var notes: String = ""
    var media: MediaRef? = nil           // fired on the media layer with the slide
    var audio: MediaRef? = nil           // played with the slide, on its own (a walk-in track, a sound cue)
    var actions: [Action] = []           // fired when the slide goes live
    var enabled: Bool = true
    var autoAdvance: Double? = nil       // seconds
    var chords: String? = nil            // the words with [chord] marks, for the stage only
    var transition: Transition? = nil    // into this slide, on the slide layer; nil is the presentation's
    var mediaTransition: Transition? = nil   // for the media this slide fires; nil is the presentation's
    var background: RGBA? = nil          // a color behind this slide's objects, over the theme's
    /// Who last set what it does when it goes live: "ai" (a connector call) or "you" (the operator).
    var cuesBy: String? = nil

    /// Text a stage display or remote shows: every text element joined.
    var plainText: String {
        elements.filter { $0.kind == .text }.map(\.text).joined(separator: "\n")
    }

    /// The slide as one block of words in the theme's own text box, for
    /// lower thirds: custom layouts and sizes would not fit the bar.
    var flattened: Slide {
        var s = self
        let words = elements.filter { $0.kind == .text && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map(\.text).joined(separator: "\n")
        s.elements = words.isEmpty ? [] : [SlideElement(text: words)]
        s.background = nil               // a lower third never covers the stream
        return s
    }

    static func text(_ s: String, label: String = "") -> Slide {
        Slide(label: label, elements: [SlideElement(text: s)])
    }

    init(id: UUID = UUID(), label: String = "", elements: [SlideElement] = [], notes: String = "",
         media: MediaRef? = nil, actions: [Action] = [], enabled: Bool = true, autoAdvance: Double? = nil) {
        self.id = id; self.label = label; self.elements = elements; self.notes = notes
        self.media = media; self.actions = actions; self.enabled = enabled; self.autoAdvance = autoAdvance
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        label = (try? c.decode(String.self, forKey: .label)) ?? ""
        elements = c.decodeLossy([SlideElement].self, forKey: .elements) ?? []
        notes = (try? c.decode(String.self, forKey: .notes)) ?? ""
        media = try? c.decode(MediaRef.self, forKey: .media)
        actions = c.decodeLossy([Action].self, forKey: .actions) ?? []
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        autoAdvance = try? c.decode(Double.self, forKey: .autoAdvance)
        chords = try? c.decode(String.self, forKey: .chords)
        // Older versions saved these three but never read them back.
        audio = try? c.decode(MediaRef.self, forKey: .audio)
        transition = try? c.decode(Transition.self, forKey: .transition)
        mediaTransition = try? c.decode(Transition.self, forKey: .mediaTransition)
        background = try? c.decode(RGBA.self, forKey: .background)
        cuesBy = try? c.decode(String.self, forKey: .cuesBy)
    }
}

struct SlideGroup: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var color: RGBA
    var slides: [Slide] = []

    /// Group colors, keyed by the start of the group name.
    static func defaultColor(for name: String) -> RGBA {
        let n = name.lowercased()
        // Muted, so the slides read first and the colors only sort sections.
        let table: [(String, String)] = [
            ("verse", "#7D93AB"), ("chorus", "#B68E8C"), ("pre", "#BBA67F"),
            ("bridge", "#9D90B3"), ("tag", "#88A59B"), ("intro", "#7E868F"),
            ("outro", "#7E868F"), ("ending", "#7E868F"), ("interlude", "#8CA7B5"),
            ("instrumental", "#8CA7B5"), ("vamp", "#AA8FA2"), ("title", "#A9C6D8"),
            ("scripture", "#91A98C"), ("point", "#B7AA84"),
        ]
        for (k, hex) in table where n.hasPrefix(k) { return RGBA(hex: hex)! }
        return RGBA(hex: "#8B939C")!
    }
}

struct Arrangement: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var groupIDs: [UUID]
}

struct CCLIInfo: Codable, Hashable {
    var songNumber: String = ""
    var author: String = ""
    var publisher: String = ""
    var copyrightYear: String = ""
}

enum PresentationKind: String, Codable, CaseIterable {
    case song, message, announcement, scripture, other

    var title: String {
        switch self {
        case .song: "Song"
        case .message: "Message"
        case .announcement: "Announcement"
        case .scripture: "Scripture"
        case .other: "Other"
        }
    }
    /// The Library section's name.
    var plural: String {
        switch self {
        case .song: "Songs"
        case .message: "Messages"
        case .announcement: "Announcements"
        case .scripture: "Scripture"
        case .other: "Other"
        }
    }
    var icon: String {
        switch self {
        case .song: "music.note"
        case .message: "text.book.closed"
        case .announcement: "megaphone"
        case .scripture: "book"
        case .other: "rectangle.on.rectangle"
        }
    }
}

struct Presentation: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var kind: PresentationKind = .song
    var groups: [SlideGroup] = []
    var arrangements: [Arrangement] = []
    var arrangementID: UUID? = nil
    var themeID: UUID? = nil             // an override; nil follows its type's theme
    var build: ElementBuild? = nil       // the build for every slide; nil or.theme follows the theme
    var ccli = CCLIInfo()
    var loops: Bool = false              // announcements loop back to the first slide
    var modified = Date()
    var key: String? = nil               // the key the chord chart is written in
    var playKey: String? = nil           // the key the band plays it in; nil is the chart's key
    var streamThemeID: UUID? = nil       // its own lower third on screens whose look sets a theme (the stream)
    var timeline: [SlideCue] = []        // when each slide fires in the song's track, for playback sync
    var timelineFromMap = false          // made from a playback app's song map, not recorded by hand
    var timingSource: String? = nil      // the Director song `timeline` is for (versions of one song)
    var loudness: [String: [Float]]? = nil   // the band's power each second of the track, by part, from the audio the song was timed with (for CueLights)
    var reviewNote: String? = nil        // shown until someone checks it (slides made from audio)
    var introMode: String? = nil         // nil automatic; "words" first words from the top; "blank" blank until sung
    var otherTimings: [String: StoredTiming] = [:]   // other versions' timings, by Director song id ("" unclaimed)
    var slideTransition: Transition? = nil   // nil is the show's
    var mediaTransition: Transition? = nil

    /// Slides in play order: the chosen arrangement, or groups as written.
    func ordered() -> [PlaySlide] {
        let groupOrder: [SlideGroup]
        if let aid = arrangementID, let arr = arrangements.first(where: { $0.id == aid }) {
            groupOrder = arr.groupIDs.compactMap { gid in groups.first { $0.id == gid } }
        } else {
            groupOrder = groups
        }
        var out: [PlaySlide] = []
        for (gi, g) in groupOrder.enumerated() {
            for (si, s) in g.slides.enumerated() {
                out.append(PlaySlide(index: out.count, groupIndex: gi, slideIndex: si,
                                     group: g, slide: s))
            }
        }
        return out
    }

    init(id: UUID = UUID(), name: String, kind: PresentationKind = .song, groups: [SlideGroup] = []) {
        self.id = id; self.name = name; self.kind = kind; self.groups = groups
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? "Untitled"
        kind = (try? c.decode(PresentationKind.self, forKey: .kind)) ?? .song
        groups = c.decodeLossy([SlideGroup].self, forKey: .groups) ?? []
        arrangements = c.decodeLossy([Arrangement].self, forKey: .arrangements) ?? []
        arrangementID = try? c.decode(UUID.self, forKey: .arrangementID)
        build = try? c.decode(ElementBuild.self, forKey: .build)
        themeID = try? c.decode(UUID.self, forKey: .themeID)
        ccli = (try? c.decode(CCLIInfo.self, forKey: .ccli)) ?? CCLIInfo()
        loops = (try? c.decode(Bool.self, forKey: .loops)) ?? false
        modified = (try? c.decode(Date.self, forKey: .modified)) ?? Date()
        key = try? c.decode(String.self, forKey: .key)
        playKey = try? c.decode(String.self, forKey: .playKey)
        streamThemeID = try? c.decode(UUID.self, forKey: .streamThemeID)
        timeline = c.decodeLossy([SlideCue].self, forKey: .timeline) ?? []
        timelineFromMap = (try? c.decode(Bool.self, forKey: .timelineFromMap)) ?? false
        timingSource = try? c.decode(String.self, forKey: .timingSource)
        loudness = try? c.decode([String: [Float]].self, forKey: .loudness)
        reviewNote = try? c.decode(String.self, forKey: .reviewNote)
        introMode = try? c.decode(String.self, forKey: .introMode)
        otherTimings = (try? c.decode([String: StoredTiming].self, forKey: .otherTimings)) ?? [:]
        slideTransition = try? c.decode(Transition.self, forKey: .slideTransition)
        mediaTransition = try? c.decode(Transition.self, forKey: .mediaTransition)
    }
}

/// A slide's time in the song's track. A slide that repeats (a chorus sung
/// twice) is told apart by `occurrence`, its count in play order, so cues
/// survive edits elsewhere in the song.
struct SlideCue: Codable, Hashable {
    var slideID: UUID
    var occurrence: Int = 0
    var time: Double
}

extension Presentation {
    /// Play order index for each cue, sorted by time.
    func timedOrder() -> [(index: Int, time: Double)] {
        var seen: [UUID: Int] = [:]
        var at: [String: Int] = [:]
        for ps in ordered() {
            let n = seen[ps.slide.id, default: 0]
            seen[ps.slide.id] = n + 1
            at["\(ps.slide.id)#\(n)"] = ps.index
        }
        return timeline.compactMap { c in at["\(c.slideID)#\(c.occurrence)"].map { ($0, c.time) } }.sorted { $0.time < $1.time }
    }

    /// The occurrence of the slide at a play order index.
    func occurrence(at index: Int) -> (UUID, Int)? {
        let o = ordered()
        guard o.indices.contains(index) else { return nil }
        let id = o[index].slide.id
        return (id, o[..<index].filter { $0.slide.id == id }.count)
    }
}

/// A slide timing kept for another version of the song (another Director song with the same slides).
struct StoredTiming: Codable, Hashable {
    var cues: [SlideCue]
    var fromMap: Bool
}

/// One slide in play order, with where it came from.
struct PlaySlide: Hashable, Identifiable {
    var index: Int
    var groupIndex: Int
    var slideIndex: Int
    var group: SlideGroup
    var slide: Slide
    var id: String { "\(index)-\(slide.id)" }
}

// MARK: - Themes

struct Theme: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var text = TextStyle()
    var textBox: Box = .safe
    var background: RGBA = .black
    var media: MediaRef? = nil           // theme background image or loop

    init(id: UUID = UUID(), name: String, text: TextStyle = TextStyle(), textBox: Box = .safe, background: RGBA = .black, media: MediaRef? = nil) {
        self.id = id; self.name = name; self.text = text; self.textBox = textBox; self.background = background; self.media = media
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? "Theme"
        text = (try? c.decode(TextStyle.self, forKey: .text)) ?? TextStyle()
        textBox = (try? c.decode(Box.self, forKey: .textBox)) ?? .safe
        background = (try? c.decode(RGBA.self, forKey: .background)) ?? .black
        media = try? c.decode(MediaRef.self, forKey: .media)
    }
}

// MARK: - Playlists

enum PlaylistItemKind: Codable, Hashable {
    case presentation(UUID)
    case header(String)                  // its color is the item's `color`
    case media(MediaRef)
    case placeholder(String)             // a slot to fill later
}

struct PlaylistItem: Codable, Hashable, Identifiable {
    var id = UUID()
    var kind: PlaylistItemKind
    var arrangementID: UUID? = nil
    var color: RGBA? = nil
    var label: String? = nil             // Director's title when it differs from the slides' (versions of one song)
}

struct Playlist: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var date: Date? = nil
    var items: [PlaylistItem] = []
    var directorSetlistID: UUID? = nil   // kept in step with this Churchfront Director setlist (ServiceSync)
}

// MARK: - Layers, screens and looks

enum Layer: String, Codable, CaseIterable, Identifiable {
    case media, slide, announcements, props, messages
    var id: String { rawValue }
    var title: String {
        switch self {
        case .media: "Media"
        case .slide: "Slide"
        case .announcements: "Announcements"
        case .props: "Overlays"
        case .messages: "Messages"
        }
    }
}

enum ScreenRole: String, Codable, CaseIterable { case audience, stage }

enum OutputTarget: Codable, Hashable {
    case none
    case display(String)                 // NSScreen localizedName
    case window                          // a movable window, for testing
    case decklink(device: Int, mode: String, keyer: Bool)
    case decklinkFillKey(fill: Int, key: Int, mode: String)  // fill on one output, key on another (Duo 2, Quad 2), when the card's keyer isn't used
    case ndi(name: String, alpha: Bool)  // an NDI source on the network; alpha keeps transparency (lower thirds into vMix or OBS)
    case decklinkGroup(tiles: [DeckLinkTile])  // one screen across several outputs, each a region sent 1:1 in its top left
}

/// One output of a group: a region of the screen, in the screen's pixels from its top left, sent at its own
/// size in the top left corner of that output's signal. An LED wall's processor reads each half from there.
struct DeckLinkTile: Codable, Hashable {
    var device: Int
    var mode: String = "1080p5994"
    var x = 0, y = 0, w = 1920, h = 1080
    var region: CGRect { CGRect(x: x, y: y, width: w, height: h) }

    /// Equal slices across a screen, one per output (an LED wall fed by two or more outputs).
    static func split(width: Int, height: Int, devices: [Int], mode: String) -> [DeckLinkTile] {
        let n = max(1, devices.count)
        return devices.enumerated().map { i, d in
            let x0 = width * i / n, x1 = width * (i + 1) / n
            return DeckLinkTile(device: d, mode: mode, x: x0, y: 0, w: x1 - x0, h: height)
        }
    }
}

struct ScreenConfig: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var role: ScreenRole = .audience
    var output: OutputTarget = .none
    var width: Int = 1920
    var height: Int = 1080
    var stageLayoutID: UUID? = nil
    var enabled: Bool = true
    var shape: ScreenShape? = nil        // region, mask and edge blend
    var lightsShare: String? = nil       // "words", or "off"; nil or "full" the whole picture (every screen is shared unless turned off)
    var canvasID: UUID? = nil            // the canvas this screen's media layer comes from; nil: the screen's own
    var canvasPart: CanvasPart? = nil    // which part of that canvas; nil is all of it
    var slideTransition: Transition? = nil   // this screen's own words fade (slide and announcement layers); wins over the show, presentation and slide
    var mediaTransition: Transition? = nil   // this screen's own media fade; nil follows the show, presentation and slide
}

struct ScreenLook: Codable, Hashable {
    var layers: Set<Layer> = Set(Layer.allCases)
    var themeID: UUID? = nil             // overrides the presentation's theme
    var stageLayoutID: UUID? = nil       // a stage screen's layout in this look; nil keeps the screen's own
    var lowerThirdID: UUID? = nil        // this screen shows the words as this lower third (wins over themeID)
    var songsWordsOnly: Bool = false     // while a song is live, leave out the media layer (a key shows lyrics; other items full screen)
}

struct Look: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var screens: [UUID: ScreenLook] = [:]

    func look(for screen: UUID) -> ScreenLook { screens[screen] ?? ScreenLook() }
}

// MARK: - Stage

enum StageItemKind: String, Codable, CaseIterable {
    case currentSlide, nextSlide, currentText, nextText, notes, clock, timer
    case stageMessage, groupName, nextGroup, playlistItem, videoCountdown, playback
    case screen                          // another screen's output, for a multiview
    var title: String {
        switch self {
        case .currentSlide: "Current slide"
        case .nextSlide: "Next slide"
        case .currentText: "Current text"
        case .nextText: "Next text"
        case .notes: "Slide notes"
        case .clock: "Clock"
        case .timer: "Timer"
        case .stageMessage: "Stage message"
        case .groupName: "Group name"
        case .nextGroup: "Next group"
        case .playlistItem: "Playlist item"
        case .videoCountdown: "Video countdown"
        case .playback: "Playback (section and time)"
        case .screen: "Screen output"
        }
    }
}

struct StageItem: Codable, Hashable, Identifiable {
    var id = UUID()
    var kind: StageItemKind
    var box: Box
    var size: Double = 60
    var color: RGBA = .white
    var timerID: UUID? = nil
    var showChords: Bool = true          // current and next text show chords when the song has them
    var numbers: Bool = false            // Nashville numbers instead of letters
    var screenID: UUID? = nil            // for `.screen`
    var chordColor: RGBA? = nil          // chords in their own colour; nil is the accent
    // The look of a stage item, all optional so older layouts draw as before (nil = the built-in default).
    var font: String? = nil              // family; nil is Figtree
    var weight: Int? = nil               // 100 to 900; nil is each kind's usual weight
    var hAlign: HAlign? = nil            // nil: centred for clocks, timers and messages, left for the rest
    var vAlign: VAlign? = nil            // nil: middle for clocks, timers and messages, top for the rest
    var uppercase: Bool? = nil
    var chordScale: Double? = nil        // chord size against the words; nil is 0.7
    var fill: RGBA? = nil                // a box behind the item
    var cornerRadius: Double? = nil
    var borderColor: RGBA? = nil         // nil: none (a stage message keeps its outline in the text colour)
    var borderWidth: Double? = nil
    var padding: Double? = nil           // inside the box; nil is 8
    var labelColor: RGBA? = nil          // timer name, playback times; nil is grey
    var showLabel: Bool? = nil           // the timer's name above it; nil shows it
    var overrunColor: RGBA? = nil        // a timer past zero; nil is red
    var accentColor: RGBA? = nil         // playback's next-section line; nil is teal
    var prefix: String? = nil            // before the words, e.g. the next group's "Next: "
    var showKey: Bool? = nil             // the song's key beside the group name; nil shows it
    var clockFormat: String? = nil       // e.g. "h:mm", "HH:mm:ss"; nil is "h:mm:ss"

    init(id: UUID = UUID(), kind: StageItemKind, box: Box, size: Double = 60, color: RGBA = .white,
         timerID: UUID? = nil, showChords: Bool = true) {
        self.id = id; self.kind = kind; self.box = box; self.size = size; self.color = color
        self.timerID = timerID; self.showChords = showChords
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        kind = (try? c.decode(StageItemKind.self, forKey: .kind)) ?? .clock
        box = (try? c.decode(Box.self, forKey: .box)) ?? Box(x: 100, y: 100, w: 600, h: 140)
        size = (try? c.decode(Double.self, forKey: .size)) ?? 60
        color = (try? c.decode(RGBA.self, forKey: .color)) ?? .white
        timerID = try? c.decode(UUID.self, forKey: .timerID)
        showChords = (try? c.decode(Bool.self, forKey: .showChords)) ?? true
        numbers = (try? c.decode(Bool.self, forKey: .numbers)) ?? false
        screenID = try? c.decode(UUID.self, forKey: .screenID)
        chordColor = try? c.decode(RGBA.self, forKey: .chordColor)
        font = try? c.decode(String.self, forKey: .font)
        weight = try? c.decode(Int.self, forKey: .weight)
        hAlign = try? c.decode(HAlign.self, forKey: .hAlign)
        vAlign = try? c.decode(VAlign.self, forKey: .vAlign)
        uppercase = try? c.decode(Bool.self, forKey: .uppercase)
        chordScale = try? c.decode(Double.self, forKey: .chordScale)
        fill = try? c.decode(RGBA.self, forKey: .fill)
        cornerRadius = try? c.decode(Double.self, forKey: .cornerRadius)
        borderColor = try? c.decode(RGBA.self, forKey: .borderColor)
        borderWidth = try? c.decode(Double.self, forKey: .borderWidth)
        padding = try? c.decode(Double.self, forKey: .padding)
        labelColor = try? c.decode(RGBA.self, forKey: .labelColor)
        showLabel = try? c.decode(Bool.self, forKey: .showLabel)
        overrunColor = try? c.decode(RGBA.self, forKey: .overrunColor)
        accentColor = try? c.decode(RGBA.self, forKey: .accentColor)
        prefix = try? c.decode(String.self, forKey: .prefix)
        showKey = try? c.decode(Bool.self, forKey: .showKey)
        clockFormat = try? c.decode(String.self, forKey: .clockFormat)
    }
}

struct StageLayout: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var background: RGBA = .black
    var items: [StageItem] = []
}

// MARK: - Props, messages, timers, macros

struct Prop: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var elements: [SlideElement] = []
    var autoClear: Double? = nil         // seconds on screen before it takes itself down

    init(id: UUID = UUID(), name: String, elements: [SlideElement] = [], autoClear: Double? = nil) {
        self.id = id; self.name = name; self.elements = elements; self.autoClear = autoClear
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? "Prop"
        elements = c.decodeLossy([SlideElement].self, forKey: .elements) ?? []
        autoClear = try? c.decode(Double.self, forKey: .autoClear)
    }
}

struct MessageDef: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var template: String                 // "{Name}, please come to the kids check in"
    var style = TextStyle()
    var box = Box(x: 0, y: 960, w: 1920, h: 120)
    var fill = RGBA(r: 0, g: 0, b: 0, a: 0.75)

    /// The {tokens} in the template, in order, once each. A field can start filled in:
    /// {Message=Owner of a } puts "Owner of a " in the box for the operator to finish.
    var tokens: [String] { fields.map(\.name) }

    /// What a field starts with, "" when the template gives nothing.
    func start(_ token: String) -> String { fields.first { $0.name == token }?.start ?? "" }

    private var fields: [(name: String, start: String)] {
        var out: [(name: String, start: String)] = []
        let s = template as NSString
        for m in MessageDef.fieldPattern.matches(in: template, range: NSRange(location: 0, length: s.length)) {
            let (name, start) = MessageDef.split(s.substring(with: m.range(at: 1)))
            // Live tokens ({time}, {timer:Name}) fill themselves; the operator types the rest.
            if !out.contains(where: { $0.name == name }), !MessageDef.liveTokens.contains(where: { name.lowercased() == $0 || name.lowercased().hasPrefix("timer:") }) {
                out.append((name, start))
            }
        }
        return out
    }

    private static let fieldPattern = try! NSRegularExpression(pattern: "\\{([^}]+)\\}")

    private static func split(_ raw: String) -> (String, String) {
        guard let eq = raw.firstIndex(of: "=") else { return (raw, "") }
        return (raw[..<eq].trimmingCharacters(in: .whitespaces), String(raw[raw.index(after: eq)...]))
    }

    static let liveTokens = ["time", "time:seconds", "date", "day"]

    func render(_ values: [String: String]) -> String {
        var s = template
        let ns = template as NSString
        for m in MessageDef.fieldPattern.matches(in: template, range: NSRange(location: 0, length: ns.length)).reversed() {
            let raw = ns.substring(with: m.range(at: 1))
            guard raw.contains("=") else { continue }
            let (name, start) = MessageDef.split(raw)
            s = (s as NSString).replacingCharacters(in: m.range, with: values[name] ?? start)
        }
        for (k, v) in values { s = s.replacingOccurrences(of: "{\(k)}", with: v) }
        return s
    }
}

enum TimerKind: String, Codable, CaseIterable { case countdown, countdownToTime, elapsed, toNextService }   

/// When the church meets. A timer can count down to the next of these (8:30 or 10:30 on a Sunday),
/// so one countdown cue serves every service.
struct ServiceTime: Codable, Hashable, Identifiable {
    var id = UUID()
    var weekday = 1          // 1 Sunday ... 7 Saturday
    var hour = 10
    var minute = 30

    init(id: UUID = UUID(), weekday: Int = 1, hour: Int = 10, minute: Int = 30) {
        self.id = id; self.weekday = weekday; self.hour = hour; self.minute = minute
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        weekday = min(7, max(1, (try? c.decode(Int.self, forKey: .weekday)) ?? 1))
        hour = min(23, max(0, (try? c.decode(Int.self, forKey: .hour)) ?? 10))
        minute = min(59, max(0, (try? c.decode(Int.self, forKey: .minute)) ?? 30))
    }

    /// A service counted to stays the one counted to for this long after it starts, so a countdown
    /// cued a few minutes late still counts to it (and runs past zero) rather than jumping to the next.
    static let grace: TimeInterval = 20 * 60

    /// The start of the next service at or after `now` less the grace, or nil with no service times.
    static func next(after now: Date, in times: [ServiceTime]) -> Date? {
        let cal = Calendar.current
        let from = now.addingTimeInterval(-grace)
        return times.compactMap { t in
            cal.nextDate(after: from, matching: DateComponents(hour: t.hour, minute: t.minute, second: 0, weekday: t.weekday), matchingPolicy: .nextTime)
        }.min()
    }
}

struct TimerDef: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var kind: TimerKind = .countdown
    var duration: Double = 300           // seconds, for countdown
    var target: Date = Date()            // time of day, for countdownToTime
    var allowsOverrun: Bool = true
    var cues: [TimerCue] = []            // actions run as it passes a time
}

/// When a running timer passes `at` seconds (left, for a countdown; counted, for an elapsed
/// timer), its actions run once: at 1:00 left, put up the big countdown slide.
struct TimerCue: Codable, Hashable {
    var at: Double
    var actions: [Action] = []

    init(at: Double, actions: [Action] = []) { self.at = at; self.actions = actions }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = (try? c.decode(Double.self, forKey: .at)) ?? 0
        actions = c.decodeLossy([Action].self, forKey: .actions) ?? []
    }
}

struct Macro: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var color: RGBA = .refresh
    var actions: [Action] = []
    /// A moment of the service (Worship, Sermon): its button stays lit in Show mode until another moment runs.
    var moment = false
    /// An SF Symbol for its button in Show mode; nil draws a bolt.
    var icon: String?
    /// Who last set its steps: "ai" (a connector call) or "you" (the operator).
    var stepsBy: String?

    init(id: UUID = UUID(), name: String, color: RGBA = .refresh, actions: [Action] = [], moment: Bool = false, icon: String? = nil, stepsBy: String? = nil) {
        self.id = id; self.name = name; self.color = color; self.actions = actions; self.moment = moment; self.icon = icon; self.stepsBy = stepsBy
    }
}

// MARK: - Actions

enum MIDIMessageKind: String, Codable, CaseIterable { case noteOn, noteOff, controlChange, programChange }

/// Everything the app can be told to do, from a button, a slide, a macro,
/// MIDI, RossTalk, TCP, UDP, OSC or HTTP.
enum Action: Codable, Hashable {
    case next
    case previous
    case nextItem                               // next playlist item
    case previousItem
    case triggerSlide(presentation: UUID, index: Int)
    case triggerPlaylistItem(playlist: UUID, item: Int, slide: Int)
    case triggerGroup(name: String)             // "Chorus" in the live presentation
    case clearAll
    case clear(Layer)
    case clearToLogo
    case setLook(UUID)
    case setStageLayout(screen: UUID?, layout: UUID)   // a stage layout on one stage screen, or every one (nil)
    case macro(UUID)
    case toggleProp(UUID)
    case showMessage(UUID, [String: String])
    case hideMessage
    case stageMessage(String)
    case hideStageMessage
    case startTimer(UUID)
    case stopTimer(UUID)
    case resetTimer(UUID)
    case playMedia(MediaRef)
    case canvasMedia(canvas: UUID, media: MediaRef?)   // a canvas's own media; nil clears it (back to the main layer)
    case spanCanvas(canvas: UUID, on: Bool?)    // media across the canvas's screens, or each its own; nil toggles
    case playAudioPlaylist(UUID)                // the audio bin's music, with crossfades
    case nextTrack
    case stopAudio                              // fades the music out, leaves video alone
    case pauseMedia
    case resumeMedia
    case wait(Double)                           // seconds, inside a macro
    case showMode(Bool?)                        // the operator window's Show mode, or Edit mode; nil toggles
    // Outbound communication
    case sendMIDI(port: String, kind: MIDIMessageKind, channel: Int, number: Int, value: Int)
    case sendTCP(host: String, port: Int, text: String)
    case sendUDP(host: String, port: Int, text: String)
    case sendOSC(host: String, port: Int, address: String, args: [String])
    case sendRossTalk(host: String, port: Int, command: String)
    case http(method: String, url: String, body: String)

    var title: String {
        switch self {
        case .next: "Next slide"
        case .previous: "Previous slide"
        case .nextItem: "Next playlist item"
        case .previousItem: "Previous playlist item"
        case .triggerSlide(_, let i): "Trigger slide \(i + 1)"
        case .triggerPlaylistItem(_, let i, let s): "Playlist item \(i + 1), slide \(s + 1)"
        case .triggerGroup(let n): "Go to \(n)"
        case .clearAll: "Clear all"
        case .clear(let l): "Clear \(l.title.lowercased())"
        case .clearToLogo: "Clear to logo"
        case .setLook: "Change look"
        case .setStageLayout(_, let id): "Stage: \(Store.shared.show.stageLayouts.first { $0.id == id }?.name ?? "layout")"
        case .macro: "Run macro"
        case .toggleProp: "Toggle overlay"
        case .showMessage: "Show message"
        case .hideMessage: "Hide message"
        case .stageMessage(let s): "Stage message: \(s)"
        case .hideStageMessage: "Hide stage message"
        case .startTimer: "Start timer"
        case .stopTimer: "Stop timer"
        case .resetTimer: "Reset timer"
        case .playMedia(let m): "Play \(m.name)"
        case .canvasMedia(let c, let m): m.map { "Play \($0.name) on \(Store.shared.canvas(c)?.name ?? "a canvas")" } ?? "Clear \(Store.shared.canvas(c)?.name ?? "a canvas")"
        case .spanCanvas(let c, let on): "\(Store.shared.canvas(c)?.name ?? "Canvas"): " + (on.map { $0 ? "span across screens" : "each screen its own" } ?? "toggle spanning")
        case .playAudioPlaylist: "Play music"
        case .nextTrack: "Next track"
        case .stopAudio: "Stop music"
        case .pauseMedia: "Pause media"
        case .resumeMedia: "Resume media"
        case .wait(let s): "Wait \(s) s"
        case .showMode(let on): on == nil ? "Toggle Show mode" : (on! ? "Show mode" : "Edit mode")
        case .sendMIDI(_, let k, let ch, let n, let v): "MIDI \(k.rawValue) ch \(ch) \(n) \(v)"
        case .sendTCP(let h, let p, let t): "TCP \(h):\(p) \(t)"
        case .sendUDP(let h, let p, let t): "UDP \(h):\(p) \(t)"
        case .sendOSC(_, _, let a, let args) where args.isEmpty && Lightkey.parse(a) != nil: "Lightkey \(Lightkey.parse(a)!.page): \(Lightkey.parse(a)!.cue)"
        case .sendOSC(let h, let p, let a, _): "OSC \(h):\(p) \(a)"
        case .sendRossTalk(let h, _, let c): "RossTalk \(h) \(c)"
        case .http(let m, let u, _): "\(m) \(u)"
        }
    }
}

// MARK: - Control input mappings

enum ControlTrigger: Codable, Hashable {
    case midiNote(channel: Int?, note: Int)            // channel nil is any, 1 to 16
    case midiCC(channel: Int?, cc: Int, value: Int?)   // value nil is any non zero
    case midiProgram(channel: Int?, program: Int)
    case rossGPI(Int)
    case rossCC(bank: Int, number: Int)
    case text(String)                                  // TCP or UDP line
    case osc(String)                                   // OSC address

    var title: String {
        switch self {
        case .midiNote(let ch, let n): "MIDI note \(n)" + (ch.map { " ch \($0)" } ?? "")
        case .midiCC(let ch, let cc, let v): "MIDI CC \(cc)" + (v.map { "=\($0)" } ?? "") + (ch.map { " ch \($0)" } ?? "")
        case .midiProgram(let ch, let p): "MIDI program \(p)" + (ch.map { " ch \($0)" } ?? "")
        case .rossGPI(let n): "RossTalk GPI \(n)"
        case .rossCC(let b, let n): "RossTalk CC \(b):\(n)"
        case .text(let s): "Text \"\(s)\""
        case .osc(let a): "OSC \(a)"
        }
    }
}

struct ControlMapping: Codable, Hashable, Identifiable {
    var id = UUID()
    var trigger: ControlTrigger
    var action: Action
    var enabled: Bool = true
}

struct ControlSettings: Codable, Hashable {
    var midiEnabled = true
    var midiSources: [String] = []       // empty is every source
    // Network control is off in a new library: the operator turns on what they use (security review).
    // Libraries saved before then keep their saved values, so a church's Companion setup keeps working.
    var rossTalkEnabled = false
    var rossTalkPort = 7788
    var tcpEnabled = false
    var tcpPort = 57130
    var udpEnabled = false
    var udpPort = 57131
    var oscEnabled = false
    var oscPort = 57132
    var httpEnabled = false
    var httpPort = 57133
    /// Merlin (Muse) over Tailscale: the full assistant tools, like Claude's
    /// connector, but from another computer. Off until turned on in Setup;
    /// remote peers must be listed in allowedHosts (see MerlinBridge).
    var merlinEnabled = false
    var merlinPort = 57135
    var remotePassword = ""              // the web remote's /api needs it from another computer; kept out of shared files
    /// Control from another computer (RossTalk, TCP, UDP, OSC, HTTP, Sync). Off: only this Mac. See NetAccess.
    var allowRemoteControl = false
    /// With allowRemoteControl, only these addresses (empty is any address on the network).
    var allowedHosts: [String] = []
    var syncEnabled = true               // Churchfront Sync: follow a playback app
    var syncPort = 57134
    var followPlayback = true
    var syncServicesWithDirector = true  // Director's setlists as services (ServiceSync)
    var directorAddress = ""             // a Director Bonjour can't find (another VLAN): host or host:port
    var makeSlidesFromAudio = true       // a Director song with no slides here gets them from its audio
    var slideLead = 0.7                  // seconds every timed slide comes up ahead of its time, on top of the half beat
    var midiMap = MIDIMap()              // the MIDI note map: controllers and shows built on its layout; off in a new library
    /// Answer a presentation-app network API (the request shapes ProPresenter publishes), so playback and
    /// show apps built to drive that API drive this app. Off in a new library; other computers also need
    /// "Accept control from other computers" (NetAccess).
    var proPresenterAPIEnabled = false
    var proPresenterAPIPort = 50001
    // Following the band from any track app.
    var guideEnabled = false             // hear the guide track on an audio input
    var guideDevice = ""                 // its input device's UID; empty is the Mac's default input
    var guideChannel = 1                 // which channel of it, 1 based; 0 mixes them all
    var guideTiming = "count"            // GuideCalls.Timing: when a call's section starts
    var guideBars = 1.0                  // for "bars": bars after the call
    var guideSeconds = 2.0               // for "seconds", and the fallback with no count and no tempo
    var guideCountAdvances = true        // a count with no section name moves to the next section
    // Follow the singer on an isolated vocal mic.
    var vocalEnabled = false
    var vocalDevice = ""                 // its input device's UID; empty is the Mac's default input
    var vocalChannel = 1                 // 1 based; 0 mixes them all
    var vocalFlipWords = 2               // the next slide goes up at the second (2) or third (3) to last word
    var midiSectionsEnabled = false      // MIDI notes or program changes as section markers
    var midiSectionChannel = 16          // 1 to 16; 0 is any channel
    var midiSections: [String] = MIDISections.defaultNames   // note (or program) number to section name; "Next" is the next section
    var midiClockTempo = true            // MIDI clock gives the tempo when it arrives
    var proPresenterFollow = false       // put up the live slide ProPresenter reports through its published API
    var proPresenterFollowAddress = ""   // host:port of ProPresenter on another Mac; empty is this Mac, port found
    // Where CueScreens sends its sound (music, slide audio, video sound), as Dante Virtual Soundcard.
    var audioOutputDevice = ""           // the output device's UID; empty is the Mac's default output
    var audioOutputName = ""             // its name, to find it again if its UID changes

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ControlSettings()
        midiEnabled = (try? c.decode(Bool.self, forKey: .midiEnabled)) ?? d.midiEnabled
        midiSources = (try? c.decode([String].self, forKey: .midiSources)) ?? d.midiSources
        rossTalkEnabled = (try? c.decode(Bool.self, forKey: .rossTalkEnabled)) ?? d.rossTalkEnabled
        rossTalkPort = (try? c.decode(Int.self, forKey: .rossTalkPort)) ?? d.rossTalkPort
        tcpEnabled = (try? c.decode(Bool.self, forKey: .tcpEnabled)) ?? d.tcpEnabled
        tcpPort = (try? c.decode(Int.self, forKey: .tcpPort)) ?? d.tcpPort
        udpEnabled = (try? c.decode(Bool.self, forKey: .udpEnabled)) ?? d.udpEnabled
        udpPort = (try? c.decode(Int.self, forKey: .udpPort)) ?? d.udpPort
        oscEnabled = (try? c.decode(Bool.self, forKey: .oscEnabled)) ?? d.oscEnabled
        oscPort = (try? c.decode(Int.self, forKey: .oscPort)) ?? d.oscPort
        httpEnabled = (try? c.decode(Bool.self, forKey: .httpEnabled)) ?? d.httpEnabled
        httpPort = (try? c.decode(Int.self, forKey: .httpPort)) ?? d.httpPort
        merlinEnabled = (try? c.decode(Bool.self, forKey: .merlinEnabled)) ?? d.merlinEnabled
        merlinPort = (try? c.decode(Int.self, forKey: .merlinPort)) ?? d.merlinPort
        remotePassword = (try? c.decode(String.self, forKey: .remotePassword)) ?? d.remotePassword
        // A library saved before this setting existed was reachable from the network: keep it that way.
        allowRemoteControl = (try? c.decode(Bool.self, forKey: .allowRemoteControl)) ?? true
        allowedHosts = (try? c.decode([String].self, forKey: .allowedHosts)) ?? d.allowedHosts
        syncEnabled = (try? c.decode(Bool.self, forKey: .syncEnabled)) ?? d.syncEnabled
        syncPort = (try? c.decode(Int.self, forKey: .syncPort)) ?? d.syncPort
        followPlayback = (try? c.decode(Bool.self, forKey: .followPlayback)) ?? d.followPlayback
        syncServicesWithDirector = (try? c.decode(Bool.self, forKey: .syncServicesWithDirector)) ?? d.syncServicesWithDirector
        directorAddress = (try? c.decode(String.self, forKey: .directorAddress)) ?? d.directorAddress
        makeSlidesFromAudio = (try? c.decode(Bool.self, forKey: .makeSlidesFromAudio)) ?? d.makeSlidesFromAudio
        slideLead = (try? c.decode(Double.self, forKey: .slideLead)) ?? d.slideLead
        midiMap = (try? c.decode(MIDIMap.self, forKey: .midiMap)) ?? d.midiMap
        proPresenterAPIEnabled = (try? c.decode(Bool.self, forKey: .proPresenterAPIEnabled)) ?? d.proPresenterAPIEnabled
        proPresenterAPIPort = (try? c.decode(Int.self, forKey: .proPresenterAPIPort)) ?? d.proPresenterAPIPort
        guideEnabled = (try? c.decode(Bool.self, forKey: .guideEnabled)) ?? d.guideEnabled
        guideDevice = (try? c.decode(String.self, forKey: .guideDevice)) ?? d.guideDevice
        guideChannel = (try? c.decode(Int.self, forKey: .guideChannel)) ?? d.guideChannel
        guideTiming = (try? c.decode(String.self, forKey: .guideTiming)) ?? d.guideTiming
        guideBars = (try? c.decode(Double.self, forKey: .guideBars)) ?? d.guideBars
        guideSeconds = (try? c.decode(Double.self, forKey: .guideSeconds)) ?? d.guideSeconds
        guideCountAdvances = (try? c.decode(Bool.self, forKey: .guideCountAdvances)) ?? d.guideCountAdvances
        vocalEnabled = (try? c.decode(Bool.self, forKey: .vocalEnabled)) ?? d.vocalEnabled
        vocalDevice = (try? c.decode(String.self, forKey: .vocalDevice)) ?? d.vocalDevice
        vocalChannel = (try? c.decode(Int.self, forKey: .vocalChannel)) ?? d.vocalChannel
        vocalFlipWords = (try? c.decode(Int.self, forKey: .vocalFlipWords)) ?? d.vocalFlipWords
        midiSectionsEnabled = (try? c.decode(Bool.self, forKey: .midiSectionsEnabled)) ?? d.midiSectionsEnabled
        midiSectionChannel = (try? c.decode(Int.self, forKey: .midiSectionChannel)) ?? d.midiSectionChannel
        midiSections = (try? c.decode([String].self, forKey: .midiSections)) ?? d.midiSections
        midiClockTempo = (try? c.decode(Bool.self, forKey: .midiClockTempo)) ?? d.midiClockTempo
        proPresenterFollow = (try? c.decode(Bool.self, forKey: .proPresenterFollow)) ?? d.proPresenterFollow
        proPresenterFollowAddress = (try? c.decode(String.self, forKey: .proPresenterFollowAddress)) ?? d.proPresenterFollowAddress
        audioOutputDevice = (try? c.decode(String.self, forKey: .audioOutputDevice)) ?? d.audioOutputDevice
        audioOutputName = (try? c.decode(String.self, forKey: .audioOutputName)) ?? d.audioOutputName
    }
}

// MARK: - The show file

/// Everything but the presentations, which live one file each.
/// Music played as a set, one track after another.
struct AudioPlaylist: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var tracks: [MediaRef] = []
    var shuffle = false
    var loop = true
    var crossfade: Double = 3            // seconds between tracks

    init(id: UUID = UUID(), name: String, tracks: [MediaRef] = []) { self.id = id; self.name = name; self.tracks = tracks }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? "Music"
        tracks = c.decodeLossy([MediaRef].self, forKey: .tracks) ?? []
        shuffle = (try? c.decode(Bool.self, forKey: .shuffle)) ?? false
        loop = (try? c.decode(Bool.self, forKey: .loop)) ?? true
        crossfade = (try? c.decode(Double.self, forKey: .crossfade)) ?? 3
    }
}

struct ShowConfig: Codable {
    var themes: [Theme] = []
    var playlists: [Playlist] = []
    var screens: [ScreenConfig] = []
    var looks: [Look] = []
    var lookID: UUID? = nil
    var stageLayouts: [StageLayout] = []
    var props: [Prop] = []
    var messages: [MessageDef] = []
    var timers: [TimerDef] = []
    var macros: [Macro] = []
    var mappings: [ControlMapping] = []
    var control = ControlSettings()
    var media: [MediaRef] = []           // the media bin
    var logo: MediaRef? = nil
    var transition: Double = 0.4         // the old single dissolve time; read once into the two below
    var slideTransition = Transition(kind: .dissolve, duration: 0.4)   // the slide layer (text)
    var mediaTransition = Transition(kind: .dissolve, duration: 0.6)   // the media layer
    var audioPlaylists: [AudioPlaylist] = []   // walk-in music and the like
    var macroCollections: [ItemCollection] = []  // named groups of macros
    var propCollections: [ItemCollection] = []   // and its prop (overlay) collections
    var canvases: [MediaCanvas] = []     // content across screens, and media per screen
    var directorLinks: [String: UUID] = [:]  // a Director song id to the presentation the operator gave it (ServiceSync)
    var typeThemes: [String: UUID]? = nil    // each presentation type's theme, by `PresentationKind` raw value; nil until seeded
    var showProfile = ShowProfile()          // what Show mode leaves open, locks or hides
    var lowerThirds: [LowerThird] = []       // lower third designs, for a look's stream or side screens
    var mediaCollections: [ItemCollection] = []  // named groups of media bin items
    var mediaFolders: [MediaFolder] = []          // folders on this Mac the media and audio browser shows in place
    var serviceTimes: [ServiceTime] = []          // when the church meets, for countdowns to the next service
    var actionColors: [String: RGBA] = [:]        // each kind of slide action's chip colour, by ActionCategory raw value; missing ones take the default
    var playlistFolders: [ItemCollection] = []    // folders of playlists (items are playlist ids, in order)
    var softLoops: [String] = []                  // video files that loop with a 2 s soft crossfade (`SoftLoop`)

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        themes = c.decodeLossy([Theme].self, forKey: .themes) ?? []
        playlists = c.decodeLossy([Playlist].self, forKey: .playlists) ?? []
        screens = c.decodeLossy([ScreenConfig].self, forKey: .screens) ?? []
        looks = c.decodeLossy([Look].self, forKey: .looks) ?? []
        lookID = try? c.decode(UUID.self, forKey: .lookID)
        stageLayouts = c.decodeLossy([StageLayout].self, forKey: .stageLayouts) ?? []
        props = c.decodeLossy([Prop].self, forKey: .props) ?? []
        messages = c.decodeLossy([MessageDef].self, forKey: .messages) ?? []
        timers = c.decodeLossy([TimerDef].self, forKey: .timers) ?? []
        macros = c.decodeLossy([Macro].self, forKey: .macros) ?? []
        mappings = c.decodeLossy([ControlMapping].self, forKey: .mappings) ?? []
        control = (try? c.decode(ControlSettings.self, forKey: .control)) ?? ControlSettings()
        media = c.decodeLossy([MediaRef].self, forKey: .media) ?? []
        logo = try? c.decode(MediaRef.self, forKey: .logo)
        transition = (try? c.decode(Double.self, forKey: .transition)) ?? 0.4
        slideTransition = (try? c.decode(Transition.self, forKey: .slideTransition)) ?? Transition(kind: .dissolve, duration: transition)
        mediaTransition = (try? c.decode(Transition.self, forKey: .mediaTransition)) ?? Transition(kind: .dissolve, duration: max(transition, 0.6))
        audioPlaylists = c.decodeLossy([AudioPlaylist].self, forKey: .audioPlaylists) ?? []
        macroCollections = c.decodeLossy([ItemCollection].self, forKey: .macroCollections) ?? []
        propCollections = c.decodeLossy([ItemCollection].self, forKey: .propCollections) ?? []
        canvases = c.decodeLossy([MediaCanvas].self, forKey: .canvases) ?? []
        lowerThirds = c.decodeLossy([LowerThird].self, forKey: .lowerThirds) ?? []
        mediaCollections = c.decodeLossy([ItemCollection].self, forKey: .mediaCollections) ?? []
        mediaFolders = c.decodeLossy([MediaFolder].self, forKey: .mediaFolders) ?? []
        serviceTimes = c.decodeLossy([ServiceTime].self, forKey: .serviceTimes) ?? []
        playlistFolders = c.decodeLossy([ItemCollection].self, forKey: .playlistFolders) ?? []
        actionColors = (try? c.decode([String: RGBA].self, forKey: .actionColors)) ?? [:]
        softLoops = (try? c.decode([String].self, forKey: .softLoops)) ?? []
        directorLinks = (try? c.decode([String: UUID].self, forKey: .directorLinks)) ?? [:]
        typeThemes = try? c.decode([String: UUID].self, forKey: .typeThemes)
        showProfile = (try? c.decode(ShowProfile.self, forKey: .showProfile)) ?? ShowProfile()
    }
}

/// A named, ordered set of macros or overlays
///. A macro or overlay can be in more than one.
struct ItemCollection: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var items: [UUID] = []
}

/// The MIDI note map: each function on its note, on one channel. The
/// default numbers follow the layout in ProPresenter's published MIDI settings. For the indexed ones the
/// note's velocity is the number of the thing (1 to 127): playlist 3, macro 5.
enum MIDIMapFunction: String, Codable, CaseIterable, Identifiable {
    case clearAll, clearSlide, clearMedia, clearAnnouncements, clearProps, clearMessages, clearAudio, clearToLogo
    case startTimer, stopTimer, resetTimer
    case selectPlaylist, selectPlaylistItem, triggerSlide
    case triggerMedia, selectAudioPlaylist, triggerAudio
    case selectPropCollection, toggleProp, selectMacroCollection, triggerMacro

    var id: String { rawValue }

    /// The published layout's numbers.
    var defaultNote: Int {
        switch self {
        case .clearAll: 100
        case .clearSlide: 101
        case .clearMedia: 102
        case .clearAnnouncements: 103
        case .clearProps: 104
        case .clearMessages: 105
        case .clearAudio: 106
        case .clearToLogo: 107
        case .startTimer: 108
        case .stopTimer: 109
        case .resetTimer: 110
        case .selectPlaylist: 117
        case .selectPlaylistItem: 118
        case .triggerSlide: 119
        case .triggerMedia: 121
        case .selectAudioPlaylist: 122
        case .triggerAudio: 123
        case .selectPropCollection: 124
        case .toggleProp: 125
        case .selectMacroCollection: 126
        case .triggerMacro: 127
        }
    }

    var title: String {
        switch self {
        case .clearAll: "All"
        case .clearSlide: "Slide"
        case .clearMedia: "Background (media)"
        case .clearAnnouncements: "Announcements"
        case .clearProps: "Overlays"
        case .clearMessages: "Messages"
        case .clearAudio: "Audio"
        case .clearToLogo: "To logo"
        case .startTimer: "Start timer"
        case .stopTimer: "Stop timer"
        case .resetTimer: "Reset timer"
        case .selectPlaylist: "Select playlist"
        case .selectPlaylistItem: "Select playlist item"
        case .triggerSlide: "Trigger slide"
        case .triggerMedia: "Trigger media"
        case .selectAudioPlaylist: "Select audio playlist"
        case .triggerAudio: "Trigger audio"
        case .selectPropCollection: "Select overlay collection"
        case .toggleProp: "Toggle overlay"
        case .selectMacroCollection: "Select macro collection"
        case .triggerMacro: "Trigger macro"
        }
    }

    enum Section: String, CaseIterable { case clear = "Clear", timers = "Timers", presentation = "Playlists and slides", media = "Media and audio", collections = "Overlays and macros" }
    var section: Section {
        switch self {
        case .clearAll, .clearSlide, .clearMedia, .clearAnnouncements, .clearProps, .clearMessages, .clearAudio, .clearToLogo: .clear
        case .startTimer, .stopTimer, .resetTimer: .timers
        case .selectPlaylist, .selectPlaylistItem, .triggerSlide: .presentation
        case .triggerMedia, .selectAudioPlaylist, .triggerAudio: .media
        case .selectPropCollection, .toggleProp, .selectMacroCollection, .triggerMacro: .collections
        }
    }

    /// The velocity picks which one (the clears ignore it).
    var indexed: Bool { section != .clear }

    /// Note names with middle C as C3: 60 is C3, 100 is E6.
    static func noteName(_ n: Int) -> String {
        let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        guard (0...127).contains(n) else { return "" }
        return names[n % 12] + String(n / 12 - 2)
    }
}

struct MIDIMap: Codable, Hashable {
    var enabled = false                  // off until the operator turns it on
    var channel = 2
    var notes: [String: Int] = [:]       // function -> note; a missing one is its default
    /// Where the defaults start: 100 is the published layout, 0 fills from note 0.
    var base = 100
    /// Only notes from this MIDI source; empty is any source.
    var source = ""

    func note(_ f: MIDIMapFunction) -> Int? {
        let n = notes[f.rawValue] ?? f.defaultNote - 100 + base
        return (0...127).contains(n) ? n : nil       // -1 turns a function off
    }

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? false
        channel = (try? c.decode(Int.self, forKey: .channel)) ?? 2
        notes = (try? c.decode([String: Int].self, forKey: .notes)) ?? [:]
        base = (try? c.decode(Int.self, forKey: .base)) ?? 100
        source = (try? c.decode(String.self, forKey: .source)) ?? ""
    }
}
