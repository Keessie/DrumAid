import SwiftUI

// Drum notation for the Study page, in the style of tools/notation_preview.py: two bars per line, percussion clef, counting
// line, coloured flag labels on top, a vertical playhead, ALL NOTEHEADS WHITE. The quantising is in Core/DrumNotation.swift.

/// Everything one bar needs to be drawn.
struct NotationBarItem: Equatable {
    var index: Int
    var number: Int
    var bar: NotatedBar
    var flagText: String?
    var flagColor: Color?
    /// 0...1 across the bar (by beats) when the playhead is in this bar.
    var playhead: Double?
    var loop: LoopShade = .none
}

struct NotationSystemData: Equatable {
    var bars: [NotationBarItem]
    var timeTop: Int?
    var timeBottom: Int?
}

/// Where things sit on one line of notation. All distances are in staff spaces (S) or points.
struct NotationLayout {
    let space: CGFloat
    let width: CGFloat
    let perSystem: Int
    let timeSigDigits: Int            // digits of the time signature numerator (0 = none on this line)

    var margin: CGFloat { 2.2 * space }
    var staffLeft: CGFloat { margin + 3.2 * space }
    var staffRight: CGFloat { width - margin }
    var barsLeft: CGFloat {
        let base = margin + 6.2 * space
        return timeSigDigits > 0 ? base + 1.3 * space + CGFloat(timeSigDigits) * 1.8 * space : base + 0.6 * space
    }
    var barWidth: CGFloat { (width - margin - barsLeft) / CGFloat(perSystem) }
    /// The staff is stretched vertically (line spacing 1.3 x the glyph size) so the music gets more height and the band above it is small.
    static let stretch: CGFloat = 1.3
    var vertical: CGFloat { space * NotationLayout.stretch }
    var staffBottom: CGFloat { 9.3 * vertical }
    var height: CGFloat { NotationLayout.rowHeight(space: space) }

    static func rowHeight(space: CGFloat) -> CGFloat { 12.6 * space * stretch }

    /// Bars per line and staff space for a given width: 2 bars on a phone, 3-4 on an iPad.
    static func plan(width: CGFloat) -> (perSystem: Int, space: CGFloat) {
        let n = width < 600 ? 2 : (width < 900 ? 3 : 4)
        let space = min(max(width / (25 * CGFloat(n) + 9), 5), 11)
        return (n, space)
    }

    func barX(_ k: Int) -> CGFloat { barsLeft + CGFloat(k) * barWidth }
}

struct NotationPainter {
    let layout: NotationLayout
    var S: CGFloat { layout.space }

    private let ink = Theme.cream
    private let chrome = Theme.chrome
    private let accent = Theme.bronze

    /// Staff position (staff spaces above the bottom line) per class: kick, snare, toms, hi-hat, cymbals.
    private let position: [CGFloat] = [0.5, 2.5, 3.0, 4.5, 5.0]

    private var V: CGFloat { layout.vertical }
    private func y(_ sp: CGFloat) -> CGFloat { layout.staffBottom - sp * V }
    private var lineWidth: CGFloat { max(0.8, S * 0.12) }
    private var stemWidth: CGFloat { max(1.0, S * 0.17) }

    // MARK: primitives

