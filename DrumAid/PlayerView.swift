import SwiftUI

/// Page 2: the player. One combined block (bar counter, beat dots, the next four bars you can drag, and the timeline
/// with note flags) plus the stem mixer. Playback controls, tempo and metronome live in the dock below.
struct PlayerView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var engine: PlayerEngine

    @State private var scrubbing = false
    @State private var scrubValue = 0.0

    var body: some View {
        if let song = engine.song {
            ScrollView {
                VStack(spacing: 16) {
                    header(song)
                    playbackCard(song)
                    mixerSection
                }
                .padding()
            }
        } else {
            emptyState
        }
    }

    // MARK: Header

    private func header(_ song: Song) -> some View {
        VStack(spacing: 4) {
            Text(song.title)
                .font(.title3.bold())
                .multilineTextAlignment(.center)
                .lineLimit(2)
            Text(song.detectedBeats == nil
                 ? "Manual grid  ·  \(Int(song.bpm.rounded())) BPM"
                 : "\(song.meterLabel)  ·  \(Int(song.bpm.rounded())) BPM")
                .font(.footnote)
                .foregroundStyle(Theme.chrome)
            if let message = engine.errorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Combined playback block

    private func playbackCard(_ song: Song) -> some View {
        VStack(spacing: 10) {
            HStack(alignment: .top) {
                counterButton
                Spacer()
                beatDots(song)
            }

            if let target = app.noteTarget {
                NoteEditorPanel(engine: engine, target: target) {
                    app.noteTarget = nil
                }
                .id(target.id)
                .transition(.opacity)
            }

            if engine.bars.isEmpty {
                Text("No bar lines yet. Detect the beats in Study > Beat grid.")
                    .font(.caption)
                    .foregroundStyle(Theme.chrome)
            } else {
                BarLane(engine: engine) { index in
                    app.noteTarget = NoteTarget(barIndex: index, noteID: engine.notesInBar(index).first?.id)
                }
            }

            TimelineBar(engine: engine, scrubbing: $scrubbing, scrubValue: $scrubValue)
        }
        .themedCard()
        .animation(.default, value: app.noteTarget)
    }

    /// Big bar number (top left). It takes the color of the note in the current bar.
    /// Tapping it (or the plus) toggles the note editor for the current bar.
    private var counterButton: some View {
        let index = engine.currentBarIndex
        let noteColor = index >= 0 ? engine.noteColor(inBar: index) : nil
        return Button {
            if app.noteTarget != nil {
                app.noteTarget = nil
            } else {
                let bar = max(engine.currentBarIndex, 0)
                app.noteTarget = NoteTarget(barIndex: bar, noteID: engine.notesInBar(bar).first?.id)
            }
        } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(index >= 0 ? "BAR" : "COUNT-IN")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.chrome)
                    Text(index >= 0 ? "\(engine.barNumber(forIndex: index))" : "–")
                        .font(.system(size: 46, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(noteColor ?? Theme.cream)
                }
                Image(systemName: app.noteTarget == nil ? "plus.circle.fill" : "xmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(noteColor ?? FlagColor.color(named: UserDefaults.standard.string(forKey: AppSettings.flagColorKey)))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(engine.bars.isEmpty)
    }

    private func beatDots(_ song: Song) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 8) {
                ForEach(0..<max(song.beatsPerBar, 1), id: \.self) { i in
                    Circle()
                        .fill(engine.currentBeatInBar == i
                              ? (i == 0 ? Theme.brass : Theme.bronze)
                              : Theme.surface2)
                        .frame(width: 20, height: 20)
                }
            }
            if !engine.bars.isEmpty {
                Text("of \(engine.barNumber(forIndex: engine.bars.count - 1)) bars")
                    .font(.caption2)
                    .foregroundStyle(Theme.chrome)
            }
        }
    }

    // MARK: Mixer

    private var mixerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Stems", systemImage: "slider.vertical.3")
                .font(.headline)

            HStack(spacing: 8) {
                Button("All") { engine.applyPreset(.all) }
                Button("Drums only") { engine.applyPreset(.drumsOnly) }
                Button("Minus drums") { engine.applyPreset(.minusDrums) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            ForEach(engine.channels) { channel in
                HStack(spacing: 10) {
                    Text(channel.id.capitalized)
                        .frame(width: 62, alignment: .leading)
                        .foregroundStyle(channel.isAvailable ? Theme.cream : Theme.chrome)
                    Slider(
                        value: Binding(get: { channel.level }, set: { engine.setLevel(channel.id, $0) }),
                        in: 0...1
                    )
                    .disabled(!channel.isAvailable)
                    Button("M") { engine.toggleMute(channel.id) }
                        .buttonStyle(.borderedProminent)
                        .tint(channel.muted ? Theme.copper : Theme.surface2)
                        .controlSize(.small)
                        .disabled(!channel.isAvailable)
                    Button("S") { engine.toggleSolo(channel.id) }
                        .buttonStyle(.borderedProminent)
                        .tint(channel.soloed ? Theme.brass : Theme.surface2)
                        .foregroundStyle(channel.soloed ? Color.black.opacity(0.85) : Theme.cream)
                        .controlSize(.small)
                        .disabled(!channel.isAvailable)
                }
                .opacity(channel.muted ? 0.55 : 1)
            }
        }
        .themedCard()
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "play.circle")
                .font(.system(size: 48))
                .foregroundStyle(Theme.chrome)
            Text("No song loaded")
                .font(.headline)
            if let message = engine.errorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            Text("Pick a song from Favourites to start practicing.")
                .font(.subheadline)
                .foregroundStyle(Theme.chrome)
            Button("Go to Favourites") {
                app.tab = .favourites
            }
            .buttonStyle(.borderedProminent)
            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Next four bars (draggable, snapping)

