import SwiftUI

/// Letter spacing, shadow, glow, gradient and a box behind each line, laid out for a narrow column.
struct TextEffectsInspector: View {
    @Binding var style: TextStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Caps("Effects")
            Picker("Capitals", selection: $style.capitalization) {
                ForEach(Capitalization.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(style.uppercase)
            .help(style.uppercase ? "All caps is on" : "Title Case, Sentence case or lowercase, whatever was typed")
            Picker("List", selection: $style.list) {
                ForEach(ListStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help("A bullet or number before each paragraph")
            row("Letter spacing") {
                Slider(value: $style.tracking, in: -10...40)
                Text("\(Int(style.tracking))").font(Signal.mono(11)).frame(width: 28, alignment: .trailing)
            }

            // Shadow
            Toggle("Shadow", isOn: $style.shadow).toggleStyle(.checkbox)
            if style.shadow {
                let sh = Binding(get: { style.shadowStyle ?? TextShadow() }, set: { style.shadowStyle = $0 })
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        ColorPicker("Color", selection: Binding(get: { sh.wrappedValue.color.color }, set: { sh.wrappedValue.color = RGBA($0) }))
                        Spacer()
                        Menu("Presets") {
                            Button("Soft") { style.shadowStyle = TextShadow() }
                            Button("Hard drop") { var s = TextShadow(); s.blur = 0; s.x = 6; s.y = 6; s.color = RGBA(r: 0, g: 0, b: 0, a: 0.9); style.shadowStyle = s }
                            Button("Long and faint") { var s = TextShadow(); s.blur = 30; s.y = 14; s.color = RGBA(r: 0, g: 0, b: 0, a: 0.5); style.shadowStyle = s }
                        }.fixedSize()
                    }
                    row("Softness") { Slider(value: sh.blur, in: 0...60) }
                    row("Across") { Slider(value: sh.x, in: -40...40) }
                    row("Down") { Slider(value: sh.y, in: -40...40) }
                }
                .padding(.leading, 18)
            }

            // Glow
            Toggle("Glow", isOn: Binding(get: { style.glow != nil }, set: { style.glow = $0 ? TextGlow() : nil })).toggleStyle(.checkbox)
            if let g = style.glow {
                VStack(alignment: .leading, spacing: 6) {
                    ColorPicker("Color", selection: Binding(get: { g.color.color }, set: { style.glow?.color = RGBA($0) }))
                    row("Size") { Slider(value: Binding(get: { g.radius }, set: { style.glow?.radius = $0 }), in: 2...60) }
                }
                .padding(.leading, 18)
            }

            // Gradient
            Toggle("Gradient", isOn: Binding(get: { style.gradient != nil }, set: { style.gradient = $0 ? TextGradient() : nil })).toggleStyle(.checkbox)
            if let g = style.gradient {
                VStack(alignment: .leading, spacing: 6) {
                    ColorPicker("Fades to", selection: Binding(get: { g.color.color }, set: { style.gradient?.color = RGBA($0) }))
                    row("Angle") {
                        Slider(value: Binding(get: { g.angle }, set: { style.gradient?.angle = $0.rounded() }), in: 0...360)
                        Text("\(Int(g.angle))°").font(Signal.mono(11)).frame(width: 34, alignment: .trailing)
                    }
                }
                .padding(.leading, 18)
            }

            // Scrolling
            Toggle("Scrolling", isOn: Binding(get: { style.scroll != nil }, set: { style.scroll = $0 ? TextScroll() : nil }))
                .toggleStyle(.checkbox)
                .help("The words run through the box: a ticker across, or credits up")
            if let sc = style.scroll {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Direction", selection: Binding(get: { sc.direction }, set: { style.scroll?.direction = $0 })) {
                        ForEach(TextScroll.Direction.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                    row("Speed") { Slider(value: Binding(get: { sc.speed }, set: { style.scroll?.speed = $0 }), in: 20...600) }
                    row("Gap") { Slider(value: Binding(get: { sc.gap }, set: { style.scroll?.gap = $0 }), in: 0...1200) }
                }
                .padding(.leading, 18)
            }

            // Box behind each line
            Toggle("Box behind each line", isOn: Binding(get: { style.lineBox != nil }, set: { style.lineBox = $0 ? LineBox() : nil }))
                .toggleStyle(.checkbox)
                .help("A box sized to each line of words, as captions and lower thirds use")
            if let b = style.lineBox {
                VStack(alignment: .leading, spacing: 6) {
                    ColorPicker("Color", selection: Binding(get: { b.color.color }, set: { style.lineBox?.color = RGBA($0) }))
                    row("Padding") { Slider(value: Binding(get: { b.padding }, set: { style.lineBox?.padding = $0 }), in: 0...60) }
                    row("Corners") { Slider(value: Binding(get: { b.radius }, set: { style.lineBox?.radius = $0 }), in: 0...40) }
                }
                .padding(.leading, 18)
            }
        }
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack {
            Text(label).foregroundStyle(Signal.inkMuted).frame(width: 92, alignment: .leading)
            c()
        }
    }
}

