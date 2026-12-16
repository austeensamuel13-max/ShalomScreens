import SwiftUI

/// A lower third's own editor: a big preview over something like the stream, the words a church really puts
/// there, Play to watch it come in and go out, and every part of it on the right.
struct LowerThirdEditor: View {
    @Binding var design: LowerThird
    var store = Store.shared
    @State private var sample = Sample.song
    @State private var playStart: Date?
    @State private var playEnd: Date?
    @State private var backdrop: String?
    @State private var dragFrom: (Double, Double)?

    enum Sample: String, CaseIterable {
        case song, name, scripture, announcement
        var title: String { switch self { case .song: "Song"; case .name: "Name and title"; case .scripture: "Scripture"; case .announcement: "Announcement" } }
        var words: String {
            switch self {
            case .song: "Amazing grace how sweet the sound\nThat saved a wretch like me"
            case .name: "Pastor Dave Johnson\nLead Pastor, River Run Church"
            case .scripture: "For God so loved the world\nJohn 3:16"
            case .announcement: "Family lunch after the second service\nEveryone is welcome"
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    TextField("Name", text: $design.name).textFieldStyle(.plain).font(Signal.sans(20, .bold)).frame(minWidth: 180)
                    Spacer()
                    Picker("Sample", selection: $sample) { ForEach(Sample.allCases, id: \.self) { Text($0.title).tag($0) } }
                        .pickerStyle(.segmented).fixedSize()
                }
                preview
                HStack(spacing: 8) {
                    PrimaryButton(title: "Play in", icon: "play.fill", height: Signal.controlSM) { playEnd = nil; playStart = Date() }
                    PillButton(title: "Play out") { if playStart == nil { playStart = Date().addingTimeInterval(-10) }; playEnd = Date() }
                    PillButton(title: "Backdrop…") { backdrop = pickFile(images: true) }
                        .help("A picture to preview it over, such as a frame of your stream")
                    if backdrop != nil { PillButton(title: "No backdrop") { backdrop = nil } }
                    Spacer()
                    Text("Drag the bar to move it.").font(Signal.bodySm).foregroundStyle(Signal.inkSubtle)
                }
                usedBy
                Spacer(minLength: 0)
            }
            .padding(18)
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Hairline(vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    layoutSection
                    barSection
                    linesSection
                    motionSection
                }
                .padding(16)
            }
            .frame(width: 330)
            .background(Brand.panel)
        }
    }

    // MARK: Preview

    private var preview: some View {
        GeometryReader { geo in
            let s = min(geo.size.width / canvasSize.width, geo.size.height / canvasSize.height)
            ZStack {
                CanvasFit {
                    ZStack {
                        if let b = backdrop, let img = ImageCache.shared.image(b) {
                            Image(nsImage: img).resizable().aspectRatio(contentMode: .fill).frame(width: canvasSize.width, height: canvasSize.height).clipped()
                        } else {
                            LinearGradient(colors: [Color(white: 0.32), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
                            Circle().fill(Color(white: 0.4)).frame(width: 300).offset(y: -120)
                            RoundedRectangle(cornerRadius: 120).fill(Color(white: 0.36)).frame(width: 620, height: 520).offset(y: 330)
                        }
                        LowerThirdView(design: design, words: sample.words)
                            .environment(\.buildStart, playStart)
                            .environment(\.buildEnd, playEnd)
                    }
                }
            }
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { v in
                    let from = dragFrom ?? (design.margin, design.bottom)
                    if dragFrom == nil { dragFrom = from }
                    let dx = v.translation.width / s, dy = v.translation.height / s
                    design.margin = max(0, (from.0 + (design.position == .right ? -dx : dx)).rounded())
                    design.bottom = max(0, (from.1 - dy).rounded())
                }
                .onEnded { _ in dragFrom = nil })
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Signal.line))
    }

    private var usedBy: some View {
        let looks = store.show.looks.filter { $0.screens.values.contains { $0.lowerThirdID == design.id } }
        return VStack(alignment: .leading, spacing: 6) {
            Caps("Used by")
            if looks.isEmpty {
                Text("No look uses it yet. Open a look and choose it as a screen's lower third, usually the stream's.")
                    .font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
            } else {
                Text(looks.map(\.name).joined(separator: ", ")).font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
            }
        }
    }

    // MARK: Inspector

    private var layoutSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caps("Layout")
            Picker("Position", selection: $design.position) { ForEach(LowerThird.Position.allCases, id: \.self) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented)
            slider("Width", $design.width, 300...1920)
            Toggle("Fit the bar to the words", isOn: $design.growsWithText).toggleStyle(.checkbox)
            slider("Height", $design.height, 60...500)
            slider("From the side", $design.margin, 0...400)
            slider("From the bottom", $design.bottom, 0...600)
            slider("Padding", $design.padding, 0...120)
        }
    }

    private var barSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caps("Bar")
            ColorPicker("Color", selection: Binding(get: { design.bar.color }, set: { design.bar = RGBA($0) }))
            Toggle("Fades across to", isOn: Binding(get: { design.barGradient != nil }, set: { design.barGradient = $0 ? RGBA(r: 0.12, g: 0.2, b: 0.32, a: 0.9) : nil }))
                .toggleStyle(.checkbox)
            if let g = design.barGradient {
                ColorPicker("Second color", selection: Binding(get: { g.color }, set: { design.barGradient = RGBA($0) })).padding(.leading, 18)
            }
            slider("Corners", $design.corner, 0...90)
            Toggle("Accent", isOn: Binding(get: { design.accent != nil }, set: { design.accent = $0 ? RGBA(r: 202 / 255, g: 231 / 255, b: 249 / 255) : nil }))
                .toggleStyle(.checkbox)
            if let a = design.accent {
                VStack(alignment: .leading, spacing: 6) {
                    ColorPicker("Color", selection: Binding(get: { a.color }, set: { design.accent = RGBA($0) }))
                    Picker("Edge", selection: $design.accentSide) { ForEach(LowerThird.AccentSide.allCases, id: \.self) { Text($0.title).tag($0) } }
                    slider("Thickness", $design.accentSize, 2...40)
                }
                .padding(.leading, 18)
            }
            HStack {
                Text(design.logoPath.map { ($0 as NSString).lastPathComponent } ?? "No logo").lineLimit(1).foregroundStyle(Signal.inkMuted)
                Spacer()
                PillButton(title: "Logo…") { if let p = pickFile(images: true) { design.logoPath = p } }
                if design.logoPath != nil { PillButton(title: "Remove") { design.logoPath = nil } }
            }
        }
    }

    private var linesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Caps("Words")
            Picker("Lines", selection: $design.split) { ForEach(LowerThird.Split.allCases, id: \.self) { Text($0.title).tag($0) } }
            slider("Gap between", $design.lineGap, -10...60)
            DisclosureGroup("First line") {
                VStack(alignment: .leading, spacing: 10) {
                    ThemeTextInspector(style: $design.line1)
                    TextEffectsInspector(style: $design.line1)
                }
                .padding(.top, 6)
            }
            if design.split == .firstLine {
                DisclosureGroup("Second line") {
                    VStack(alignment: .leading, spacing: 10) {
                        ThemeTextInspector(style: $design.line2)
                        TextEffectsInspector(style: $design.line2)
                    }
                    .padding(.top, 6)
                }
            }
        }
    }

    private var motionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caps("Motion")
            Picker("Bar comes in", selection: $design.motion) { ForEach(LowerThird.Motion.allCases, id: \.self) { Text($0.title).tag($0) } }
            if design.motion != .cut {
                slider("Takes", $design.duration, 0.15...2, unit: "s")
            }
            TextBuildInspector(animation: $design.textBuild) { playEnd = nil; playStart = Date() }
            if design.textBuild != nil {
                slider("Words wait", $design.textDelay, 0...2, unit: "s")
            }
            Text("It goes out the way it came in, as the words leave or the next slide comes.")
                .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
        }
    }

    private func slider(_ label: String, _ v: Binding<Double>, _ range: ClosedRange<Double>, unit: String = "") -> some View {
        HStack {
            Text(label).foregroundStyle(Signal.inkMuted).frame(width: 104, alignment: .leading)
            Slider(value: v, in: range)
            Text(unit == "s" ? String(format: "%.2f", v.wrappedValue) : "\(Int(v.wrappedValue))").font(Signal.mono(11)).frame(width: 38, alignment: .trailing)
        }
    }
}