    private func glyph(_ ctx: inout GraphicsContext, _ code: UInt16, x: CGFloat, sp: CGFloat, color: Color) {
        guard let outline = BravuraFont.shared.path(code, space: S) else { return }
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: x, ty: y(sp))
        ctx.fill(outline.applying(flip), with: .color(color))
    }

    private func line(_ ctx: inout GraphicsContext, _ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat,
                      color: Color, width: CGFloat) {
        var path = Path()
        path.move(to: CGPoint(x: x0, y: y0))
        path.addLine(to: CGPoint(x: x1, y: y1))
        ctx.stroke(path, with: .color(color), lineWidth: width)
    }

    private func label(_ ctx: inout GraphicsContext, _ text: String, x: CGFloat, baseline: CGFloat, size: CGFloat,
                       color: Color, bold: Bool = false, anchor: UnitPoint = .bottomLeading) {
        let t = Text(text).font(.system(size: size, weight: bold ? .bold : .regular)).foregroundColor(color)
        ctx.draw(t, at: CGPoint(x: x, y: baseline), anchor: anchor)
    }

    // MARK: one line of notation

    func draw(_ ctx: inout GraphicsContext, _ data: NotationSystemData) {
        // staff, clef, time signature
        for k in 0..<5 {
            line(&ctx, layout.staffLeft, y(CGFloat(k)), layout.staffRight, y(CGFloat(k)), color: chrome, width: lineWidth)
        }
        glyph(&ctx, SMuFL.percussionClef, x: layout.margin + 3.4 * S, sp: 2.0, color: ink)
        line(&ctx, layout.staffLeft, y(0), layout.staffLeft, y(4), color: chrome, width: lineWidth * 1.3)
        if let top = data.timeTop, let bottom = data.timeBottom {
            drawNumber(&ctx, top, x: layout.margin + 6.2 * S, sp: 3.0)
            drawNumber(&ctx, bottom, x: layout.margin + 6.2 * S, sp: 1.0)
        }
        for (k, item) in data.bars.enumerated() {
            drawBar(&ctx, item, x0: layout.barX(k), x1: layout.barX(k) + layout.barWidth)
        }
    }

    private func drawNumber(_ ctx: inout GraphicsContext, _ number: Int, x: CGFloat, sp: CGFloat) {
        var cursor = x
        for ch in String(number) {
            if let d = ch.wholeNumberValue {
                glyph(&ctx, SMuFL.timeSigDigit(d), x: cursor, sp: sp, color: ink)
                cursor += 1.8 * S
            }
        }
    }

    // MARK: one bar

    private func drawBar(_ ctx: inout GraphicsContext, _ item: NotationBarItem, x0: CGFloat, x1: CGFloat) {
        let bar = item.bar
        let gx0 = x0 + 1.6 * S
        let gx1 = x1 - 0.8 * S
        let slots = max(bar.slotCount, 1)
        func sx(_ slot: CGFloat) -> CGFloat { gx0 + (gx1 - gx0) * slot / CGFloat(slots) }

        switch item.loop {
        case .none:
            break
        case .saved(let enabled):
            ctx.fill(Path(CGRect(x: x0, y: 1, width: x1 - x0, height: layout.height - 2)), with: .color(Color.green.opacity(enabled ? 0.13 : 0.05)))
            line(&ctx, x0, 2, x1, 2, color: Color.green.opacity(enabled ? 0.9 : 0.4), width: 2)
        case .draft:
            ctx.fill(Path(CGRect(x: x0, y: 1, width: x1 - x0, height: layout.height - 2)), with: .color(Color.green.opacity(0.28)))
            line(&ctx, x0, 2, x1, 2, color: Color.green, width: 2)
        }
        if item.playhead != nil {
            let rect = CGRect(x: x0, y: 1, width: x1 - x0, height: layout.height - 2)
            ctx.fill(Path(rect), with: .color(accent.opacity(0.10)))
        }

        // bar number and flag label
        let numberSize = max(9, S * 1.5)
        let tagColor = item.flagColor ?? chrome
        label(&ctx, "\(item.number)", x: x0 + 2, baseline: y(8.0), size: numberSize, color: tagColor, bold: true)
        if let text = item.flagText, let color = item.flagColor {
            let fx = x0 + 2 + CGFloat(String(item.number).count) * 0.9 * numberSize * 0.62 + 0.8 * S
            var flag = Path()
            flag.move(to: CGPoint(x: fx, y: y(8.1)))
            flag.addLine(to: CGPoint(x: fx, y: y(9.1)))
            flag.addLine(to: CGPoint(x: fx + 1.0 * S, y: y(8.6)))
            flag.closeSubpath()
            ctx.fill(flag, with: .color(color))
            let shown = text.count > 14 ? String(text.prefix(13)) + "…" : text
            label(&ctx, shown, x: fx + 1.4 * S, baseline: y(8.0), size: max(8, S * 1.15), color: color)
        }

        // add-note button (15 pt) at the top right of a bar that has no note yet
        if item.flagText == nil {
            let r: CGFloat = 7.5
            let c = CGPoint(x: x1 - r - 4, y: max(r + 2, y(8.4)))
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                       with: .color(chrome.opacity(0.8)), lineWidth: 1.2)
            line(&ctx, c.x - r * 0.5, c.y, c.x + r * 0.5, c.y, color: chrome.opacity(0.8), width: 1.2)
            line(&ctx, c.x, c.y - r * 0.5, c.x, c.y + r * 0.5, color: chrome.opacity(0.8), width: 1.2)
        }

        // bar line
        line(&ctx, x1, y(0), x1, y(4), color: chrome, width: lineWidth * 1.3)

        // voices: hands up, feet down (rests of the feet are hidden)
        drawVoice(&ctx, bar.hands, bar: bar, sx: sx, up: true)
        drawVoice(&ctx, bar.feet, bar: bar, sx: sx, up: false)

        // playhead
        if let p = item.playhead {
            let px = sx(CGFloat(p) * CGFloat(slots))
            line(&ctx, px, y(7.4), px, y(-2.9), color: accent, width: max(1.5, S * 0.22))
        }
    }

    // MARK: a voice: rests, noteheads, stems, beams

    private func drawVoice(_ ctx: inout GraphicsContext, _ beats: [NotatedBeat], bar: NotatedBar,
                           sx: (CGFloat) -> CGFloat, up: Bool) {
        for (b, beat) in beats.enumerated() {
            if up {
                // only rests that mean something: nothing in a beat where the bass drum plays and the hands do not
                for rest in bar.handRests(beat: b) {
                    drawRest(&ctx, rest, x: sx(CGFloat(rest.slot)), subs: bar.subs)
                }
            }
            var tips: [(x: CGFloat, tip: CGFloat, duration: Int)] = []
            for note in beat.notes {
                let x = sx(CGFloat(note.slot))
                let sps = note.classes.map { position[$0] }
                for cls in note.classes {
                    if cls == 4 {            // ledger line under the cymbal head
                        line(&ctx, x - 0.35 * S, y(5.0), x + 1.55 * S, y(5.0), color: chrome, width: lineWidth)
                    }
                    glyph(&ctx, (cls == 3 || cls == 4) ? SMuFL.noteheadX : SMuFL.noteheadBlack, x: x, sp: position[cls], color: ink)
                }
                if DrumNotation.isDotted(duration: note.duration), let first = note.classes.first {
                    let sp = position[first]
                    let dotSp = abs(sp - sp.rounded()) < 1e-6 ? sp + 0.5 : sp
                    glyph(&ctx, SMuFL.augmentationDot, x: x + 1.5 * S, sp: dotSp, color: ink)
                }
                guard let low = sps.min(), let high = sps.max() else { continue }
                if up {
                    let tip = max(high + 2.8, high >= 4.5 ? 7.0 : high + 2.8)
                    let xs = x + 1.18 * S
                    line(&ctx, xs, y(low + 0.15), xs, y(tip), color: ink, width: stemWidth)
                    tips.append((xs, tip, note.duration))
                } else {
                    let tip = low - 2.8
                    line(&ctx, x, y(low - 0.15), x, y(tip), color: ink, width: stemWidth)
                    tips.append((x, tip, note.duration))
                }
            }
            drawBeams(&ctx, tips, subs: bar.subs, up: up)
        }
    }

    private func drawRest(_ ctx: inout GraphicsContext, _ rest: NotatedRest, x: CGFloat, subs: Int) {
        let code: UInt16
        if subs == 4 {
            switch rest.duration {
            case 4: code = SMuFL.restQuarter
            case 3, 2: code = SMuFL.rest8th
            default: code = SMuFL.rest16th
            }
        } else {
            code = rest.duration >= 3 ? SMuFL.restQuarter : SMuFL.rest8th
        }
        glyph(&ctx, code, x: x + 0.1 * S, sp: 3.0, color: chrome)
        if rest.duration == 3 {
            glyph(&ctx, SMuFL.augmentationDot, x: x + 1.3 * S, sp: 3.5, color: chrome)
        }
    }

    private func drawBeams(_ ctx: inout GraphicsContext, _ tips: [(x: CGFloat, tip: CGFloat, duration: Int)],
                           subs: Int, up: Bool) {
        let beamed = tips.filter { DrumNotation.beamLevel(duration: $0.duration, subs: subs) >= 1 }
        guard !beamed.isEmpty else { return }
        let thickness = max(1.4, 0.5 * S)

        // a filled beam bar hanging from `yy` towards the noteheads
        func beam(_ xa: CGFloat, _ xb: CGFloat, _ yy: CGFloat, ctx: inout GraphicsContext) {
            let top = up ? yy : yy - thickness
            ctx.fill(Path(CGRect(x: xa, y: top, width: xb - xa, height: thickness)), with: .color(ink))
        }

        if beamed.count >= 2 {
            let common = up ? (beamed.map { $0.tip }.max() ?? 0) : (beamed.map { $0.tip }.min() ?? 0)
            for item in beamed {                     // bring every stem to the common beam height
                line(&ctx, item.x, y(item.tip), item.x, y(common), color: ink, width: stemWidth)
            }
            let y1 = y(common)
            beam(beamed[0].x - 0.6, beamed[beamed.count - 1].x + 0.6, y1, ctx: &ctx)
            for (i, item) in beamed.enumerated() where DrumNotation.beamLevel(duration: item.duration, subs: subs) >= 2 {
                let y2 = y1 + 0.75 * S * (up ? 1 : -1)
                let leftOK = i > 0 && DrumNotation.beamLevel(duration: beamed[i - 1].duration, subs: subs) >= 2
                let rightOK = i + 1 < beamed.count && DrumNotation.beamLevel(duration: beamed[i + 1].duration, subs: subs) >= 2
                if rightOK {
                    beam(item.x - 0.6, beamed[i + 1].x + 0.6, y2, ctx: &ctx)
                } else if !leftOK {
                    let stub = 1.1 * S
                    if i + 1 < beamed.count {
                        beam(item.x - 0.6, item.x + stub, y2, ctx: &ctx)
                    } else {
                        beam(item.x - stub, item.x + 0.6, y2, ctx: &ctx)
                    }
                }
            }
        } else if let only = beamed.first {
            if up {
                let code = DrumNotation.beamLevel(duration: only.duration, subs: subs) >= 2 ? SMuFL.flag16thUp : SMuFL.flag8thUp
                glyph(&ctx, code, x: only.x, sp: only.tip, color: ink)
            } else {
                beam(only.x, only.x + 1.0 * S, y(only.tip), ctx: &ctx)     // down-stem flag: a short beam stub
            }
        }
    }
}

