import SwiftUI

/// One row of small buttons with a title. Deliberately a plain (non-generic) view.
struct GridAction: Identifiable {
    let id: String
    let title: String
    let action: () -> Void
}

struct GridRow: View {
    let title: String
    let actions: [GridAction]

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption)
                .frame(width: 74, alignment: .leading)
            ForEach(actions) { item in
                Button(item.title) { item.action() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
    }
}

/// -10 / -1 / +1 / +10 ms nudge buttons with the current value.
struct NudgeRow: View {
    let title: String
    let value: String
    let onNudge: (Double) -> Void
    let onReset: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .frame(width: 50, alignment: .leading)
            ForEach([-10.0, -1.0, 1.0, 10.0], id: \.self) { ms in
                Button(ms > 0 ? "+\(Int(ms))" : "\(Int(ms))") { onNudge(ms) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            if let reset = onReset {
                Button("0") { reset() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            Spacer(minLength: 4)
            Text(value)
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.chrome)
        }
    }
}

/// A titled row of small buttons, title above the buttons.
struct TimingRow: View {
    let title: String
    let actions: [GridAction]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
            HStack(spacing: 8) {
                ForEach(actions) { item in
                    Button(item.title) { item.action() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// Millisecond correction slider with a whole-beat step button on each side: [-beat] ----o---- [+beat].
/// The slider covers `-range...range` ms (one beat of the song); the value can be beyond it (after beat steps).
struct TimingSlider: View {
    let title: String
    let value: Double                 // ms, as currently applied
    let range: Double                 // ms
    var valueText: String? = nil      // shown instead of the plain ms value (e.g. "+2 beat  -12 ms")
    var beatButtonsEnabled = true
    let onBeat: (Int) -> Void
    let onChange: (Double) -> Void    // live while dragging
    let onCommit: () -> Void          // finger lifted
    let onReset: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(valueText ?? String(format: "%+.0f ms", value))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.chrome)
                Button("0") { onReset() }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
            HStack(spacing: 6) {
                Button("-beat") { onBeat(-1) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!beatButtonsEnabled)
                Slider(value: Binding(get: { min(max(value, -range), range) },
                                      set: { onChange($0) }),
                       in: -range...range,
                       step: 1,
                       onEditingChanged: { editing in
                           if !editing { onCommit() }
                       })
                    .tint(Theme.bronze)
                Button("+beat") { onBeat(1) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!beatButtonsEnabled)
            }
        }
    }
}

/// Alignment tools for the Study page. Two independent things:
/// * Metronome timing: the ms slider shifts the whole beat grid (bar lines + click) in time; -beat/+beat move only the
///   high beep (the accent) to another beat - the bar lines, bar numbers and the transcription stay where they are.
///   Which beat is "1" (the bar lines themselves) is set with the Downbeat buttons below.
/// * Transcription timing: the drum hits, in steps of 3 ms or a whole beat. This never moves the beat grid.
struct BeatGridPanel: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var engine: PlayerEngine

    @State private var expanded = false
    @State private var taps: [Date] = []

    private var summary: String {
        String(format: "grid %+d  ·  hits %+d ms",
               Int(engine.metronomeOffsetMs.rounded()),
               Int((engine.totalHitOffset * 1000).rounded()))
    }

    private var hitValueText: String {
        let n = engine.songHitBeatShift
        let fine = String(format: "%+.0f ms", engine.songHitOffsetMs)
        return n == 0 ? fine : String(format: "%+ld beat  ", n) + fine
    }

    private var metronomeValueText: String {
        let n = engine.metronomeAccentShift
        let ms = String(format: "%+.0f ms", engine.metronomeOffsetMs)
        return n == 0 ? ms : String(format: "%+ld beat  ", n) + ms
    }

    /// Slider range: one beat of this song (500 ms at 120 BPM).
    private var beatRangeMs: Double {
        let bpm = BeatTools.bpm(engine.currentBeats)
        guard bpm > 0 else { return 500 }
        return min(max(60_000.0 / bpm, 200), 1_500)
    }

    var body: some View {
        if let song = engine.song {
            DisclosureGroup(isExpanded: $expanded) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        TimingSlider(title: "Metronome timing",
                                     value: engine.metronomeOffsetMs,
                                     range: beatRangeMs,
                                     valueText: metronomeValueText,
                                     onBeat: { engine.shiftMetronomeAccent(by: $0) },
                                     onChange: { engine.setMetronomeOffsetMs($0, persist: false) },
                                     onCommit: { engine.commitTimingEdit() },
                                     onReset: { engine.resetMetronomeTiming() })
                        TimingSlider(title: "Transcription timing",
                                     value: engine.songHitOffsetMs,
                                     range: beatRangeMs,
                                     valueText: hitValueText,
                                     onBeat: { engine.shiftHitsByBeat($0) },
                                     onChange: { engine.setSongHitOffset($0, persist: false) },
                                     onCommit: { engine.commitTimingEdit() },
                                     onReset: { engine.resetSongHitTiming() })
                        gridControls(song)
                    }
                }
                .frame(maxHeight: 300)
                .padding(.top, 6)
            } label: {
                HStack {
                    Label("Align", systemImage: "metronome")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(summary)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.chrome)
                }
            }
            .tint(Theme.bronze)
            .themedCard()
        }
    }

    // MARK: Grid controls (compact, no explanations)

    @ViewBuilder
    private func gridControls(_ song: Song) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if engine.usesDetectedBeats {
                Stepper(value: Binding(get: { song.beatsPerBar }, set: { engine.setBeatsPerBar($0) }), in: 1...12) {
                    Text("Beats per bar: \(song.beatsPerBar)  (\(song.meterLabel))")
                        .font(.caption)
                }
                GridRow(title: "Downbeat", actions: [
                    GridAction(id: "beat1", title: "Beat 1 = here") { engine.setDownbeatHere() },
                    GridAction(id: "bar1", title: "Bar 1 = here") { engine.setBarNumberHere() }
                ])
            } else {
                Button {
                    app.analyzeBeats(for: song)
                } label: {
                    Label("Detect beats automatically", systemImage: "waveform.badge.magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Stepper(value: Binding(get: { song.bpm }, set: { engine.updateTempo(bpm: ($0 * 10).rounded() / 10) }),
                        in: 30...300, step: 0.5) {
                    Text(String(format: "Tempo: %.1f BPM", song.bpm))
                        .font(.caption.monospacedDigit())
                }
                Stepper(value: Binding(get: { song.beatsPerBar }, set: { engine.updateTempo(beatsPerBar: $0) }), in: 1...12) {
                    Text("Beats per bar: \(song.beatsPerBar)")
                        .font(.caption)
                }
                GridRow(title: "Align", actions: [
                    GridAction(id: "tap", title: "Tap tempo") { tapTempo() },
                    GridAction(id: "here", title: "Beat 1 = here") { engine.updateTempo(offset: engine.currentPosition()) }
                ])
            }

            if app.analyzingSongID == song.id {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Analyzing beats...")
                        .font(.caption)
                }
            } else if let message = app.analysisMessage {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(Theme.chrome)
            }
        }
    }

    private func tapTempo() {
        let now = Date()
        if let last = taps.last, now.timeIntervalSince(last) > 2.0 { taps = [] }
        taps.append(now)
        if taps.count > 8 { taps.removeFirst() }
        if taps.count >= 3 {
            let intervals = zip(taps.dropFirst(), taps).map { $0.timeIntervalSince($1) }
            let average = intervals.reduce(0, +) / Double(intervals.count)
            if average > 0 { engine.updateTempo(bpm: min(300, max(30, 60.0 / average))) }
        }
    }
}
