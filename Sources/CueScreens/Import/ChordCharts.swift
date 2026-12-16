import Foundation

/// Adding a chord chart to a song in the library.
@MainActor
enum ChordCharts {
    struct Outcome { var message: String }

    static func attach(_ url: URL, to p: Presentation) throws -> Outcome {
        let chart = try ChordChart.read(url)
        guard !chart.lines.isEmpty else {
            throw ImportError.unsupported("\(url.lastPathComponent) has no chords and words to line up")
        }
        let r = ChordChart.attach(chart, to: p)
        guard r.matched > 0 else {
            return Outcome(message: "None of \(p.name)'s lines are in \(url.lastPathComponent). Check it's the same song.")
        }
        Store.shared.update(r.presentation)
        let key = r.presentation.key.map { " in \($0)" } ?? ""
        // Fewer than two lines in three matched: the words on the slides and the chart differ, so say so instead of
        // moving on (10 of 29 lines, and nobody would know until Sunday).
        if r.total > 0, Double(r.matched) / Double(r.total) < 0.67 {
            return Outcome(message: "Added chords\(key) to only \(r.matched) of \(r.total) lines in \(p.name). The slides' words and \(url.lastPathComponent) differ: check the lyrics against the chart before Sunday, since the lines without chords will have gaps on the band's chart.")
        }
        return Outcome(message: "Added chords\(key) to \(r.matched) of \(r.total) lines in \(p.name).")
    }

    /// A chart for a song, looked for where charts live: this Mac's
    /// ProPresenter libraries (MultiTracks charts sit inside the .pro), then
    /// the Chord Charts folder (ChordPro). Names match loosely: "Song
    /// Name (Live Version) [feat" is Song Name. Only files that
    /// really hold chords count.
    static func find(for p: Presentation) -> URL? {
        let want = loose(p.name)
        guard !want.isEmpty else { return nil }
        var places: [URL] = []
        if FileManager.default.fileExists(atPath: Importer.proPresenterLibraries.path) { places.append(Importer.proPresenterLibraries) }
        if let d = defaultFolder { places.append(d) }
        for place in places {
            let found = (FileManager.default.enumerator(at: place, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
                .filter { ["pro", "txt", "cho", "chopro", "chordpro"].contains($0.pathExtension.lowercased()) }
                .filter { u in
                    let n = u.deletingPathExtension().lastPathComponent
                    let base = n.components(separatedBy: " Chord Chart").first ?? n
                    return loose(base) == want
                }
                .sorted { $0.path < $1.path }
            for u in found {
                if let chart = try? ChordChart.read(u), chart.lines.contains(where: { $0.contains("[") }) { return u }
            }
        }
        return nil
    }

    /// Letters and digits only, without anything in brackets or parentheses.
    static func loose(_ s: String) -> String {
        var t = s
        for (open, close) in [("(", ")"), ("[", "]")] {
            while let a = t.range(of: open) {
                let rest = t[a.upperBound...]
                if let b = rest.range(of: close) { t.removeSubrange(a.lowerBound..<b.upperBound) } else { t.removeSubrange(a.lowerBound...) }
            }
        }
        return t.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// The Chord Charts folder: the folder the operator last picked a chart from, else Documents/Chord Charts
    /// when there is one. Searched for a song's chart, and where the file picker starts.
    static var defaultFolder: URL? {
        let picked = UserDefaults.standard.string(forKey: "chordChartsFolder").map { URL(fileURLWithPath: $0) }
        let d = picked ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Chord Charts")
        return FileManager.default.fileExists(atPath: d.path) ? d : nil
    }
}