/// One line of notation (two bars). Redrawn only when its data changes.
struct NotationSystemView: View, Equatable {
    let data: NotationSystemData
    let space: CGFloat
    let perSystem: Int
    let onSeek: (Int) -> Void
    let onNote: (Int) -> Void

    static func == (lhs: NotationSystemView, rhs: NotationSystemView) -> Bool {
        lhs.data == rhs.data && lhs.space == rhs.space && lhs.perSystem == rhs.perSystem
    }

    private func makeLayout(width: CGFloat) -> NotationLayout {
        NotationLayout(space: space, width: width, perSystem: perSystem,
                       timeSigDigits: data.timeTop.map { String($0).count } ?? 0)
    }

    var body: some View {
        GeometryReader { geo in
            let layout = makeLayout(width: geo.size.width)
            Canvas { ctx, _ in
                NotationPainter(layout: layout).draw(&ctx, data)
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { value in
                // taps on the clef / time signature area count for the first bar of the line
                let raw = Int(((value.location.x - layout.barsLeft) / layout.barWidth).rounded(.down))
                let k = value.location.x < layout.barsLeft ? 0 : raw
                guard k >= 0, k < data.bars.count else { return }
                // above the staff: the bar number / flag area opens the note editor, the rest jumps to the bar
                if value.location.y < layout.staffBottom - 7.2 * layout.vertical {
                    onNote(data.bars[k].index)
                } else {
                    onSeek(data.bars[k].index)
                }
            })
        }
        .frame(height: NotationLayout.rowHeight(space: space))
    }
}

