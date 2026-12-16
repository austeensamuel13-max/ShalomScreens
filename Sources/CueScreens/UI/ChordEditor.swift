import SwiftUI

/// The chord sheet for one slide: the words with chords above them. Drag a
/// chord to move it, click it to change or delete it, click in the words to
/// add one. Shown in the key the band plays in; saved in the chart's key.
struct ChordEditor: View {
    @Binding var slide: Slide
    var presentation: Presentation
    @State private var asText = false

    private var from: String? { presentation.chartKey }
    private var shownKey: String? { presentation.playKey ?? presentation.chartKey }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Caps("Chords" + (shownKey.map { " · Key \($0)" } ?? ""))
                Spacer()
                if slide.chords != nil {
                    Toggle("Edit as text", isOn: $asText).toggleStyle(.checkbox).font(Signal.bodySm)
                    Button("Remove") { slide.chords = nil }.buttonStyle(.link).font(Signal.bodySm)
                }
            }
            if slide.chords == nil {
                HStack {
                    Text("This slide has no chords.").font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
                    Button("Add chords") { slide.chords = slide.plainText }.buttonStyle(.link).font(Signal.bodySm)
                }
            } else if asText {
                TextEditor(text: Binding(get: { shown }, set: { store($0) }))
                    .font(Signal.mono(14))
                    .frame(minHeight: 80)
                    .scrollContentBackground(.hidden)
                    .padding(6).background(RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceRaised))
                Text("Put a chord in brackets right before the syllable it lands on: [G]Amazing [D]grace.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(shown.components(separatedBy: "\n").enumerated()), id: \.offset) { i, line in
                        ChordLineEditor(line: line) { newLine in
                            var lines = shown.components(separatedBy: "\n")
                            guard lines.indices.contains(i) else { return }
                            lines[i] = newLine
                            store(lines.joined(separator: "\n"))
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceSunken))
                Text("Drag a chord to move it. Click a chord to change it, or in the words to add one.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
    }

    /// The slide's chords in the playing key.
    private var shown: String {
        (slide.chords ?? "").components(separatedBy: "\n")
            .map { Transpose.line($0, from: from, to: shownKey, numbers: false) }
            .joined(separator: "\n")
    }

    /// Saves edits made in the playing key back in the chart's key.
    private func store(_ text: String) {
        slide.chords = text.components(separatedBy: "\n")
            .map { Transpose.line($0, from: shownKey, to: from, numbers: false) }
            .joined(separator: "\n")
    }
}

/// One line: lyrics in a fixed-width face so each chord sits over an exact letter.
struct ChordLineEditor: View {
    var line: String
    var onChange: (String) -> Void

    struct Placed: Identifiable { var id: Int; var at: Int; var chord: String }

    @State private var dragging: Int?
    @State private var dragOffset: CGFloat = 0
    @State private var editing: Int?               // index into placed, or -1 for a new chord
    @State private var newAt = 0
    @State private var draft = ""

    private let size: CGFloat = 17
    private var charWidth: CGFloat {
        let f = NSFont.monospacedSystemFont(ofSize: size, weight: .medium)
        return ("M" as NSString).size(withAttributes: [.font: f]).width
    }

    /// The words without chords, and each chord's letter position.
    private var parsed: (text: String, placed: [Placed]) {
        var text = ""
        var placed: [Placed] = []
        for seg in ChordChart.segments(line) {
            if let c = seg.chord { placed.append(Placed(id: placed.count, at: text.count, chord: c)) }
            text += seg.text
        }
        return (text, placed)
    }

    var body: some View {
        let (text, placed) = parsed
        let cw = charWidth
        let width = max(CGFloat(text.count + 4) * cw, 120)
        VStack(alignment: .leading, spacing: 2) {
            ZStack(alignment: .topLeading) {
                Color.clear.frame(width: width, height: size + 8)
                ForEach(placed) { p in
                    let x = CGFloat(p.at) * cw + (dragging == p.id ? dragOffset : 0)
                    Text(p.chord)
                        .font(.system(size: size - 2, weight: .heavy))
                        .foregroundStyle(Signal.accent)
                        .padding(.horizontal, 3)
                        .background(RoundedRectangle(cornerRadius: Signal.rXS).fill(dragging == p.id ? Signal.accentSoft : .clear))
                        .offset(x: x - 3)
                        .gesture(DragGesture(minimumDistance: 3)
                            .onChanged { v in dragging = p.id; dragOffset = v.translation.width }
                            .onEnded { v in
                                let to = min(max(0, Int(((CGFloat(p.at) * cw + v.translation.width) / cw).rounded())), text.count)
                                dragging = nil; dragOffset = 0
                                var moved = placed
                                moved[p.id].at = to
                                onChange(Self.build(text, moved))
                            })
                        .onTapGesture { editing = p.id; draft = p.chord }
                        .popover(isPresented: Binding(get: { editing == p.id }, set: { if !$0 { editing = nil } })) {
                            chordPopover(placed: placed, text: text, index: p.id)
                        }
                        .help("Drag to move. Click to change.")
                }
            }
            Text(text.isEmpty ? " " : text)
                .font(.system(size: size, weight: .medium, design: .monospaced))
                .foregroundStyle(Signal.ink)
                .fixedSize()
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { point in
                    newAt = min(max(0, Int((point.x / cw).rounded(.down))), text.count)
                    draft = ""
                    editing = -1
                }
                .popover(isPresented: Binding(get: { editing == -1 }, set: { if !$0 { editing = nil } })) {
                    chordPopover(placed: placed, text: text, index: nil)
                }
        }
    }

    @ViewBuilder private func chordPopover(placed: [Placed], text: String, index: Int?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Caps(index == nil ? "Add a chord" : "Change chord")
            TextField("G, Em7, D/F#", text: $draft)
                .textFieldStyle(.roundedBorder).frame(width: 160)
                .onSubmit { apply(placed: placed, text: text, index: index) }
            HStack {
                Button(index == nil ? "Add" : "Save") { apply(placed: placed, text: text, index: index) }
                    .keyboardShortcut(.defaultAction)
                if let i = index {
                    Button("Delete", role: .destructive) {
                        var rest = placed; rest.remove(at: i)
                        editing = nil
                        onChange(Self.build(text, rest))
                    }
                }
            }
        }
        .padding(12)
    }

    private func apply(placed: [Placed], text: String, index: Int?) {
        let c = draft.trimmingCharacters(in: .whitespaces)
        editing = nil
        guard !c.isEmpty else { return }
        var all = placed
        if let i = index { all[i].chord = c } else { all.append(Placed(id: all.count, at: newAt, chord: c)) }
        onChange(Self.build(text, all))
    }

    /// Words and positioned chords back into "[G]words".
    static func build(_ text: String, _ placed: [Placed]) -> String {
        let chars = Array(text)
        var out = ""
        for i in 0...chars.count {
            for p in placed.filter({ $0.at == i }) { out += "[\(p.chord)]" }
            if i < chars.count { out.append(chars[i]) }
        }
        return out
    }
}