/// The current bar plus the next three, as a thin strip. Drag it left or right to move through the song; on release
/// playback jumps to the bar you landed on, snapped to the first count of a bar, or of a 4 / 8 / 16 bar section.
/// Flagged bars are filled with their note color and show the note text.
struct BarLane: View {
    @ObservedObject var engine: PlayerEngine
    let onSelect: (Int) -> Void

    @AppStorage(AppSettings.laneSnapKey) private var snap = 1
    @State private var dragStartIndex: Int?
    @State private var previewTarget: Int?

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                lane(width: geo.size.width)
            }
            .frame(height: 40)
            snapPicker
        }
    }

    private func lane(width: CGFloat) -> some View {
        let current = engine.currentBarIndex
        let base = previewTarget ?? max(current, 0)
        let cellWidth = max(width / 4, 1)
        return HStack(spacing: 5) {
            ForEach(0..<4, id: \.self) { offset in
                cell(index: base + offset, offset: offset,
                     isCurrent: previewTarget == nil && current >= 0 && offset == 0,
                     isTarget: previewTarget != nil && offset == 0)
            }
        }
        .gesture(
            DragGesture(minimumDistance: 10)
                .onChanged { g in
                    if dragStartIndex == nil { dragStartIndex = max(engine.currentBarIndex, 0) }
                    let moved = Int((-g.translation.width / cellWidth).rounded())
                    previewTarget = BarSnap.target(currentIndex: dragStartIndex ?? 0,
                                                   offsetBars: moved,
                                                   snap: snap,
                                                   barCount: engine.bars.count,
                                                   numberShift: engine.song?.barNumberShift ?? 0)
                }
                .onEnded { _ in
                    if let target = previewTarget { engine.seekToBar(target) }
                    previewTarget = nil
                    dragStartIndex = nil
                }
        )
    }

    private var snapPicker: some View {
        HStack(spacing: 6) {
            Text("Snap")
                .font(.caption2)
                .foregroundStyle(Theme.chrome)
            ForEach([1, 4, 8, 16], id: \.self) { n in
                Button {
                    snap = n
                } label: {
                    Text(n == 1 ? "Bar" : "\(n)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(snap == n ? Color.black.opacity(0.85) : Theme.cream)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(snap == n ? Theme.bronze : Theme.surface2))
                }
                .buttonStyle(.plain)
            }
            Spacer()
            if let target = previewTarget {
                Text("release: bar \(engine.barNumber(forIndex: target))")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.brass)
            } else {
                Text("drag to jump")
                    .font(.caption2)
                    .foregroundStyle(Theme.chrome)
            }
        }
    }

    @ViewBuilder
    private func cell(index: Int, offset: Int, isCurrent: Bool, isTarget: Bool) -> some View {
        if index >= engine.bars.count {
            RoundedRectangle(cornerRadius: 6)
                .fill(Theme.surface2.opacity(0.5))
                .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)
        } else {
            let notes = engine.notesInBar(index)
            let hasNote = !notes.isEmpty
            let noteColor = engine.noteColor(inBar: index) ?? Theme.brass
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    Text("\(engine.barNumber(forIndex: index))")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                    Spacer(minLength: 0)
                    if hasNote {
                        Image(systemName: "flag.fill")
                            .font(.system(size: 10))
                    }
                }
                Text(hasNote ? notes.map { $0.text }.joined(separator: " / ") : " ")
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isCurrent {
                    ProgressView(value: barProgress(index))
                        .progressViewStyle(.linear)
                        .tint(hasNote ? Color.black.opacity(0.7) : Theme.bronze)
                        .scaleEffect(x: 1, y: 0.6, anchor: .center)
                } else {
                    Color.clear.frame(height: 3)
                }
            }
            .foregroundStyle(hasNote ? Color.black.opacity(0.85) : Theme.cream)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(hasNote ? noteColor
                                  : (isCurrent ? Theme.bronze.opacity(0.22) : Theme.surface2))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isCurrent ? Theme.bronze : (isTarget ? Theme.brass : Color.clear), lineWidth: 2)
            )
            .contentShape(Rectangle())
            .onTapGesture { onSelect(index) }
        }
    }

    private func barProgress(_ index: Int) -> Double {
        guard let start = engine.barStart(index) else { return 0 }
        let end = engine.barEnd(index)
        guard end > start else { return 0 }
        return min(max((engine.position - start) / (end - start), 0), 1)
    }
}

