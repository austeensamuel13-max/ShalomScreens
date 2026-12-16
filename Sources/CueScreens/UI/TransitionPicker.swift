import SwiftUI

/// Kind, direction and length of a transition, with a small preview that
/// plays it over and over.
struct TransitionEditor: View {
    @Binding var transition: Transition
    var opaque = true
    var showPreview = true

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            if showPreview { TransitionPreview(transition: transition, opaque: opaque).frame(width: 96, height: 54) }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Picker("", selection: $transition.kind) {
                        ForEach(Transition.Kind.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    .help("How the change looks: Cut is instant, the others blend or move")
                    if transition.kind.hasDirection {
                        Picker("", selection: $transition.direction) {
                            ForEach(Transition.Direction.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        .help("Which way the transition moves")
                    }
                }
                if transition.kind != .cut {
                    HStack(spacing: 6) {
                        Slider(value: $transition.duration, in: 0.1...3, step: 0.1).frame(width: 140).controlSize(.small)
                            .help("How long the transition takes, in seconds")
                        Text(String(format: "%.1f s", transition.duration)).font(Signal.mono(11)).foregroundStyle(Signal.inkMuted)
                    }
                }
            }
        }
    }
}

/// A transition that can follow the level above it: "Use the show's" until
/// the operator gives this one its own.
struct InheritedTransitionEditor: View {
    var title: String
    @Binding var transition: Transition?
    var inherited: Transition
    var inheritedFrom: String
    var opaque = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title).font(Signal.sans(12, .semibold))
                Spacer()
                Toggle("Its own", isOn: Binding(get: { transition != nil }, set: { transition = $0 ? inherited : nil }))
                    .toggleStyle(.checkbox).font(Signal.sans(11))
                    .help("Give this its own transition instead of using the one it inherits")
            }
            if transition != nil {
                TransitionEditor(transition: Binding(get: { transition ?? inherited }, set: { transition = $0 }), opaque: opaque)
            } else {
                Text("\(inherited.summary), \(inheritedFrom)").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            }
        }
    }
}

/// Two cards trading places with the transition, again and again.
struct TransitionPreview: View {
    var transition: Transition
    var opaque = true
    @State private var flip = false
    @State private var timer: Timer?

    var body: some View {
        CanvasFit(background: .black) {
            LayerTransition(key: AnyHashable(flip), item: flip, transition: transition, opaque: opaque) { b in
                ZStack {
                    if opaque {
                        LinearGradient(colors: b ? [Signal.accent, Signal.preview] : [Color(red: 0.95, green: 0.55, blue: 0.2), Color(red: 0.6, green: 0.15, blue: 0.3)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                    Text(b ? "B" : "A").font(.custom("Figtree", size: 520).weight(.black)).foregroundStyle(.white)
                }
                .frame(width: canvasSize.width, height: canvasSize.height)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Signal.rXS))
        .overlay(RoundedRectangle(cornerRadius: Signal.rXS).stroke(Signal.line))
        .onAppear { schedule() }
        .onChange(of: transition) { schedule() }
        .onDisappear { timer?.invalidate() }
    }

    private func schedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: max(1.2, transition.seconds + 0.9), repeats: true) { _ in
            MainActor.assumeIsolated { flip.toggle() }
        }
    }
}

/// The show's two transitions, for Settings and the Layers popover.
struct ShowTransitions: View {
    var store = Store.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Slides (words)").font(Signal.sans(12, .semibold))
                TransitionEditor(transition: store.showBinding.slideTransition, opaque: false)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Media (backgrounds and video)").font(Signal.sans(12, .semibold))
                TransitionEditor(transition: store.showBinding.mediaTransition, opaque: true)
            }
            Text("A presentation or a single slide can have its own, in the editor.")
                .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
        }
    }
}

/// The show's transitions on the main screen:
/// words and media each Cut or Fade, with a fader and a box to type the time.
/// Edit mode only; a presentation or slide with its own still wins.
struct TransitionBar: View {
    var store = Store.shared

    var body: some View {
        // A narrow window drops the heading, then the faders; the boxes stay.
        ViewThatFits(in: .horizontal) {
            row(heading: true, faders: true)
            row(heading: false, faders: true)
            row(heading: false, faders: false)
        }
        .padding(.horizontal, 16)
        .frame(height: 36)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Signal.surface)
    }

    private func row(heading: Bool, faders: Bool) -> some View {
        HStack(spacing: 18) {
            if heading { Caps("Transitions").fixedSize() }
            LayerTransitionControl(title: "Words", transition: store.showBinding.slideTransition, fader: faders)
            Hairline(vertical: true).frame(height: 16)
            LayerTransitionControl(title: "Media", transition: store.showBinding.mediaTransition, fader: faders)
        }
        .fixedSize()
    }
}

/// Cut or Fade, the fader, and the seconds box for one layer.
struct LayerTransitionControl: View {
    var title: String
    @Binding var transition: Transition
    var fader = true

    static let range: ClosedRange<Double> = 0.1...10
    private var fades: Bool { transition.kind != .cut }

    /// Cut and Fade; a push or wipe set in Settings shows as a third choice.
    private var kinds: [Transition.Kind] {
        [.cut, .dissolve] + ([.cut, .dissolve].contains(transition.kind) ? [] : [transition.kind])
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(Signal.sans(12, .semibold)).fixedSize()
            Picker("", selection: Binding(get: { transition.kind }, set: { k in
                transition.kind = k
                if k != .cut, transition.duration < 0.1 { transition.duration = 0.5 }
            })) {
                ForEach(kinds) { Text($0 == .dissolve ? "Fade" : $0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help("Cut changes at once; Fade dissolves over the time set here")
            if fader {
                Slider(value: Binding(get: { min(transition.duration, 5) },
                                      set: { transition.duration = ($0 * 10).rounded() / 10 }), in: 0.1...5)
                    .frame(width: 110).controlSize(.small)
                    .disabled(!fades)
            }
            TextField("", value: Binding(get: { transition.duration },
                                         set: { transition.duration = min(Self.range.upperBound, max(Self.range.lowerBound, $0)) }),
                      format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder).font(Signal.mono(12)).multilineTextAlignment(.trailing)
                .frame(width: 48)
                .disabled(!fades)
                .accessibilityLabel("\(title) fade time in seconds")
            Text("s").font(Signal.sans(11)).foregroundStyle(Signal.inkMuted).fixedSize()
        }
        .fixedSize()
        .help("\(title): the show's default. A presentation or a slide can have its own, in the editor.")
    }
}
