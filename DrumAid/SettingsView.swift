import SwiftUI

/// Page 4: processing options, metronome calibration, flags, transcription, storage and the processing log.
struct SettingsView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var store: SongStore
    @ObservedObject var processing: ProcessingQueue

    @AppStorage(AppSettings.outputFormatKey) private var outputFormat = OutputFormat.aac.rawValue
    @AppStorage(AppSettings.experimentalComputeKey) private var experimentalCompute = false
    @AppStorage(AppSettings.computeChoiceKey) private var computeChoice = ComputeChoice.cpuOnly.rawValue
    @AppStorage(AppSettings.metronomeVolumeKey) private var metronomeVolume = 0.7
    @AppStorage(AppSettings.clickOffsetMsKey) private var clickOffsetMs = 0.0
    @AppStorage(AppSettings.defaultBeatsPerBarKey) private var defaultBeatsPerBar = 4
    @AppStorage(AppSettings.flagColorKey) private var flagColorName = FlagColor.yellow.rawValue
    @AppStorage(AppSettings.jumpRunUpBarsKey) private var jumpRunUpBars = 0
    @AppStorage(AppSettings.autoTranscribeKey) private var autoTranscribe = true
    @AppStorage(AppSettings.timelineStyleKey) private var timelineStyle = "density"
    @AppStorage(AppSettings.hitOffsetMsKey) private var hitOffsetMs = 7.0
    @AppStorage(AppSettings.keepSourceKey) private var keepSource = false
    @AppStorage(AppSettings.displayDelayMsKey) private var displayDelayMs = 0.0

    @State private var storageBytes: Int64 = 0
    @State private var confirmDeleteAll = false
    @State private var confirmResetAlignment = false

    var body: some View {
        NavigationStack {
            Form {
                processingSection
                transcriptionSection
                metronomeSection
                alignmentSection
                flagsSection
                librarySection
                aboutSection
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
            .onAppear { refreshStorage() }
            .onChange(of: store.songs.count) { _, _ in refreshStorage() }
            .confirmationDialog("Reset all alignment?",
                                isPresented: $confirmResetAlignment,
                                titleVisibility: .visible) {
                Button("Reset all alignment", role: .destructive) { app.resetAllAlignment() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Click timing goes to 0 ms, transcription timing to its default, and every song loses its own nudge and bar-number shift. Beat grids are detected again from the drum stems, which also undoes manual beat edits. Notes and flags stay.")
            }
            .confirmationDialog("Delete all songs and their stems?",
                                isPresented: $confirmDeleteAll,
                                titleVisibility: .visible) {
                Button("Delete all", role: .destructive) {
                    app.deleteAllSongs()
                    refreshStorage()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    // MARK: Sections

    private var processingSection: some View {
        Section {
            Picker("Stem file format", selection: $outputFormat) {
                Text("AAC (small)").tag(OutputFormat.aac.rawValue)
                Text("WAV (lossless, large)").tag(OutputFormat.wav.rawValue)
            }
            Toggle("Experimental compute modes", isOn: $experimentalCompute)
                .onChange(of: experimentalCompute) { _, enabled in
                    if !enabled { computeChoice = ComputeChoice.cpuOnly.rawValue }
                }
            if experimentalCompute {
                Picker("Compute units", selection: $computeChoice) {
                    ForEach(ComputeChoice.allCases) { choice in
                        Text(choice.rawValue).tag(choice.rawValue)
                    }
                }
                .pickerStyle(.segmented)
            }
            Toggle("Keep source audio after processing", isOn: $keepSource)
            NavigationLink("Processing log") {
                ProcessingLogView(processing: processing)
            }
        } header: {
            Text("Processing")
        } footer: {
            Text(experimentalCompute
                 ? "GPU modes crashed the app on device with the current model. Use at your own risk."
                 : "Processing runs on the CPU (about 3x realtime on a recent iPhone). Applies to songs processed from now on. Keeping the source audio takes extra space but allows re-processing everything later.")
        }
        .listRowBackground(Theme.surface)
    }

    private var transcriptionSection: some View {
        Section {
            Toggle("Transcribe drums after processing", isOn: $autoTranscribe)
            Picker("Timeline style", selection: $timelineStyle) {
                Text("Density").tag("density")
                Text("Plain").tag("plain")
            }
            Stepper(value: $hitOffsetMs, in: -40...40, step: 1) {
                Text("Hit timing offset: \(Int(hitOffsetMs)) ms")
            }
        } header: {
            Text("Drum transcription")
        } footer: {
            Text("The density timeline shows how busy the drumming is. The hit timing offset is the default shift of the transcribed notes for every song (the model places hits about 7 ms early on synthetic drums). Each song can be nudged further in the Study tab.")
        }
        .listRowBackground(Theme.surface)
    }

    private var metronomeSection: some View {
        Section {
            HStack {
                Text("Click volume")
                Slider(value: $metronomeVolume, in: 0...1)
                Text("\(Int(metronomeVolume * 100))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 44, alignment: .trailing)
            }
            VStack(alignment: .leading) {
                HStack {
                    Text("Click timing")
                    Spacer()
                    Text("\(Int(clickOffsetMs)) ms")
                        .font(.body.monospacedDigit())
                }
                Slider(value: $clickOffsetMs, in: -500...500, step: 5)
            }
            Stepper("Default beats per bar: \(defaultBeatsPerBar)", value: $defaultBeatsPerBar, in: 1...12)
        } header: {
            Text("Metronome")
        } footer: {
            Text("If the clicks sound early or late against the drums, shift the click timing. Positive values delay the click. The metronome on/off state and each song's practice speed are remembered automatically.")
        }
        .listRowBackground(Theme.surface)
    }

    private var alignmentSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Playhead delay")
                    Spacer()
                    Text("\(Int(displayDelayMs)) ms")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.chrome)
                }
                Slider(value: $displayDelayMs, in: -300...300, step: 1)
                    .tint(Theme.bronze)
            }
            Toggle("Hear the transcription as ticks", isOn: Binding(get: { app.engine.hitTickOn },
                                                                   set: { app.engine.setHitTicks($0) }))
            NavigationLink("Playback log") {
                PlaybackLogView(engine: app.engine)
            }
            Button("Create sync test song") {
                app.createSyncTestSong()
            }
            Button("Reset all alignment...", role: .destructive) {
                confirmResetAlignment = true
            }
            .disabled(app.resettingAlignment || app.analyzingSongID != nil)
            if app.resettingAlignment {
                HStack {
                    ProgressView()
                    Text("Detecting beats again...").font(.caption)
                }
            } else if let message = app.analysisMessage, message == "Alignment reset." {
                Text(message).font(.caption).foregroundStyle(Theme.chrome)
            }
        } header: {
            Text("Alignment & timing")
        } footer: {
            Text("Playhead delay only moves the visible playhead and bar highlight against the sound; the metronome and the hit ticks run through the same audio path as the music, so they need no calibration. The playback log lists whether the players started on time and the drift between music and clicks. Copy it from there. The sync test song has exact beats and hits (a thump on every beat, clicks should land on it): use it to judge the audio path alone. Reset puts every timing correction back to its starting point.")
        }
        .listRowBackground(Theme.surface)
    }

    private var flagsSection: some View {
        Section {
            HStack(spacing: 12) {
                Text("Default flag color")
                Spacer()
                ForEach(FlagColor.allCases) { option in
                    Button {
                        flagColorName = option.rawValue
                    } label: {
                        Circle()
                            .fill(option.color)
                            .frame(width: 24, height: 24)
                            .overlay(
                                Circle()
                                    .stroke(Theme.cream, lineWidth: flagColorName == option.rawValue ? 3 : 0)
                                    .padding(-3)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            Stepper("Jump run-up: \(jumpRunUpBars) bar\(jumpRunUpBars == 1 ? "" : "s")", value: $jumpRunUpBars, in: 0...4)
        } header: {
            Text("Flags")
        } footer: {
            Text("New notes start with the default color; each note can have its own color. Jump run-up starts playback a few bars before the flagged bar when you tap a flag.")
        }
        .listRowBackground(Theme.surface)
    }

    private var librarySection: some View {
        Section("Library") {
            LabeledContent("Songs", value: "\(store.songs.count)")
            LabeledContent("Space used", value: ByteCountFormatter.string(fromByteCount: storageBytes, countStyle: .file))
            Button("Delete all songs", role: .destructive) {
                confirmDeleteAll = true
            }
            .disabled(store.songs.isEmpty)
        }
        .listRowBackground(Theme.surface)
    }

    private var aboutSection: some View {
        Section("About") {
            LabeledContent("Version", value: appVersion)
            LabeledContent("Stem model", value: "HTDemucs (Core ML)")
            LabeledContent("Drum model", value: "ADTOF (Core ML)")
            LabeledContent("Time stretch", value: "Apple AVAudioUnitTimePitch")
        }
        .listRowBackground(Theme.surface)
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private func refreshStorage() {
        storageBytes = store.totalSizeBytes()
    }
}

/// Timing diagnostics of the player: start latency, late starts, drift, audio route.
struct PlaybackLogView: View {
    @ObservedObject var engine: PlayerEngine

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if engine.diagLines.isEmpty {
                        Text("Nothing yet. Open a song and press play.")
                            .font(.footnote)
                            .foregroundStyle(Theme.chrome)
                    }
                    ForEach(Array(engine.diagLines.enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                    }
                }
                .padding(10)
            }
            .onChange(of: engine.diagLines.count) { _, count in
                if count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
            }
        }
        .background(Theme.background)
        .navigationTitle("Playback log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Copy") { UIPasteboard.general.string = engine.playbackLogText() }
                Button("Clear") { engine.clearPlaybackLog() }
            }
        }
    }
}

/// The processing log (formerly on the Process page): per-step timings, realtime factor, memory and thermal state.
struct ProcessingLogView: View {
    @ObservedObject var processing: ProcessingQueue

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if processing.logLines.isEmpty {
                        Text("Nothing processed in this session yet.")
                            .font(.footnote)
                            .foregroundStyle(Theme.chrome)
                    }
                    ForEach(processing.logLines) { line in
                        Text(line.text)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                    }
                }
                .padding(10)
            }
            .onChange(of: processing.logLines.count) { _, _ in
                if let last = processing.logLines.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
        .background(Theme.background)
        .navigationTitle("Processing log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Copy") { UIPasteboard.general.string = processing.logText() }
                Button("Clear") { processing.clearLog() }
            }
        }
    }
}
