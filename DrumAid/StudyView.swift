import SwiftUI

/// Approximate rendered height of a `StudyBarRow` (header + 78 pt grid + paddings). The dim placeholders that stand in
/// for missing bars use it: a flexible frame would collapse under a scrolling list's indefinite height proposal (the
/// v19 notation-collapse trap).
let studyRowPlaceholderHeight: CGFloat = 110

/// Page 3: study. Every bar as a drum grid with the transcribed hits placed on the bar's beat grid, the beat-grid tools
/// (to see and fix whether the hits line up with the detected beats) and full note editing. The playback controls are
/// docked at the bottom.
struct StudyView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var engine: PlayerEngine

    @State private var follow = true
    @AppStorage("studyShowsNotation") private var showsNotation = false
    @State private var draftLoop: ClosedRange<Int>?
    @State private var frameStore = BarFrameStore()
    @StateObject private var scroller = ScrollDriver()

    var body: some View {
        if let song = engine.song {
            VStack(alignment: .leading, spacing: 8) {
                header(song)

                if let target = app.noteTarget {
                    NoteEditorPanel(engine: engine, target: target) {
                        app.noteTarget = nil
                    }
                    .id(target.id)
                }

                BeatGridPanel(engine: engine)

                LoopChip(engine: engine)

                if engine.bars.isEmpty {
                    placeholder("No bar lines yet. Open the Beat grid above and detect the beats.", song: nil)
                } else if engine.hits.isEmpty {
                    placeholder("This song has not been transcribed yet.", song: song)
                } else if showsNotation {
                    if BravuraFont.shared.isAvailable {
                        NotationListView(engine: engine, follow: follow)
                    } else {
                        placeholder("The notation font (Resources/Bravura.otf) is not in the app. Run ./build.sh regen and rebuild.", song: nil)
                    }
                } else {
                    barList
                }
            }
            .padding(.horizontal)
            .animation(.default, value: app.noteTarget)
        } else {
            emptyState
        }
    }

    // MARK: Header

    private func header(_ song: Song) -> some View {
        HStack {
            Text(song.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.chrome)
                .lineLimit(1)
            Spacer()
            Picker("View", selection: $showsNotation) {
                Text("Grid").tag(false)
                Text("Notation").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(width: 150)
            Toggle("Follow", isOn: $follow)
                .toggleStyle(.button)
                .tint(Theme.bronze)
                .controlSize(.small)
        }
    }

    // MARK: Bars

    private var barList: some View {
        ScrollViewReader { proxy in
            TrackedScroll(driver: scroller) {
                LazyVStack(spacing: 6) {
                    // two bars per row (v21): the first carries the lane legend, the second a narrow gutter.
                    // The ROW carries the id Follow scrolls to: it must be a direct LazyVStack child - an id
                    // nested inside the row was not resolved by proxy.scrollTo (the v21 follow regression).
                    ForEach(0..<pairCount, id: \.self) { row in
                        HStack(spacing: 6) {
                            barSlot(row * 2, laneLabels: true)
                            barSlot(row * 2 + 1, laneLabels: false)
                        }
                        .id(row)
                    }
                }
                .padding(.bottom, 12)
                .coordinateSpace(name: "gridContent")
                .onPreferenceChange(BarFramesKey.self) { frameStore.frames = $0 }
                // press and hold a bar, then drag over the bars: that is the section repeat (whole bars); the list autoscrolls
                .loopSelection(space: "gridContent",
                               barAt: { point in
                                   // paired bars share a row: require the point inside the frame in BOTH axes
                                   // (dx stays under half the 6 pt column gap so neighbours cannot both match)
                                   frameStore.frames.first { $0.value.insetBy(dx: 2, dy: 3).contains(point) }?.key
                               },
                               barCount: engine.bars.count,
                               scroller: scroller,
                               draft: $draftLoop,
                               onCommit: { engine.setLoop(from: $0.lowerBound, to: $0.upperBound) })
            }
            .overlay(alignment: .trailing) {
                ScrollHandle(driver: scroller)
                    .frame(width: 24)
            }
            .onChange(of: engine.currentBarIndex) { _, newIndex in
                if follow && newIndex >= 0 && draftLoop == nil {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        // row granularity, like the notation list: bar i lives in row i / 2
                        proxy.scrollTo(max(newIndex, 0) / 2, anchor: .top)
                    }
                }
            }
        }
    }

    /// One slot of a paired row: the Study row itself (the first of a pair carries the lane legend), or a dim
    /// placeholder when the song ends mid-row. Follow scrolls to the ROW (its `.id` above), not to these slots;
    /// the frame preference feeds the loop-drag hit-test.
    @ViewBuilder
    private func barSlot(_ index: Int, laneLabels: Bool) -> some View {
        if index < engine.bars.count {
            StudyBarRow(engine: engine, index: index, shade: loopShade(index), laneLabels: laneLabels)
                .frame(maxWidth: .infinity)
                .background(GeometryReader { geo in
                    Color.clear.preference(key: BarFramesKey.self,
                                           value: [index: geo.frame(in: .named("gridContent"))])
                })
        } else {
            RoundedRectangle(cornerRadius: 8)
                .fill(Theme.surface.opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Theme.separator.opacity(0.6), lineWidth: 0.5)
                )
                .frame(maxWidth: .infinity)
                .frame(height: studyRowPlaceholderHeight)
        }
    }

    /// Two bars per row (v21).
    private var pairCount: Int {
        (engine.bars.count + 1) / 2
    }

    private func loopShade(_ index: Int) -> LoopShade {
        if let draft = draftLoop, draft.contains(index) { return .draft }
        return engine.isInLoop(bar: index) ? .saved(enabled: engine.loopEnabled) : .none
    }

    private func placeholder(_ text: String, song: Song?) -> some View {
        VStack(spacing: 10) {
            Text(text)
                .font(.callout)
                .foregroundStyle(Theme.chrome)
                .multilineTextAlignment(.center)
            if let song = song {
                if app.transcribingSongID == song.id {
                    ProgressView(value: app.transcriptionProgress)
                        .frame(maxWidth: 160)
                } else {
                    Button("Transcribe drums now") { app.transcribe(song: song) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                if let message = app.transcriptionMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(Theme.chrome)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "square.grid.3x3")
                .font(.system(size: 44))
                .foregroundStyle(Theme.chrome)
            Text("No song loaded")
                .font(.headline)
            Text("Open a song from Favourites to study its drum notation.")
                .font(.subheadline)
                .foregroundStyle(Theme.chrome)
            Button("Go to Favourites") { app.tab = .favourites }
                .buttonStyle(.borderedProminent)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// One bar: header (bar number, flag + note; tap to add or edit a note) and the drum grid (tap to jump there).
struct StudyBarRow: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var engine: PlayerEngine
    let index: Int
    var shade: LoopShade = .none
    var laneLabels: Bool = true

    private var shadeColor: Color {
        switch shade {
        case .none: return .clear
        case .saved(let enabled): return Color.green.opacity(enabled ? 0.16 : 0.06)
        case .draft: return Color.green.opacity(0.30)
        }
    }

    var body: some View {
        let isCurrent = engine.currentBarIndex == index
        let notes = engine.notesInBar(index)
        let noteColor = engine.noteColor(inBar: index)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("\(engine.barNumber(forIndex: index))")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(noteColor ?? Theme.chrome)
                if !notes.isEmpty {
                    Image(systemName: "flag.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(noteColor ?? Theme.brass)
                    Text(notes.map { $0.text }.joined(separator: " / "))
                        .font(.caption2)
                        .lineLimit(1)
                }
                Spacer()
                Text(timeString(engine.barStart(index) ?? 0))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Theme.chrome.opacity(0.7))
                Image(systemName: notes.isEmpty ? "plus.circle" : "pencil.circle")
                    .font(.system(size: 15))                       // 25 % bigger than the caption size it had
                    .foregroundStyle(noteColor ?? Theme.chrome)
                    .padding(.leading, 2)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                app.noteTarget = NoteTarget(barIndex: index, noteID: notes.first?.id)
            }

            StudyGrid(hits: engine.hitsInBar(index),
                      beatTimes: engine.beatTimesInBar(index),
                      ternary: engine.song?.isTernary ?? false,
                      accentSlot: engine.accentSlot(inBar: index),
                      laneLabels: laneLabels,
                      playhead: isCurrent ? engine.position : nil,
                      onTap: { engine.seekToBar(index) })
                .frame(height: 78)
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isCurrent ? Theme.bronze.opacity(0.14) : Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isCurrent ? Theme.bronze : (noteColor ?? Theme.separator.opacity(0.6)),
                        lineWidth: isCurrent || noteColor != nil ? 2 : 0.5)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .fill(shadeColor)
                .allowsHitTesting(false)
        )
    }
}

