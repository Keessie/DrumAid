import SwiftUI

/// Shows the dock under the Player and Study pages while a song is loaded.
struct DockHost: View {
    @ObservedObject var engine: PlayerEngine
    let tab: AppTab

    var body: some View {
        if (tab == .player || tab == .study) && engine.song != nil {
            DockView(engine: engine)
        }
    }
}

/// The playback controls docked at the bottom: what you use while drumming.
///   restart, rewind, play/pause, fast-forward | BPM (tap: metronome and tempo -/+) | quick note | repeat (section loop)
struct DockView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var engine: PlayerEngine
    @AppStorage(AppSettings.flagColorKey) private var flagColorName = FlagColor.yellow.rawValue
    @State private var panel: Panel?

    enum Panel { case tempo, notes }

    private var flagColor: Color { FlagColor.color(named: flagColorName) }

    var body: some View {
        VStack(spacing: 8) {
            if let panel = panel {
                Group {
                    switch panel {
                    case .tempo: tempoPanel
                    case .notes: notesPanel
                    }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            controls
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(Theme.tabBar.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.separator).frame(height: 0.5)
        }
        .animation(.easeInOut(duration: 0.2), value: panel)
    }

    // MARK: Buttons

    private var controls: some View {
        HStack(spacing: 6) {
            iconButton("backward.end.fill") { engine.seek(to: 0) }
            holdButton("backward.fill", tap: -10, scan: -2.5)

            Button {
                engine.togglePlay()
            } label: {
                Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Color.black.opacity(0.85))
                    .frame(width: 54, height: 44)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bronze))
            }
            .buttonStyle(.plain)

            holdButton("forward.fill", tap: 10, scan: 2.5)
            bpmChip
            flagButton
            repeatButton
        }
        .frame(maxWidth: .infinity)
    }

    private func iconButton(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            dockIcon(name)
        }
        .buttonStyle(.plain)
    }

    private func dockIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Theme.cream)
            .frame(width: 36, height: 42)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface2))
    }

    /// Tap = skip 10 s, hold = scan.
    private func holdButton(_ name: String, tap: Double, scan: Double) -> some View {
        dockIcon(name)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in engine.seekPressBegan(scanStep: scan) }
                    .onEnded { _ in engine.seekPressEnded(tapStep: tap) }
            )
    }

    private var bpmText: String {
        if let s = engine.song, s.bpm >= 20 { return "\(Int((s.bpm * engine.rate).rounded()))" }
        return "\(Int((engine.rate * 100).rounded()))%"
    }

    private var bpmChip: some View {
        Button {
            panel = panel == .tempo ? nil : .tempo
        } label: {
            VStack(spacing: 0) {
                Text(bpmText)
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(engine.metronomeOn ? "BPM ♪" : "BPM")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(engine.metronomeOn ? Theme.bronze : Theme.chrome)
            }
            .foregroundStyle(Theme.cream)
            .frame(width: 54, height: 42)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface2))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(panel == .tempo || engine.metronomeOn ? Theme.bronze : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }

    private var flagButton: some View {
        Button {
            panel = panel == .notes ? nil : .notes
        } label: {
            Image(systemName: "flag.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(flagColor)
                .frame(width: 36, height: 42)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface2))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(panel == .notes ? flagColor : Color.clear, lineWidth: 1.5)
                )
        }
        .buttonStyle(.plain)
    }

    /// Section repeat: tap = loop on / off (the region is chosen in Study: press and hold a bar, drag over the bars). Long-press = clear.
    private var repeatButton: some View {
        Button {
            engine.toggleLoop()
        } label: {
            Image(systemName: "repeat")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(engine.loopEnabled ? Color.green : Theme.chrome)
                .frame(width: 36, height: 42)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface2))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(engine.loopEnabled ? Color.green : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .disabled(engine.loop == nil)
        .opacity(engine.loop == nil ? 0.35 : 1)
        .contextMenu {
            Button("Clear loop", role: .destructive) { engine.clearLoop() }
        }
    }

    // MARK: Panels

    private var tempoPanel: some View {
        VStack(spacing: 10) {
            HStack(spacing: 22) {
                RepeatButton(systemName: "minus.circle.fill") { engine.stepBPM(-1) }
                Button {
                    engine.setRate(1.0)
                } label: {
                    VStack(spacing: 0) {
                        Text(bpmText)
                            .font(.system(size: 36, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text("\(Int((engine.rate * 100).rounded()))%  ·  tap for 100%")
                            .font(.caption2)
                            .foregroundStyle(Theme.chrome)
                    }
                    .frame(minWidth: 120)
                }
                .buttonStyle(.plain)
                RepeatButton(systemName: "plus.circle.fill") { engine.stepBPM(1) }
            }
            .frame(maxWidth: .infinity)

            if engine.usesDetectedBeats {
                HStack(spacing: 10) {
                    Text("Beat grid tempo")
                        .font(.caption)
                        .foregroundStyle(Theme.chrome)
                    Button("x2") { engine.doubleTempo() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("/2") { engine.halveTempo() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Spacer(minLength: 0)
                }
            }

            Toggle(isOn: Binding(get: { engine.metronomeOn }, set: { engine.setMetronome($0) })) {
                Label("Metronome click", systemImage: "metronome")
            }
            .tint(Theme.bronze)
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private var notesPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if engine.bars.isEmpty {
                Text("Detect the beats first (Study > Beat grid) to place notes on bars.")
                    .font(.caption)
                    .foregroundStyle(Theme.chrome)
            } else {
                Text("Flag bar \(engine.currentBarIndex >= 0 ? "\(engine.barNumber(forIndex: engine.currentBarIndex))" : "1")")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.chrome)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(NotePreset.all) { preset in
                            Button {
                                engine.addQuickNote(preset)
                                panel = nil
                            } label: {
                                Text(preset.text)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.black.opacity(0.85))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(Capsule().fill(preset.color.color))
                            }
                            .buttonStyle(.plain)
                        }
                        Button {
                            let index = max(engine.currentBarIndex, 0)
                            app.noteTarget = NoteTarget(barIndex: index, noteID: engine.notesInBar(index).first?.id)
                            panel = nil
                        } label: {
                            Text("Custom...")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Capsule().stroke(Theme.chrome, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Press-and-hold -/+ button

/// Repeats its action while held (first press acts immediately, repeats after 0.4 s).
final class HoldRepeater: ObservableObject {
    private var timer: Timer?
    private var active = false

    func begin(_ action: @escaping () -> Void) {
        guard !active else { return }
        active = true
        action()
        let t = Timer(fire: Date().addingTimeInterval(0.4), interval: 0.09, repeats: true) { _ in
            action()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func end() {
        timer?.invalidate()
        timer = nil
        active = false
    }

    deinit {
        timer?.invalidate()
    }
}

struct RepeatButton: View {
    let systemName: String
    let action: () -> Void
    @StateObject private var repeater = HoldRepeater()

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 34))
            .foregroundStyle(Theme.bronze)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in repeater.begin(action) }
                    .onEnded { _ in repeater.end() }
            )
    }
}