/// Position of the playhead across a bar (0...1, by beats, the same mapping as the grid). Shared by the Study list
/// and the Player's two-bar notation line.
func notationPlayheadFraction(engine: PlayerEngine, times: [Double]) -> Double? {
    let p = engine.position
    guard times.count >= 2, p >= times[0] - 0.02, p <= times[times.count - 1] else { return nil }
    var j = 0
    while j + 2 < times.count && times[j + 1] <= p { j += 1 }
    let span = times[j + 1] - times[j]
    guard span > 0 else { return nil }
    let beats = Double(j) + min(max((p - times[j]) / span, 0), 1)
    return min(max(beats / Double(times.count - 1), 0), 1)
}

/// The current and the next bars (two or three, as fitted) as ONE line of notation - the Player page's Notation mode.
/// The same painter, taps (top area = note editor, the rest = jump to the bar) and playhead as the Study list; the time
/// signature is shown because this is a line of its own.
/// The staff size follows the card width, measured with a preference key (the BarFramesKey pattern of StudyView):
/// the view itself is the height-definite NotationSystemView, so it can live in the player's VStack/ScrollView
/// without collapsing - a bare GeometryReader there would get an indefinite height and vanish.
private struct NotationPairWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct NotationPairView: View {
    @ObservedObject var engine: PlayerEngine
    let barsInView: Int             // two or three, from the Player's measured card width
    let onSeek: (Int) -> Void
    let onNote: (Int) -> Void

