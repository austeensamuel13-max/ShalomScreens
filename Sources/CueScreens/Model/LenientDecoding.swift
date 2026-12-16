import Foundation

// MARK: - Lenient decoding for the stored types (audit)
//
// A key a library lacks (an older one, or one written by a newer copy that renamed something) takes the
// type's default instead of failing the whole value, and one bad entry in a list is skipped instead of
// emptying the list. A synthesized decoder failed the whole show.json or presentation on one missing key.
// Fields with no sensible default (a media's kind, a playlist item's kind, a mapping's trigger and action,
// a timing cue's slide and time) still fail that one value, so the list around it drops only that entry.
//
// The decoders live here, in extensions, so each type keeps its memberwise init and its synthesized
// encoder. Keys are the property names, as the synthesized encoder writes them.

/// A coding key by name, for decoders written outside the type's own file.
struct NameKey: CodingKey, ExpressibleByStringLiteral {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
    init(stringLiteral value: String) { stringValue = value }
}

/// One list entry, kept when it decodes and nil when it doesn't, so the list goes on past it.
private struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws {
        // Through a single value container, so the decoder's date strategy applies to dates.
        value = try? decoder.singleValueContainer().decode(T.self)
    }
}

extension KeyedDecodingContainer {
    /// The list at `key` with any entry that fails left out; nil when the key is missing or not a list.
    func decodeLossy<T: Decodable>(_ type: [T].Type, forKey key: Key) -> [T]? {
        (try? decode([Lossy<T>].self, forKey: key)).map { $0.compactMap(\.value) }
    }
    /// A value at `key`, or nil when it is missing or does not decode.
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? { try? decode(T.self, forKey: key) }
}

extension RGBA {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        self.init(r: c.lenient(Double.self, "r") ?? 0, g: c.lenient(Double.self, "g") ?? 0,
                  b: c.lenient(Double.self, "b") ?? 0, a: c.lenient(Double.self, "a") ?? 1)
    }
}

extension Box {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        self.init(x: c.lenient(Double.self, "x") ?? 0, y: c.lenient(Double.self, "y") ?? 0,
                  w: c.lenient(Double.self, "w") ?? canvasSize.width, h: c.lenient(Double.self, "h") ?? canvasSize.height)
    }
}

extension MediaRef {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        // What it is and where it is have no default: without them this media is dropped, not guessed.
        let kind = try c.decode(MediaKind.self, forKey: "kind")
        let path = try c.decode(String.self, forKey: "path")
        self.init(id: c.lenient(UUID.self, "id") ?? UUID(), path: path, kind: kind,
                  loop: c.lenient(Bool.self, "loop") ?? true, muted: c.lenient(Bool.self, "muted") ?? false,
                  adjust: c.lenient(MediaAdjust.self, "adjust"))
    }
}

extension SlideGroup {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        let name = c.lenient(String.self, "name") ?? "Group"
        self.init(id: c.lenient(UUID.self, "id") ?? UUID(), name: name,
                  color: c.lenient(RGBA.self, "color") ?? SlideGroup.defaultColor(for: name),
                  slides: c.decodeLossy([Slide].self, forKey: "slides") ?? [])
    }
}

extension Arrangement {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        self.init(id: c.lenient(UUID.self, "id") ?? UUID(), name: c.lenient(String.self, "name") ?? "Arrangement",
                  groupIDs: c.decodeLossy([UUID].self, forKey: "groupIDs") ?? [])
    }
}

extension CCLIInfo {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        self.init(songNumber: c.lenient(String.self, "songNumber") ?? "", author: c.lenient(String.self, "author") ?? "",
                  publisher: c.lenient(String.self, "publisher") ?? "", copyrightYear: c.lenient(String.self, "copyrightYear") ?? "")
    }
}

extension SlideCue {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        // A cue without its slide or its time means nothing: dropped.
        self.init(slideID: try c.decode(UUID.self, forKey: "slideID"), occurrence: c.lenient(Int.self, "occurrence") ?? 0,
                  time: try c.decode(Double.self, forKey: "time"))
    }
}

extension StoredTiming {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        self.init(cues: c.decodeLossy([SlideCue].self, forKey: "cues") ?? [], fromMap: c.lenient(Bool.self, "fromMap") ?? false)
    }
}

extension PlaylistItem {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        self.init(id: c.lenient(UUID.self, "id") ?? UUID(), kind: try c.decode(PlaylistItemKind.self, forKey: "kind"),
                  arrangementID: c.lenient(UUID.self, "arrangementID"), color: c.lenient(RGBA.self, "color"),
                  label: c.lenient(String.self, "label"))
    }
}

extension Playlist {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        self.init(id: c.lenient(UUID.self, "id") ?? UUID(), name: c.lenient(String.self, "name") ?? "Playlist",
                  date: c.lenient(Date.self, "date"), items: c.decodeLossy([PlaylistItem].self, forKey: "items") ?? [],
                  directorSetlistID: c.lenient(UUID.self, "directorSetlistID"))
    }
}

