import Foundation

/// ProPresenter 6 `.pro6` files: XML (RVPresentationDocument). Groups
/// (RVSlideGrouping, with name and "r g b a" color), slides (RVDisplaySlide,
/// with label, notes, enabled), text (RVTextElement's base64 RTFData or
/// PlainText), arrangements (RVSongArrangement with groupIDs) and CCLI.
enum ProPresenter6Import {
    static func presentation(from url: URL) throws -> Presentation {
        guard let data = try? Data(contentsOf: url) else { throw ImportError.unreadable(url.lastPathComponent) }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse() || !reader.groups.isEmpty else { throw ImportError.unreadable(url.lastPathComponent) }

        var p = Presentation(name: url.deletingPathExtension().lastPathComponent)
        p.groups = reader.groups.enumerated().map { i, g in
            var group = SlideGroup(name: g.name.isEmpty ? "Group \(i + 1)" : g.name,
                                   color: g.color ?? SlideGroup.defaultColor(for: g.name), slides: g.slides)
            group.id = reader.ids[g.uuid] ?? group.id
            return group
        }
        p.arrangements = reader.arrangements.compactMap { a in
            let ids = a.groupIDs.compactMap { reader.ids[$0] }
            return ids.isEmpty ? nil : Arrangement(name: a.name.isEmpty ? "Arrangement" : a.name, groupIDs: ids)
        }
        if let sel = reader.selectedArrangement, let i = reader.arrangements.firstIndex(where: { $0.uuid == sel }),
           p.arrangements.indices.contains(i) {
            p.arrangementID = p.arrangements[i].id
        }
        p.ccli = reader.ccli
        p.kind = ProPresenterImport.kind(of: p, url: url)
        p.themeID = nil   // follows its type's theme
        guard !p.groups.isEmpty else { throw ImportError.unreadable(url.lastPathComponent) }
        return p
    }

    private final class Reader: NSObject, XMLParserDelegate {
        struct Group { var uuid = "", name = "", color: RGBA?, slides: [Slide] = [] }
        struct Arr { var uuid = "", name = "", groupIDs: [String] = [] }

        var groups: [Group] = []
        var arrangements: [Arr] = []
        var ids: [String: UUID] = [:]
        var ccli = CCLIInfo()
        var selectedArrangement: String?

        private var slide: Slide?
        private var texts: [String] = []
        private var inText = 0
        private var stringKind: String?        // "RTFData", "PlainText", "groupID"
        private var buffer = ""
        private var inGroupIDs = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes a: [String: String] = [:]) {
            switch name {
            case "RVPresentationDocument":
                ccli = CCLIInfo(songNumber: a["CCLISongNumber"] ?? "", author: a["CCLIAuthor"] ?? "",
                                publisher: a["CCLIPublisher"] ?? "", copyrightYear: a["CCLICopyrightYear"] ?? "")
                selectedArrangement = a["selectedArrangementID"].flatMap { $0.isEmpty ? nil : $0 }
            case "RVSlideGrouping":
                let uuid = a["uuid"] ?? UUID().uuidString
                ids[uuid] = ids[uuid] ?? UUID()
                groups.append(Group(uuid: uuid, name: a["name"] ?? "", color: Self.color(a["color"])))
            case "RVDisplaySlide":
                var s = Slide()
                s.label = a["label"] ?? ""
                s.notes = a["notes"] ?? ""
                s.enabled = (a["enabled"] ?? "true") != "false"
                slide = s
                texts = []
            case "RVTextElement":
                inText += 1
            case "RVSongArrangement":
                arrangements.append(Arr(uuid: a["uuid"] ?? "", name: a["name"] ?? ""))
            case "array":
                if a["rvXMLIvarName"] == "groupIDs" { inGroupIDs = true }
            case "NSString":
                if inText > 0, let ivar = a["rvXMLIvarName"], ivar == "RTFData" || ivar == "PlainText" {
                    stringKind = ivar; buffer = ""
                } else if inGroupIDs {
                    stringKind = "groupID"; buffer = ""
                }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if stringKind != nil { buffer += string }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch name {
            case "NSString":
                guard let kind = stringKind else { return }
                let raw = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                switch kind {
                case "RTFData":
                    if let d = Data(base64Encoded: raw) { texts.append(RTF.plainText(d)) }
                case "PlainText":
                    // Only used when the element carries no RTF.
                    if let d = Data(base64Encoded: raw), let s = String(data: d, encoding: .utf8), texts.isEmpty { texts.append(s) }
                default:
                    if !arrangements.isEmpty { arrangements[arrangements.count - 1].groupIDs.append(raw) }
                }
                stringKind = nil
            case "RVTextElement":
                inText = max(0, inText - 1)
            case "RVDisplaySlide":
                guard var s = slide else { return }
                // ProPresenter's empty-box prompt is not slide text.
                let text = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && $0 != "Double-click to edit" }.joined(separator: "\n")
                s.elements = [SlideElement(text: text)]
                if groups.isEmpty { groups.append(Group(uuid: UUID().uuidString, name: "Slides")) }
                groups[groups.count - 1].slides.append(s)
                slide = nil
            case "array":
                inGroupIDs = false
            default: break
            }
        }

        static func color(_ s: String?) -> RGBA? {
            guard let parts = s?.split(separator: " ").compactMap({ Double($0) }), parts.count >= 3 else { return nil }
            if parts.count >= 4, parts[3] == 0 { return nil }
            return RGBA(r: parts[0], g: parts[1], b: parts[2])
        }
    }
}
