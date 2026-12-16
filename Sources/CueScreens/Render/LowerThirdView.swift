import AppKit
import SwiftUI

/// A lower third on the 1920 by 1080 canvas: its bar comes in with the design's motion as the words go live,
/// the words build after, and the whole thing goes out as the next slide comes. Timed like text builds
/// (`buildStart`, `buildNow`, `buildEnd`), so every screen and output agrees; still and finished without a start.
struct LowerThirdView: View {
    var design: LowerThird
    var words: String
    @Environment(\.buildStart) private var buildStart
    @Environment(\.buildNow) private var buildNow
    @Environment(\.buildEnd) private var buildEnd

    var body: some View {
        if let start = buildStart {
            if let now = buildNow {
                frame(start: start, now: now)
            } else {
                let end = buildEnd.map { $0.addingTimeInterval(design.outLength + 0.1) } ?? start.addingTimeInterval(design.inLength + 0.1)
                TimelineView(BuildSchedule(start: start, end: end)) { ctx in frame(start: start, now: ctx.date) }
            }
        } else {
            frame(start: nil, now: nil)
        }
    }

    /// How far the bar is in: 0 off, 1 fully in.
    private func progress(start: Date?, now: Date?) -> Double {
        guard let start, let now else { return 1 }
        var p = design.motion == .cut ? (now >= start ? 1 : 0) : TextAnimation.easeOut(now.timeIntervalSince(start) / max(0.01, design.duration))
        if let end = buildEnd {
            let out = design.outLength < 0.01 ? (now >= end ? 1 : 0) : min(1, max(0, now.timeIntervalSince(end) / design.outLength))
            p = min(p, 1 - TextAnimation.easeOut(out))
        }
        return p
    }

    /// The bar's width: fitted to the words when it grows with them, never wider than the design's width.
    private func barWidth(_ l1: String, _ l2: String) -> Double {
        guard design.growsWithText else { return design.width }
        func measure(_ s: String, _ st: TextStyle) -> Double {
            let f = NSFont(name: st.font, size: st.size) ?? NSFont.systemFont(ofSize: st.size, weight: .bold)
            return s.split(separator: "\n").map { Double((st.cased(String($0)) as NSString).size(withAttributes: [.font: f]).width) + st.tracking * Double($0.count) }.max() ?? 0
        }
        let logo = design.logoPath != nil ? design.height * 0.7 + design.padding * 0.6 : 0
        let accent = design.accent != nil && design.accentSide == .left ? design.accentSize : 0
        return min(design.width, max(design.height * 1.5, max(measure(l1, design.line1), measure(l2, design.line2)) + design.padding * 2 + logo + accent + 8))
    }

    private func frame(start: Date?, now: Date?) -> some View {
        let (l1, l2) = design.lines(words)
        let p = progress(start: start, now: now)
        let w = barWidth(l1, l2), h = design.height
        let along: Alignment = design.position == .left ? .bottomLeading : design.position == .right ? .bottomTrailing : .bottom
        // Where the motion starts from.
        var dx = 0.0, dy = 0.0, opacity = 1.0, reveal = 1.0
        switch design.motion {
        case .slide:
            if design.position == .center { dy = (1 - p) * (h + design.bottom) }
            else { dx = (1 - p) * (w + design.margin) * (design.position == .left ? -1 : 1) }
        case .wipe: reveal = p
        case .rise: dy = (1 - p) * 50; opacity = p
        case .fade: opacity = p
        case .cut: opacity = p
        }
        return ZStack(alignment: along) {
            Color.clear
            bar(l1, l2, width: w, start: start, leaving: buildEnd != nil && p < 1)
                .frame(width: w, height: h)
                .mask(alignment: design.position == .right ? .trailing : .leading) {
                    Rectangle().frame(width: max(0, w * reveal))
                }
                .opacity(opacity)
                .offset(x: dx, y: dy)
                .padding(.horizontal, design.position == .center ? 0 : design.margin)
                .padding(.bottom, design.bottom)
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .clipped()
    }

    private func bar(_ l1: String, _ l2: String, width: Double, start: Date?, leaving: Bool) -> some View {
        let textAlign: HorizontalAlignment = design.line1.hAlign == .center ? .center : design.line1.hAlign == .trailing ? .trailing : .leading
        return ZStack(alignment: design.accentSide == .left ? .leading : design.accentSide == .top ? .top : .bottom) {
            RoundedRectangle(cornerRadius: design.corner)
                .fill(design.barGradient.map { AnyShapeStyle(LinearGradient(colors: [design.bar.color, $0.color], startPoint: .leading, endPoint: .trailing)) }
                      ?? AnyShapeStyle(design.bar.color))
            if let a = design.accent {
                if design.accentSide == .left {
                    UnevenRoundedRectangle(topLeadingRadius: design.corner, bottomLeadingRadius: design.corner).fill(a.color).frame(width: design.accentSize)
                } else {
                    Rectangle().fill(a.color).frame(height: design.accentSize)
                }
            }
            HStack(spacing: design.padding * 0.6) {
                if let path = design.logoPath, let img = ImageCache.shared.image(path) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(height: design.height * 0.62)
                }
                VStack(alignment: textAlign, spacing: design.lineGap) {
                    // Each line keeps its own alignment (line 2 used to follow line 1).
                    line(l1, design.line1).frame(maxWidth: .infinity, alignment: Self.edge(design.line1.hAlign))
                    if !l2.isEmpty { line(l2, design.line2).frame(maxWidth: .infinity, alignment: Self.edge(design.line2.hAlign)) }
                }
                .frame(maxWidth: .infinity, alignment: Alignment(horizontal: textAlign, vertical: .center))
            }
            .padding(.leading, design.padding + (design.accent != nil && design.accentSide == .left ? design.accentSize : 0))
            .padding(.trailing, design.padding)
            .padding(.vertical, design.padding * 0.35)
            .environment(\.buildStart, start.map { $0.addingTimeInterval(design.textDelay) })
            .environment(\.buildEnd, nil)
        }
        .clipShape(RoundedRectangle(cornerRadius: design.corner))
    }

    static func edge(_ h: HAlign) -> Alignment { h == .center ? .center : (h == .trailing ? .trailing : .leading) }

    private func line(_ s: String, _ style: TextStyle) -> some View {
        var st = style
        if st.animation == nil { st.animation = design.textBuild }
        return StyledText(text: s, style: st).lineLimit(style.shrinkToFit ? 3 : nil)
    }
}