extension ScreenConfig {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        // An output that can't be read is no output: never a guess at a display.
        self.init(id: c.lenient(UUID.self, "id") ?? UUID(), name: c.lenient(String.self, "name") ?? "Screen",
                  role: c.lenient(ScreenRole.self, "role") ?? .audience, output: c.lenient(OutputTarget.self, "output") ?? .none,
                  width: c.lenient(Int.self, "width") ?? 1920, height: c.lenient(Int.self, "height") ?? 1080,
                  stageLayoutID: c.lenient(UUID.self, "stageLayoutID"), enabled: c.lenient(Bool.self, "enabled") ?? true,
                  shape: c.lenient(ScreenShape.self, "shape"), lightsShare: c.lenient(String.self, "lightsShare"),
                  canvasID: c.lenient(UUID.self, "canvasID"), canvasPart: c.lenient(CanvasPart.self, "canvasPart"),
                  slideTransition: c.lenient(Transition.self, "slideTransition"), mediaTransition: c.lenient(Transition.self, "mediaTransition"))
    }
}

extension ScreenLook {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        self.init(layers: c.decodeLossy([Layer].self, forKey: "layers").map(Set.init) ?? Set(Layer.allCases),
                  themeID: c.lenient(UUID.self, "themeID"), stageLayoutID: c.lenient(UUID.self, "stageLayoutID"),
                  lowerThirdID: c.lenient(UUID.self, "lowerThirdID"),
                  songsWordsOnly: c.lenient(Bool.self, "songsWordsOnly") ?? false)
    }
}

extension Look {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        self.init(id: c.lenient(UUID.self, "id") ?? UUID(), name: c.lenient(String.self, "name") ?? "Look",
                  screens: c.lenient([UUID: ScreenLook].self, "screens") ?? [:])
    }
}

extension StageLayout {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        self.init(id: c.lenient(UUID.self, "id") ?? UUID(), name: c.lenient(String.self, "name") ?? "Stage",
                  background: c.lenient(RGBA.self, "background") ?? .black,
                  items: c.decodeLossy([StageItem].self, forKey: "items") ?? [])
    }
}

extension MessageDef {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        let d = MessageDef(name: "Message", template: "")
        self.init(id: c.lenient(UUID.self, "id") ?? UUID(), name: c.lenient(String.self, "name") ?? d.name,
                  template: c.lenient(String.self, "template") ?? d.template, style: c.lenient(TextStyle.self, "style") ?? d.style,
                  box: c.lenient(Box.self, "box") ?? d.box, fill: c.lenient(RGBA.self, "fill") ?? d.fill)
    }
}

extension TimerDef {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        let d = TimerDef(name: "Timer")
        self.init(id: c.lenient(UUID.self, "id") ?? UUID(), name: c.lenient(String.self, "name") ?? d.name,
                  kind: c.lenient(TimerKind.self, "kind") ?? d.kind, duration: c.lenient(Double.self, "duration") ?? d.duration,
                  target: c.lenient(Date.self, "target") ?? d.target, allowsOverrun: c.lenient(Bool.self, "allowsOverrun") ?? d.allowsOverrun,
                  cues: c.decodeLossy([TimerCue].self, forKey: "cues") ?? [])
    }
}

extension Macro {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        // An action this copy doesn't know (a newer one's) is skipped; the rest of the macro still runs.
        self.init(id: c.lenient(UUID.self, "id") ?? UUID(), name: c.lenient(String.self, "name") ?? "Macro",
                  color: c.lenient(RGBA.self, "color") ?? .refresh, actions: c.decodeLossy([Action].self, forKey: "actions") ?? [],
                  moment: c.lenient(Bool.self, "moment") ?? false, icon: c.lenient(String.self, "icon"),
                  stepsBy: c.lenient(String.self, "stepsBy"))
    }
}

extension ControlMapping {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        self.init(id: c.lenient(UUID.self, "id") ?? UUID(), trigger: try c.decode(ControlTrigger.self, forKey: "trigger"),
                  action: try c.decode(Action.self, forKey: "action"), enabled: c.lenient(Bool.self, "enabled") ?? true)
    }
}

extension ItemCollection {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        self.init(id: c.lenient(UUID.self, "id") ?? UUID(), name: c.lenient(String.self, "name") ?? "Collection",
                  items: c.decodeLossy([UUID].self, forKey: "items") ?? [])
    }
}

extension CanvasPart {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NameKey.self)
        self.init(x: c.lenient(Double.self, "x") ?? 0, y: c.lenient(Double.self, "y") ?? 0,
                  w: c.lenient(Double.self, "w") ?? 1, h: c.lenient(Double.self, "h") ?? 1)
    }
}