    @State private var cardWidth: CGFloat = 0

    /// The staff-space formula of NotationLayout.plan, pinned to `barsInView`; before the first measurement a typical
    /// phone value is used, corrected by the preference right after.
    private var space: CGFloat {
        guard cardWidth > 0 else { return 6 }
        return min(max(cardWidth / (25 * CGFloat(barsInView) + 9), 5), 11)
    }

    var body: some View {
        NotationSystemView(data: data, space: space, perSystem: barsInView, onSeek: onSeek, onNote: onNote)
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: NotationPairWidthKey.self, value: geo.size.width)
                }
            )
            .onPreferenceChange(NotationPairWidthKey.self) { cardWidth = $0 }
    }

    private var data: NotationSystemData {
        let base = max(engine.currentBarIndex, 0)
        let compound = engine.song?.isTernary ?? false
        var items: [NotationBarItem] = []
        for index in base..<(base + barsInView) where index < engine.bars.count {
            let times = engine.beatTimesInBar(index)
            let notes = engine.notesInBar(index)
            items.append(NotationBarItem(
                index: index,
                number: engine.barNumber(forIndex: index),
                bar: DrumNotation.quantizeBar(beatTimes: times, hits: engine.hits, compound: compound),
                flagText: notes.first?.text,
                flagColor: engine.noteColor(inBar: index),
                playhead: index == engine.currentBarIndex ? notationPlayheadFraction(engine: engine, times: times) : nil,
                loop: engine.isInLoop(bar: index) ? .saved(enabled: engine.loopEnabled) : .none))
        }
        var top: Int?
        var bottom: Int?
        if let song = engine.song {
            top = compound ? song.beatsPerBar * 3 : song.beatsPerBar
            bottom = compound ? 8 : 4
        }
        return NotationSystemData(bars: items, timeTop: top, timeBottom: bottom)
    }
}

