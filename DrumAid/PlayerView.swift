import SwiftUI

/// Page 2: the player. The whole-song timeline on top, then a card with the beat dots and the current + next bar
/// (Study Grid rows, or the same two bars as one line of notation - a picker switches), then the stem mixer.
/// Playback controls, tempo and metronome live in the dock below.
struct PlayerView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var engine: PlayerEngine

    @State private var scrubbing = false
    @State private var scrubValue = 0.0
    @AppStorage("playerShowsNotation") private var showsNotation = false

    var body: some View {
        if let song = engine.song {
            ScrollView {
                VStack(spacing: 16) {
                    header(song)
                    timelineCard
                    practiceCard(song)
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

    // MARK: Whole-song timeline (top)

    private var timelineCard: some View {
        TimelineBar(engine: engine, scrubbing: $scrubbing, scrubValue: $scrubValue)
            .themedCard()
    }

    // MARK: The two bars you are in (middle)

    private func practiceCard(_ song: Song) -> some View {
        VStack(spacing: 10) {
            HStack(alignment: .center) {
                Picker("View", selection: $showsNotation) {
                    Text("Grid").tag(false)
                    Text("Notation").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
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

            barsArea
        }
        .themedCard()
        .animation(.default, value: app.noteTarget)
    }

    /// Grid: the current and next bar as full Study rows. Notation: the same two bars as one line (picker above).
    @ViewBuilder
    private var barsArea: some View {
        if engine.bars.isEmpty {
            Text("No bar lines yet. Detect the beats in Study > Beat grid.")
                .font(.caption)
                .foregroundStyle(Theme.chrome)
        } else if showsNotation {
            if BravuraFont.shared.isAvailable {
                NotationPairView(engine: engine,
                                 barsInView: barsShown,
                                 onSeek: { engine.seekToBar($0) },
                                 onNote: { index in
                                     app.noteTarget = NoteTarget(barIndex: index, noteID: engine.notesInBar(index).first?.id)
                                 })
            } else {
                Text("The notation font (Resources/Bravura.otf) is not in the app. Run ./build.sh regen and rebuild.")
                    .font(.caption)
                    .foregroundStyle(Theme.chrome)
                    .multilineTextAlignment(.center)
            }
        } else {
            miniBars
        }
    }

    /// The current bar and the next ones as full Study rows - the same looks, taps and notes as the Study page.
    /// Always three (user decision, v21); only the first carries the lane legend. During the count-in these are
    /// the first bars; past the end of the song the empty slots are placeholders with a FIXED height (a flexible
    /// frame would collapse under the page ScrollView's indefinite proposal - see the v19 notation bug).
    private var miniBars: some View {
        let base = max(engine.currentBarIndex, 0)
        return HStack(spacing: 6) {
            ForEach(0..<barsShown, id: \.self) { slot in
                let index = base + slot
                if index < engine.bars.count {
                    StudyBarRow(engine: engine, index: index, shade: loopShade(index), laneLabels: slot == 0)
                        .frame(maxWidth: .infinity)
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
        }
    }

    /// The player always shows exactly three bars (v21; was the measured 2-or-3 of v20).
    private var barsShown: Int { 3 }

    private func loopShade(_ index: Int) -> LoopShade {
        engine.isInLoop(bar: index) ? .saved(enabled: engine.loopEnabled) : .none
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
