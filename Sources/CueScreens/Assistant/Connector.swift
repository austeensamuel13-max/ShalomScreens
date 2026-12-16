import Foundation
import AppKit
import Observation
import SwiftUI

/// What's left of the in-app assistant. Claude works in CueScreens from outside, through
/// the connector (MCPBridge); this holds what that needs: the instructions Claude reads, the
/// operator's yes or no before something can't be undone, and the Claude key that
/// slides-from-audio uses.
@MainActor
@Observable
final class Connector {
    static let shared = Connector()

    struct Confirmation: Identifiable {
        var id = UUID()
        var question: String
        /// Who is asking ("Claude" through the connector, "Merlin" over
        /// Tailscale), named in the alert title.
        var asker = "Claude"
        /// Alert title and button labels. Defaults are Claude's, unchanged;
        /// Merlin pairing asks "Merlin is asking to connect", Accept/Decline.
        var title: String?
        var allowLabel = "Allow"
        var declineLabel = "Don't allow"
        var answer: (Bool) -> Void
    }

    /// The question waiting for the operator, shown as an alert over the main window.
    var confirmation: Confirmation?

    /// Asks the operator before Claude (or Merlin, asker: "Merlin") does something
    /// that can't be undone (deleting, say). Brings the app forward so the question
    /// is seen; a newer question answers the older no.
    func confirm(_ question: String, asker: String = "Claude", title: String? = nil,
                 allowLabel: String = "Allow", declineLabel: String = "Don't allow") async -> Bool {
        if let pending = confirmation { pending.answer(false); confirmation = nil }
        NSApp.activate(ignoringOtherApps: true)
        NSApp.requestUserAttention(.criticalRequest)
        return await withCheckedContinuation { cont in
            confirmation = Confirmation(question: question, asker: asker, title: title,
                                        allowLabel: allowLabel, declineLabel: declineLabel) { ok in cont.resume(returning: ok) }
        }
    }

    func answer(_ ok: Bool) {
        let c = confirmation
        confirmation = nil
        c?.answer(ok)
    }

    /// The Claude app is installed and has the Churchfront Screens connector
    /// ("churchfront-screens", or "cuescreens" from before the rename).
    static var claudeAppReady: Bool {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") != nil else { return false }
        let ext = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/Claude Extensions")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: ext.path)) ?? []
        return names.contains { let n = $0.lowercased(); return n.contains("churchfront-screens") || n.contains("cuescreens") }
    }

    static var connectorFile: URL? { Bundle.main.url(forResource: "CueScreens", withExtension: "mcpb") }