/// The notation page: all bars of the song (2 per line on a phone, 3-4 on an iPad), following the playhead.
struct NotationListView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var engine: PlayerEngine
    let follow: Bool

    @State private var draftLoop: ClosedRange<Int>?
    @StateObject private var scroller = ScrollDriver()

    var body: some View {
        GeometryReader { geo in
            // Three bars per line at every width (v21, user request); the staff space follows the plan's formula
            // pinned at 3 bars, clamped 5...11 - the same math as the Player's NotationPairView.
            let perSystem = 3
            let space = min(max(geo.size.width / (25 * CGFloat(perSystem) + 9), 5), 11)
            let rows = (engine.bars.count + perSystem - 1) / perSystem
            let compound = engine.song?.isTernary ?? false
            let current = engine.currentBarIndex
            ScrollViewReader { proxy in
                TrackedScroll(driver: scroller) {
                    LazyVStack(spacing: 2) {
                        ForEach(0..<rows, id: \.self) { row in
                            NotationSystemView(data: systemData(row: row, perSystem: perSystem, compound: compound, current: current),
                                               space: space, perSystem: perSystem,
                                               onSeek: { engine.seekToBar($0) },
                                               onNote: { index in
                                                   app.noteTarget = NoteTarget(barIndex: index,
                                                                               noteID: engine.notesInBar(index).first?.id)
                                               })
                                .equatable()
                                .id(row)
                        }
                    }
                    .padding(.bottom, 12)
                    .coordinateSpace(name: "notationContent")
                    // press and hold a bar, then drag over the bars: that is the section repeat (whole bars); the list autoscrolls
                    .loopSelection(space: "notationContent",
                                   barAt: { barIndex(at: $0, width: geo.size.width, perSystem: perSystem, space: space,
                                                     rows: rows, compound: compound) },
                                   barCount: engine.bars.count,
                                   scroller: scroller,
                                   draft: $draftLoop,
                                   onCommit: { engine.setLoop(from: $0.lowerBound, to: $0.upperBound) })
                }
                .overlay(alignment: .trailing) {
                    ScrollHandle(driver: scroller)
                        .frame(width: 24)
                }
                .onChange(of: current) { _, newIndex in
                    if follow && newIndex >= 0 && draftLoop == nil {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(max(newIndex / perSystem, 0), anchor: .top)
                        }
                    }
                }
            }
        }
    }

    private func systemData(row: Int, perSystem: Int, compound: Bool, current: Int) -> NotationSystemData {
        var items: [NotationBarItem] = []
        for k in 0..<perSystem {
            let index = row * perSystem + k
            guard index < engine.bars.count else { break }
            let times = engine.beatTimesInBar(index)
            let notes = engine.notesInBar(index)
            items.append(NotationBarItem(
                index: index,
                number: engine.barNumber(forIndex: index),
                bar: DrumNotation.quantizeBar(beatTimes: times, hits: engine.hits, compound: compound),
                flagText: notes.first?.text,
                flagColor: engine.noteColor(inBar: index),
                playhead: index == current ? notationPlayheadFraction(engine: engine, times: times) : nil,
                loop: loopShade(index)))
        }
        var top: Int?
        var bottom: Int?
        if row == 0, let song = engine.song {
            top = compound ? song.beatsPerBar * 3 : song.beatsPerBar
            bottom = compound ? 8 : 4
        }
        return NotationSystemData(bars: items, timeTop: top, timeBottom: bottom)
    }

    private func loopShade(_ index: Int) -> LoopShade {
        if let draft = draftLoop, draft.contains(index) { return .draft }
        return engine.isInLoop(bar: index) ? .saved(enabled: engine.loopEnabled) : .none
    }

    /// The bar under a point of the scrolling content (rows have a fixed height, `perSystem` bars per row).
    private func barIndex(at point: CGPoint, width: CGFloat, perSystem: Int, space: CGFloat, rows: Int, compound: Bool) -> Int? {
        let rowHeight = NotationLayout.rowHeight(space: space) + 2          // row height + LazyVStack spacing
        guard point.y >= 0 else { return nil }
        let row = Int(point.y / rowHeight)
        guard row >= 0, row < rows else { return nil }
        var digits = 0
        if row == 0, let song = engine.song { digits = String(compound ? song.beatsPerBar * 3 : song.beatsPerBar).count }
        let layout = NotationLayout(space: space, width: width, perSystem: perSystem, timeSigDigits: digits)
        let k = point.x < layout.barsLeft ? 0 : min(perSystem - 1, max(0, Int((point.x - layout.barsLeft) / layout.barWidth)))
        let index = row * perSystem + k
        return index < engine.bars.count ? index : engine.bars.count - 1
    }
}