// MARK: - Timeline with flags

/// Timeline with the note flags above it at their position in the song (tap a flag to jump). The track is either the
/// plain seek slider or, once the drums are transcribed, a density strip: bar height shows how much is being played,
/// so busy parts stand out from the verse backbeat. Drag on either to scrub.
struct TimelineBar: View {
    @ObservedObject var engine: PlayerEngine
    @Binding var scrubbing: Bool
    @Binding var scrubValue: Double
    @AppStorage(AppSettings.timelineStyleKey) private var style = "density"

    private let sliderInset: CGFloat = 14     // the slider thumb travels this far in from each edge

    private var useDensity: Bool {
        style == "density" && !engine.density.isEmpty
    }

    var body: some View {
        let shown = scrubbing ? scrubValue : engine.position
        VStack(spacing: 0) {
            if !engine.notes.isEmpty {
                GeometryReader { geo in
                    ZStack(alignment: .topLeading) {
                        ForEach(engine.notes) { note in
                            let fraction = engine.duration > 0 ? min(max(note.time / engine.duration, 0), 1) : 0
                            let x = sliderInset + (geo.size.width - 2 * sliderInset) * CGFloat(fraction)
                            Button {
                                engine.seekToNote(note)
                            } label: {
                                Image(systemName: "flag.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(FlagColor.color(named: note.colorName))
                                    .frame(width: 30, height: 26)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .position(x: x + 6, y: 13)
                        }
                    }
                }
                .frame(height: 26)
            }

            if useDensity {
                DensityScrubber(engine: engine, inset: sliderInset, scrubbing: $scrubbing, scrubValue: $scrubValue)
            } else {
                Slider(
                    value: Binding(
                        get: { scrubbing ? scrubValue : engine.position },
                        set: { scrubValue = $0; engine.scrub(to: $0) }
                    ),
                    in: 0...max(engine.duration, 0.1),
                    onEditingChanged: { editing in
                        if editing {
                            scrubValue = engine.position
                            scrubbing = true
                            engine.beginScrub()
                        } else {
                            engine.endScrub(commit: scrubValue)
                            scrubbing = false
                        }
                    }
                )
                .tint(Theme.bronze)
            }

            HStack {
                Text(timeString(shown))
                Spacer()
                Text("-" + timeString(engine.duration - shown))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(Theme.chrome)
        }
    }
}

/// Playing-density strip that doubles as the scrub bar.
struct DensityScrubber: View {
    @ObservedObject var engine: PlayerEngine
    let inset: CGFloat
    @Binding var scrubbing: Bool
    @Binding var scrubValue: Double

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width - 2 * inset, 1)
            let position = scrubbing ? scrubValue : engine.position
            let fraction = engine.duration > 0 ? min(max(position / engine.duration, 0), 1) : 0
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    let d = engine.density
                    guard !d.isEmpty else { return }
                    let barW = width / CGFloat(d.count)
                    for i in 0..<d.count {
                        let h = CGFloat(min(d[i], 1.0)) * (size.height - 6) + 3
                        let played = Double(i) / Double(d.count) < fraction
                        let rect = CGRect(x: inset + CGFloat(i) * barW, y: size.height - h,
                                          width: max(barW - 0.5, 0.5), height: h)
                        ctx.fill(Path(rect), with: .color(played ? Theme.bronze : Theme.chrome.opacity(0.35)))
                    }
                }
                Rectangle()
                    .fill(Theme.cream)
                    .frame(width: 2)
                    .offset(x: inset + width * CGFloat(fraction) - 1)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        if !scrubbing { engine.beginScrub() }
                        scrubbing = true
                        let f = min(max((g.location.x - inset) / width, 0), 1)
                        scrubValue = Double(f) * engine.duration
                        engine.scrub(to: scrubValue)
                    }
                    .onEnded { g in
                        let f = min(max((g.location.x - inset) / width, 0), 1)
                        engine.endScrub(commit: Double(f) * engine.duration)
                        scrubbing = false
                    }
            )
        }
        .frame(height: 46)
    }
}