/// The drum grid of one bar: 5 lanes (cymbals on top, kick at the bottom), beat and subdivision lines,
/// hits placed by their real timing relative to the bar's beats.
struct StudyGrid: View {
    let hits: [DrumHit]
    let beatTimes: [Double]        // beats in the bar + the bar's end
    let ternary: Bool
    var accentSlot: Int? = nil     // slot of the metronome's high beep; nil = on the downbeat
    var laneLabels: Bool = true    // false = no Cy/HH/TT/SD/BD column (bars side by side share one legend)
    let playhead: Double?
    var onTap: (() -> Void)? = nil

    private var gutter: CGFloat { laneLabels ? 22 : 5 }
    private let topPad: CGFloat = 9          // room for the beat-1 dot above the lanes

    var body: some View {
        Canvas { ctx, size in
            let beatCount = max(beatTimes.count - 1, 1)
            let gridW = size.width - gutter
            let laneH = (size.height - topPad) / 5

            func x(forTime t: Double) -> CGFloat {
                guard beatTimes.count >= 2 else { return gutter }
                var j = 0
                while j + 2 < beatTimes.count && beatTimes[j + 1] <= t { j += 1 }
                let span = max(beatTimes[j + 1] - beatTimes[j], 1e-6)
                let pos = (Double(j) + (t - beatTimes[j]) / span) / Double(beatCount)
                return gutter + CGFloat(min(max(pos, 0), 1)) * gridW
            }

            // lane labels + separators (row 0 = cymbals ... row 4 = kick)
            for row in 0..<5 {
                let cls = 4 - row
                let y = topPad + CGFloat(row) * laneH
                if laneLabels {
                    ctx.draw(Text(DrumClass.shortNames[cls]).font(.system(size: 8, weight: .semibold)).foregroundColor(Theme.chrome),
                             at: CGPoint(x: gutter / 2, y: y + laneH / 2), anchor: .center)
                }
                var line = Path()
                line.move(to: CGPoint(x: gutter, y: y + laneH))
                line.addLine(to: CGPoint(x: size.width, y: y + laneH))
                ctx.stroke(line, with: .color(Theme.chrome.opacity(0.15)), lineWidth: 0.5)
            }

            // beat lines (strong) and subdivisions (light)
            let subs = ternary ? 3 : 4
            for j in 0..<beatCount {
                let bx = gutter + gridW * CGFloat(j) / CGFloat(beatCount)
                var strong = Path()
                strong.move(to: CGPoint(x: bx, y: topPad))
                strong.addLine(to: CGPoint(x: bx, y: size.height))
                ctx.stroke(strong, with: .color(Theme.chrome.opacity(j == 0 ? 0.65 : 0.38)), lineWidth: j == 0 ? 1.5 : 1)
                for s in 1..<subs {
                    let sx = gutter + gridW * (CGFloat(j) + CGFloat(s) / CGFloat(subs)) / CGFloat(beatCount)
                    var light = Path()
                    light.move(to: CGPoint(x: sx, y: topPad))
                    light.addLine(to: CGPoint(x: sx, y: size.height))
                    ctx.stroke(light, with: .color(Theme.chrome.opacity(0.12)), lineWidth: 0.5)
                }
            }

            // hits
            for h in hits {
                let row = 4 - min(max(h.cls, 0), 4)
                let hx = x(forTime: h.time)
                let rect = CGRect(x: hx - 2.5, y: topPad + CGFloat(row) * laneH + laneH * 0.15, width: 5, height: laneH * 0.7)
                ctx.fill(Path(roundedRect: rect, cornerRadius: 1.5),
                         with: .color(Theme.drumColor(h.cls).opacity(0.5 + 0.5 * min(max(h.strength, 0), 1))))
            }

            // yellow dot above the bar's first beat (like the Player's beat-1 dot), so grid moves are visible
            let dot = CGRect(x: gutter - 3.5, y: 0.5, width: 7, height: 7)
            ctx.fill(Path(ellipseIn: dot), with: .color(Color.yellow))

            // bronze dot above the beat the metronome's high beep falls on, when it is not the downbeat
            if let slot = accentSlot, slot >= 0, slot < beatCount {
                let ax = gutter + gridW * CGFloat(slot) / CGFloat(beatCount)
                let ad = CGRect(x: ax - 3, y: 0.5, width: 6, height: 6)
                ctx.fill(Path(ellipseIn: ad), with: .color(Theme.bronze))
            }

            // playhead
            if let p = playhead, beatTimes.count >= 2, p >= beatTimes[0], p <= beatTimes[beatTimes.count - 1] {
                let px = x(forTime: p)
                var path = Path()
                path.move(to: CGPoint(x: px, y: topPad))
                path.addLine(to: CGPoint(x: px, y: size.height))
                ctx.stroke(path, with: .color(Theme.cream), lineWidth: 2)
            }
        }
        .overlay {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { onTap?() }
        }
    }
}

/// The frames of the bar rows (not observed: it changes on every scroll frame and must not redraw the page).
final class BarFrameStore {
    var frames: [Int: CGRect] = [:]
}
