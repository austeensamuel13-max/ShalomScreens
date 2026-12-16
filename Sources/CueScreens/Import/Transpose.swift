import Foundation

/// Moving chords to another key, and Nashville numbers.
///
/// A chord is a root (A to G, with # or b), what follows it (m7, sus, maj7,
/// add9...), and an optional bass note after a slash. Anything that is not a
/// chord (N.C., x2) is left as written.
enum Transpose {
    static let keys = ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

    private static let pc: [String: Int] = [
        "C": 0, "B#": 0, "C#": 1, "Db": 1, "D": 2, "D#": 3, "Eb": 3, "E": 4, "Fb": 4, "E#": 5, "F": 5,
        "F#": 6, "Gb": 6, "G": 7, "G#": 8, "Ab": 8, "A": 9, "A#": 10, "Bb": 10, "B": 11, "Cb": 11,
    ]
    private static let sharpNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    private static let flatNames = ["C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B"]
    /// Keys whose chords are spelled with sharps; the rest use flats (C included,
    /// since its borrowed chords are Bb, Eb and Ab).
    private static let sharpKeys: Set<Int> = [7, 2, 9, 4, 11, 6]   // G D A E B F#

    struct Chord { var root: String; var quality: String; var bass: String? }

    static func parse(_ s: String) -> Chord? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard let first = t.first, "ABCDEFG".contains(first) else { return nil }
        var rest = t.dropFirst()
        var root = String(first)
        if let a = rest.first, a == "#" || a == "b" { root.append(a); rest = rest.dropFirst() }
        var quality = String(rest)
        var bass: String?
        if let slash = quality.lastIndex(of: "/") {
            let b = quality[quality.index(after: slash)...]
            if let bf = b.first, "ABCDEFG".contains(bf), b.count <= 2, b.count == 1 || b.last == "#" || b.last == "b" {
                bass = String(b)
                quality = String(quality[..<slash])
            }
        }
        guard pc[root] != nil else { return nil }
        return Chord(root: root, quality: quality, bass: bass)
    }

    static func pitch(_ note: String) -> Int? { pc[note] }

    /// The key a chart is in when it doesn't say: the major key its chords
    /// fit best (roots in the scale, minor chords where the scale has them,
    /// the tonic chord counting extra). The first chord alone misleads when a
    /// song opens on the IV. A chart that only fits as minor, by its first
    /// chord being minor and the relative major scoring the same, is minor.
    static func guessKey(_ chordedLines: [String]) -> String? {
        var chords: [Chord] = []
        for line in chordedLines {
            for seg in ChordChart.segments(line) { if let c = seg.chord.flatMap(parse) { chords.append(c) } }
        }
        guard let first = chords.first else { return nil }
        let scale: [Int: Bool] = [0: false, 2: true, 4: true, 5: false, 7: false, 9: true, 11: true]  // degree: minor chord
        func isMinor(_ c: Chord) -> Bool { c.quality.hasPrefix("m") && !c.quality.hasPrefix("maj") }
        var best: (key: Int, score: Double)?
        for k in 0..<12 {
            var score = 0.0
            for c in chords {
                guard let r = pc[c.root] else { continue }
                let d = (r - k + 12) % 12
                if let minor = scale[d] {
                    score += 1
                    if minor == isMinor(c) { score += 1 }
                    if d == 0 && !isMinor(c) { score += 0.5 }
                }
            }
            if best == nil || score > best!.score { best = (k, score) }
        }
        guard let k = best?.key else { return nil }
        let names = sharpKeys.contains(k) ? sharpNames : flatNames
        // A song that opens on the vi chord and fits the same scale is in the minor.
        if isMinor(first), let r = pc[first.root], (r - k + 12) % 12 == 9 {
            let tonicCount = chords.filter { pc[$0.root] == k && !isMinor($0) }.count
            let minorCount = chords.filter { pc[$0.root] == r && isMinor($0) }.count
            if minorCount > tonicCount { return first.root + "m" }
        }
        return names[k]
    }

    private static func tonic(_ key: String) -> (pc: Int, minor: Bool)? {
        var k = key.trimmingCharacters(in: .whitespaces)
        let minor = k.hasSuffix("m")
        if minor { k.removeLast() }
        guard let p = pc[k] else { return nil }
        return (p, minor)
    }

    /// One chord moved from one key to another.
    static func chord(_ s: String, from: String, to: String) -> String {
        guard let c = parse(s), let a = tonic(from), let b = tonic(to) else { return s }
        let shift = (b.pc - a.pc + 12) % 12
        // A minor key spells like its relative major.
        let spellPC = b.minor ? (b.pc + 3) % 12 : b.pc
        let names = sharpKeys.contains(spellPC) ? sharpNames : flatNames
        func move(_ n: String) -> String { names[(pc[n]! + shift) % 12] }
        return move(c.root) + c.quality + (c.bass.map { "/" + move($0) } ?? "")
    }

    private static let degrees = ["1", "b2", "2", "b3", "3", "4", "#4", "5", "b6", "6", "b7", "7"]

    /// Nashville number: the root's scale degree in the key, then the
    /// chord's own quality, then the bass as a degree. Gm7 in Bb is 6m7.
    static func number(_ s: String, key: String) -> String {
        guard let c = parse(s), let k = tonic(key) else { return s }
        let home = k.minor ? (k.pc + 3) % 12 : k.pc       // numbers count from the relative major
        func deg(_ n: String) -> String { degrees[(pc[n]! - home + 12) % 12] }
        return deg(c.root) + c.quality + (c.bass.map { "/" + deg($0) } ?? "")
    }

    /// A chord-marked line rewritten for the stage.
    static func line(_ marked: String, from: String?, to: String?, numbers: Bool) -> String {
        guard from != nil || numbers else { return marked }
        var out = ""
        for seg in ChordChart.segments(marked) {
            if var c = seg.chord {
                if let f = from, let t = to, f != t { c = chord(c, from: f, to: t) }
                if numbers, let k = to ?? from { c = number(c, key: k) }
                out += "[\(c)]"
            }
            out += seg.text
        }
        return out
    }
}

extension Presentation {
    /// The key the chord chart is written in: as recorded, or worked out from
    /// the chords (charts attached before keys were recorded have none).
    var chartKey: String? {
        if let k = key { return k }
        let lines = groups.flatMap { $0.slides.compactMap(\.chords) }.flatMap { $0.components(separatedBy: "\n") }
        return Transpose.guessKey(lines)
    }
}