/// How the words build when the slide goes live, and how they keep moving. Laid out in the order an
/// operator thinks about it: a ready-made build, a sentence saying what it does, then when, how, timing,
/// what happens once it is in, and leaving.
struct TextBuildInspector: View {
    @Binding var animation: TextAnimation?
    /// Plays the build on the preview above.
    var preview: (() -> Void)? = nil
    /// Hides the None choice and the title when a card around it already says them.
    var embedded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !embedded {
                HStack {
                    Caps("Build")
                    Spacer()
                    previewButton
                }
            }
            HStack {
                Menu {
                    if !embedded { Button("No build") { animation = nil }; Divider() }
                    ForEach(TextAnimation.presets, id: \.0) { name, a in Button(name) { animation = a; preview?() } }
                } label: { Text(title) }
                .fixedSize()
                .help("Ready-made builds. Pick one, then change anything below.")
                Spacer()
                if embedded { previewButton }
            }
            if let a = animation {
                let b = Binding(get: { animation ?? a }, set: { animation = $0 })
                Text(a.sentence).font(Signal.bodySm).foregroundStyle(Signal.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Signal.surfaceRaised))
                row("When") {
                    Picker("", selection: b.start) { ForEach(TextAnimation.Start.allCases, id: \.self) { Text($0.title).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden()
                        .help("With the slide: it plays by itself. Each Next: every press of Next brings in the next piece before the slide moves on.")
                }
                row("Comes in") {
                    Picker("", selection: b.unit) { ForEach(TextAnimation.Unit.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden()
                }
                row("Effect") {
                    Picker("", selection: b.effect) { ForEach(TextAnimation.Effect.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden()
                }
                if a.unit != .all {
                    row("Order") {
                        Picker("", selection: b.order) { ForEach(TextAnimation.Order.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden()
                    }
                }
                Caps("Timing").padding(.top, 4)
                seconds(a.unit == .all ? "Takes" : "Each piece", b.duration, 0.05...3)
                if a.unit != .all && a.start == .withSlide { seconds("Between", b.stagger, 0...1) }
                if a.start == .withSlide { seconds("Wait first", b.delay, 0...5) }
                Caps("Once it's in").padding(.top, 4)
                row("Keeps moving") {
                    Picker("", selection: b.motion) { ForEach(TextAnimation.Motion.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden()
                }
                if a.motion != .none {
                    Picker("Strength", selection: Binding(get: { Self.nearest(a.motionStrength) }, set: { b.wrappedValue.motionStrength = $0 })) {
                        ForEach(TextAnimation.strengths, id: \.1) { Text($0.0).tag($0.1) }
                    }.pickerStyle(.segmented)
                    HStack {
                        Text("Speed").foregroundStyle(Signal.inkMuted).frame(width: 92, alignment: .leading)
                        Slider(value: b.motionSpeed, in: 0.25...3)
                    }
                }
                Toggle("Builds out as the slide leaves", isOn: b.buildOut).toggleStyle(.checkbox)
                    .help("The same build, backwards, while the next slide comes in")
                Text("Plays on every screen and output. Slide thumbnails show the words finished.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            }
        }
    }

    @ViewBuilder private var previewButton: some View {
        if animation != nil, let preview {
            Button { preview() } label: { Label("Preview", systemImage: "play.fill") }.font(Signal.sans(11))
                .help("Plays the build on the slide above")
        }
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack {
            Text(label).foregroundStyle(Signal.inkMuted).frame(width: 92, alignment: .leading)
            c()
        }
    }

    private var title: String {
        guard let a = animation else { return "No build" }
        return TextAnimation.presets.first { $0.1 == a }?.0 ?? "Custom"
    }

    static func nearest(_ v: Double) -> Double {
        TextAnimation.strengths.min { abs($0.1 - v) < abs($1.1 - v) }?.1 ?? 1
    }

    private func seconds(_ label: String, _ v: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(label).foregroundStyle(Signal.inkMuted).frame(width: 92, alignment: .leading)
            Slider(value: v, in: range)
            Text(String(format: "%.2f s", v.wrappedValue)).font(Signal.mono(11)).frame(width: 52, alignment: .trailing)
        }
    }
}

extension TextAnimation {
    /// What the build does, said plainly: "Rises in word by word as the slide goes live, then floats."
    var sentence: String {
        let verb: String
        switch effect {
        case .fade: verb = "Fades in"; case .rise: verb = "Rises in"; case .drop: verb = "Drops in"
        case .slideLeft: verb = "Slides in from the right"; case .slideRight: verb = "Slides in from the left"
        case .zoom: verb = "Zooms in"; case .pop: verb = "Pops in"; case .blur: verb = "Comes into focus"
        case .typewriter: verb = "Types on"; case .maskReveal: verb = "Wipes on"; case .zoomBlur: verb = "Zooms into focus"
        }
        let pieces: String
        switch unit {
        case .character: pieces = "letter by letter"; case .word: pieces = "word by word"
        case .line: pieces = "line by line"; case .all: pieces = "all at once"
        }
        let order = unit == .all || self.order == .forward ? "" : " (\(self.order.title.lowercased()))"
        let when: String
        switch start {
        case .withSlide: when = delay > 0.01 ? String(format: "%.1f s after the slide goes live", delay) : "as the slide goes live"
        case .onClick:
            switch unit {
            case .all: when = "when you press Next"
            case .character: when = "one letter each time you press Next"
            case .word: when = "one word each time you press Next"
            case .line: when = "one line each time you press Next"
            }
        }
        var s = start == .onClick && unit != .all ? "\(verb) \(when)\(order)" : "\(verb) \(pieces)\(order) \(when)"
        if motion != .none { s += ", then keeps moving (\(motion.title.lowercased()))" }
        s += "."
        if buildOut { s += " Builds out as the slide leaves." }
        return s
    }

    /// A few words for badges: "Rise, by word" or "Fade, each Next".
    var short: String {
        start == .onClick ? "\(effect.title), each Next" : "\(effect.title), \(unit.title.lowercased())"
    }
}