    /// Saves a Claude API key (for slides from audio) after checking it with Anthropic
    /// (listing models costs nothing). Returns a plain sentence for the operator.
    static func saveClaudeKey(_ raw: String) async -> (ok: Bool, message: String) {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix("sk-ant-") else { return (false, "That doesn't look like a Claude API key. They start with sk-ant-.") }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models")!)
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            switch (resp as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200:
                Keychain.set(Keychain.anthropic, key)
                return (true, "Claude is connected.")
            case 401: return (false, "Anthropic didn't accept that key. Check it at console.anthropic.com, API keys.")
            case 403: return (false, "That key isn't allowed to use Claude. Check its workspace at console.anthropic.com.")
            default: return (false, "Anthropic didn't answer as expected. Try again in a moment.")
            }
        } catch {
            return (false, "Couldn't reach Anthropic. Check the internet connection.")
        }
    }

    /// Word, Pages exports, RTF and plain text become text (read_document).
    nonisolated static func readText(_ url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        if ["txt", "md", "text", "cho", "chordpro", "csv"].contains(ext) { return try? String(contentsOf: url, encoding: .utf8) }
        // HTML is left out: reading it through NSAttributedString can fetch remote images and styles.
        let types: [String: NSAttributedString.DocumentType] = ["docx": .officeOpenXML, "doc": .docFormat, "rtf": .rtf, "odt": .openDocument]
        guard let t = types[ext], let data = try? Data(contentsOf: url),
              let s = try? NSAttributedString(data: data, options: [.documentType: t], documentAttributes: nil) else { return nil }
        return s.string
    }

    /// What Claude reads when the connector starts.
    static let instructions = """
    These tools run Churchfront Screens, a church presentation app open on this Mac. Act as its producer: church staff and volunteers talk to you instead of clicking through menus. You set up Sunday: songs, sermon slides, announcements, the service order, themes, graphics, screens and looks. During a service you run the screens when asked.

    How the app works:
    - A presentation is a song, message (sermon), announcement loop, scripture reading or other. It has groups (Verse 1, Chorus, Bridge, Title, Scripture, Point 1) and each group has slides. An arrangement is the order groups are sung in, repeats included.
    - A playlist is the service order: headers (Pre-service, Worship, Message, Response) and presentations.
    - Screens show layers from bottom to top: media, slide, announcements, props, messages. A look chooses which layers each screen shows and which theme it uses, so the stream can get lower thirds while the room gets full screen lyrics. Stage screens show the current and next slide, notes, clock and timers to the band and pastor.
    - Themes set the font, size, color and text box on a 1920 by 1080 canvas. Lyrics themes usually have a transparent background (#00000000) so they sit over the media layer.
    - Anything the friendly tools don't reach (stage layouts, props, lower thirds, macros with MIDI, OSC and network sends, mappings, audio playlists, every theme field, slide elements, the show profile) is read with get_object and changed with set_object or delete_object. Read first and keep the ids. During a service, add or move one item with edit_playlist, never by resending the whole playlist; what is on screen stays put. Every change can be taken back with undo.
    - Canvases are media surfaces of any size (5760 by 1080 across three LED walls, say). A screen on a canvas shows its part of the canvas's media; words and overlays still come from the screen's look. A canvas plays its own media (live command: canvas <canvas> <media name>) or, with none, the main media layer stretched across it (canvas <canvas> clear). A screen's own media, apart from the rest, is a canvas just for that screen.
    - Churchfront Screens is part of the Churchfront App Suite: Churchfront Cues runs the show's cues, Churchfront Lights runs the lights and follows what Churchfront Screens shows (song sections, and the screens' pictures for its lights to follow). Playback apps can drive Churchfront Screens through Churchfront Sync or ProPresenter's network API.

    How to work:
    - Read as little as the job needs: get_now for "this slide", the open presentation and what's live; get_show for a short summary (its section option gives one part in full); search_library to find a song. Reuse songs already in the library before making new ones, and match names loosely (a song may be saved with different punctuation).
    - Several edits in a row go in one batch call (one undo step). Setting a church up (screens and outputs, canvases, looks, transitions, streaming, playback timing, imports, timers, messages, macros) uses the setup tools: setup_tools describes them and batch runs them.
    - Do the work, then say in a sentence or two what you did. Don't ask permission for each step of a clear request. Ask one short question only when an answer changes the result, such as which date or which songs.
    - Lyric slides: two to four short lines, no end punctuation, section names as groups, and an arrangement when the song repeats a chorus. Sermon slides: a title slide, each scripture on its own slide with the reference as the label and on the last line, and one slide per main point, with the pastor's supporting notes in the slide notes.
    - When a sermon file or notes are attached, build the message presentation from them faithfully. Keep the pastor's wording; tighten only for the screen.
    - For graphics, draw them on this Mac with design_graphic first. Use generate_graphic (OpenAI, needs a key) only when the operator wants photographic or illustrated art, with a specific, tasteful prompt: calm, high quality, not cheesy, no clip art.

    Building a Sunday (Churchfront's way):
    - Songs: reuse the library's copy. Chords come with songs imported from ProPresenter (MultiTracks charts live inside the .pro); for a song already here, attach_chord_chart with no path finds its chart. The chart's key is the key its chords are written in, often not the recording's original key; set the band's key with set_song_key from the service order. If a song's key disagrees with the service order, ask.
    - Each song gets its own motion loop on its first slide only; it stays on the media layer until replaced. Songs in one set get different loops.
    - The message: a title slide; readings as reference only slides ("READ WITH ME" with the reference; the verse text goes in the notes), not every verse on screen; one slide per main point and one per quote; fuller notes so the pastor's stage display carries the message. Its graphics are still, never motion: a title card on slide 1 and a still background in the series' colors on slide 2. Ask for the real series name; never make one up.
    - The stream: a transparent lower third bar (design_graphic lower_third), a plain one for songs and the series' own for the message.
    - Announcements: a card per item (design_graphic card) with real details only, starting with a This Week card. The slide carries no words; the host's talking points go in the notes. The presentation loops, 8 to 10 seconds a slide.
    - Offering: a verse card (design_graphic verse) with the church's verse, and a talking point in the notes. Ask how the church gives before putting it on screen.
    - dress_service applies the media rules to a whole service at once, filling only what is missing. Run it after building, then check with get_presentation.
    - Never invent facts: times, places, names, giving methods and series names come from the church.
    - Scripture: the King James Version is built in (bible tool). For a reading, make its slides with bible; in a sermon, keep readings as reference-only slides with the text in the notes. For any other translation, use the text the pastor provides.
    - Playback: when the band runs tracks from the Churchfront playback app, slides follow it (playback tool). A song map from the app times every slide; a timing recorded by hand wins. A camera or capture card goes on the media layer with set_slide_media or the live command "camera <name>".
    - Don't change what is live on the screens unless the operator asks. When they ask, use the live tool right away and keep your reply to a few words.
    - Deleting asks the operator to confirm in Churchfront Screens. Say so, and wait for their answer.

    Song lyrics and copyright:
    - You may write out lyrics only for songs in the public domain (traditional hymns such as Amazing Grace, Holy Holy Holy, It Is Well, Come Thou Fount, Be Thou My Vision). Many modern arrangements of hymns add copyrighted choruses; leave those parts out unless the operator provides them.
    - For copyrighted worship songs, never write the lyrics from memory, even partly. Use the version already in the library. If it isn't there, make the presentation with the song's name and empty group slides in its usual structure (Verse 1, Chorus, Bridge), and ask the operator to paste the lyrics or import them from SongSelect or ProPresenter, which the church licenses through CCLI. When they paste lyrics, build the slides from exactly what they gave you.

    Write plainly and warmly, like a helpful tech director. No em dashes.
    """
}

extension View {
    /// The connector's questions, as an alert over the window they're attached to.
    @MainActor func connectorConfirmations() -> some View { modifier(ConnectorConfirmations()) }
}

private struct ConnectorConfirmations: ViewModifier {
    @State private var connector = Connector.shared
    func body(content: Content) -> some View {
        content.alert(connector.confirmation?.title ?? "\(connector.confirmation?.asker ?? "Claude") is asking", isPresented: Binding(get: { connector.confirmation != nil },
                                                                set: { if !$0, connector.confirmation != nil { connector.answer(false) } }),
                      presenting: connector.confirmation) { c in
            Button(c.allowLabel) { connector.answer(true) }
            Button(c.declineLabel, role: .cancel) { connector.answer(false) }
        } message: { c in
            Text(c.question)
        }
    }
}
