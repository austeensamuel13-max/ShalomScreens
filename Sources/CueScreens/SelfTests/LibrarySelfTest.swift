// Development self-tests: compiled into debug builds only, never into a release.
#if DEBUG
import AppKit
import SwiftUI

/// Development check for pictures as slides and playlist export:
/// CUESCREENS_LIBRARYTEST=<folder> on a throwaway library (CUESCREENS_LIBRARY). The folder holds
/// `loose/` (pictures named 1 to 12), `canva.zip` (pictures) and `deck.pdf`. Imports each, checks order,
/// slide counts and that every picture now lives in the library; renders the first picture slide to
/// `picture-slide.png`; exports a playlist using the zip deck, deletes both, imports the export and
/// checks they came back with working media. Writes `report.json` (every check, plus "failed"), then quits.
@MainActor
enum LibrarySelfTest {
    static func runIfAsked() {
        guard let dirPath = ProcessInfo.processInfo.environment["CUESCREENS_LIBRARYTEST"] else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let dir = URL(fileURLWithPath: dirPath)
            let store = Store.shared
            var r: [String: Any] = [:]
            func check(_ name: String, _ ok: Bool) { r[name] = ok }
            let fm = FileManager.default
            let media = store.mediaDir.standardizedFileURL.path + "/"
            func pictures(_ p: Presentation?) -> [String] {
                p?.groups.flatMap { $0.slides }.compactMap { $0.elements.first?.media?.path } ?? []
            }
            func inLibrary(_ p: Presentation?) -> Bool {
                let paths = pictures(p)
                return !paths.isEmpty && paths.allSatisfy { URL(fileURLWithPath: $0).standardizedFileURL.path.hasPrefix(media) && fm.fileExists(atPath: $0) }
            }

            // Twelve loose pictures: one deck, 10 after 9.
            let loose = ((try? fm.contentsOfDirectory(at: dir.appendingPathComponent("loose"), includingPropertiesForKeys: nil)) ?? []).shuffled()
            let a = await Importer.run(loose)
            let deck = store.presentation(a.addedIDs.first)
            check("loose pictures make one deck", a.addedIDs.count == 1)
            let labels = deck?.groups.flatMap { $0.slides }.map(\.label) ?? []
            check("loose deck in name order", labels == (1...12).map(String.init))
            check("loose pictures copied into library", inLibrary(deck))
            r["loose deck name"] = deck?.name ?? ""
            let again = await Importer.run(loose)
            check("same pictures again make a numbered deck", store.presentation(again.addedIDs.first)?.name == (deck?.name ?? "") + " 2")

            // A Canva style zip.
            let z = await Importer.run([dir.appendingPathComponent("canva.zip")])
            let zipDeck = store.presentation(z.addedIDs.first)
            check("zip makes a deck named for it", zipDeck?.name == "canva")
            check("zip pictures copied into library", inLibrary(zipDeck))
            r["zip slides"] = pictures(zipDeck).count

            // A PDF, page by page.
            let d = await Importer.run([dir.appendingPathComponent("deck.pdf")])
            let pdfDeck = store.presentation(d.addedIDs.first)
            check("pdf makes a slide per page", pictures(pdfDeck).count == 3)
            check("pdf pages drawn into library", inLibrary(pdfDeck))

            // The picture draws on the slide.
            if let p = zipDeck, let s = p.groups.first?.slides.first {
                let ren = ImageRenderer(content: SlideCanvas(slide: s, theme: store.theme(for: p)).frame(width: 1920, height: 1080))
                ren.scale = 0.25
                if let img = ren.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: dir.appendingPathComponent("picture-slide.png"))
                    // The test pictures are solid red: the middle of the slide must be red.
                    let c = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB)
                    check("picture slide renders the picture", (c?.redComponent ?? 0) > 0.8 && (c?.greenComponent ?? 1) < 0.4)
                } else { check("picture slide renders the picture", false) }
            }

            // Export a playlist with the zip deck and a song, delete both, import it back.
            let song = store.presentations.first { $0.kind == .song }
            if let zipDeck {
                var pl = Playlist(name: "Export test", date: Date())
                pl.items = [PlaylistItem(kind: .header("Worship"))] + [song?.id, zipDeck.id].compactMap { $0 }.map { PlaylistItem(kind: .presentation($0)) }
                let plItems = pl.items.count
                store.editShow { $0.playlists.append(pl) }
                let file = dir.appendingPathComponent("Export test.cuescreens")
                do {
                    let e = try LibraryBundle.export(playlists: [pl], presentations: [], to: file)
                    check("export wrote the file", fm.fileExists(atPath: file.path))
                    check("export carried the playlist's presentations", e.added.count == (song == nil ? 1 : 2))
                    check("export missed no media", e.missing.isEmpty)
                } catch { check("export wrote the file", false); r["export error"] = error.localizedDescription }

                store.editShow { $0.playlists.removeAll { $0.id == pl.id } }
                store.delete(zipDeck.id)
                check("deleted before import", store.presentation(zipDeck.id) == nil && store.playlist(pl.id) == nil)

                let b = await Importer.run([file])
                check("import brought the playlist back", b.playlists == ["Export test"])
                let back = store.show.playlists.first { $0.name == "Export test" }
                check("imported playlist has every item", back?.items.count == plItems)
                let ids: [UUID] = back?.items.compactMap { if case .presentation(let id) = $0.kind { return id }; return nil } ?? []
                check("imported playlist's presentations all exist", !ids.isEmpty && ids.allSatisfy { store.presentation($0) != nil })
                let deckBack = store.presentations.first { $0.name == "canva" }
                check("deck came back with media in the library", inLibrary(deckBack))
                if let song { check("song already here was reused, not doubled", store.presentations.filter { $0.name == song.name }.count == 1) }

                // A second import adds a numbered playlist and no presentations.
                let count = store.presentations.count
                let c = await Importer.run([file])
                check("second import numbers the playlist", c.playlists == ["Export test 2"])
                check("second import adds no presentations", store.presentations.count == count)
            }

            // Several picked at once: duplicate, combine, delete.
            let before = store.show.playlists.count
            let pA = Playlist(name: "Pick A", items: [PlaylistItem(kind: .header("Walk in"))] + store.presentations.prefix(2).map { PlaylistItem(kind: .presentation($0.id)) })
            let pB = Playlist(name: "Pick B", items: store.presentations.dropFirst(2).prefix(2).map { PlaylistItem(kind: .presentation($0.id)) })
            store.editShow { $0.playlists += [pA, pB] }
            let both: Set<LibraryPick> = [.playlist(pB.id), .playlist(pA.id)]
            check("picks resolve in library order", LibraryPicks.resolve(both).playlists.map(\.name) == ["Pick A", "Pick B"])
            LibraryPicks.duplicate(LibraryPicks.resolve(both).playlists)
            check("duplicate makes a copy of each", store.show.playlists.filter { $0.name.hasSuffix(" copy") && $0.name.hasPrefix("Pick ") }.count == 2)
            let combined = store.playlist(LibraryPicks.combine(LibraryPicks.resolve(both).playlists))
            check("combine keeps every item, header added for B only", combined?.items.count == pA.items.count + pB.items.count + 1)
            let throwaway = Presentation(name: "Pick throwaway", kind: .other, groups: [SlideGroup(name: "Slides", color: SlideGroup.defaultColor(for: "Slides"), slides: [.text("x")])])
            store.update(throwaway)
            let copies = store.show.playlists.filter { $0.name.hasPrefix("Pick ") && $0.name.hasSuffix(" copy") }.map { LibraryPick.playlist($0.id) }
            LibraryPicks.delete(Set(copies + [.playlist(pA.id), .playlist(pB.id), .presentation(throwaway.id)] + [combined.map { .playlist($0.id) }].compactMap { $0 }))
            check("delete removes every picked playlist", store.show.playlists.count == before)
            check("delete removes picked presentation", store.presentation(throwaway.id) == nil)
            check("delete keeps the playlists' songs", store.presentations.prefix(4).count == 4 && pA.items.allSatisfy { if case .presentation(let id) = $0.kind { return store.presentation(id) != nil }; return true })

            r["failed"] = r.filter { ($0.value as? Bool) == false }.map(\.key).sorted()
            if let data = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: dir.appendingPathComponent("report.json"))
            }
            store.saveNow()
            NSApp.terminate(nil)
        }
    }
}
#endif
