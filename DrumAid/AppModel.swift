import Foundation
import SwiftUI
import AVFoundation

enum AppTab: Int, CaseIterable, Identifiable {
    case favourites, player, study, settings

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .favourites: return "Favourites"
        case .player: return "Player"
        case .study: return "Study"
        case .settings: return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .favourites: return "star.fill"
        case .player: return "play.circle.fill"
        case .study: return "square.grid.3x3.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

/// Root object: owns the library, the player and the processing queue, and which tab is showing.
final class AppModel: ObservableObject {
    @Published var tab: AppTab = .favourites
    /// The note being added / edited (shown as an editor in the Player and Study tabs).
    @Published var noteTarget: NoteTarget?
    @Published var analyzingSongID: UUID?
    @Published var analysisMessage: String?
    @Published var transcribingSongID: UUID?
    @Published var transcriptionProgress: Double = 0
    @Published var transcriptionMessage: String?
    /// True while "Reset all alignment" is re-detecting the beat grids, one song after the other.
    @Published var resettingAlignment = false
    private var pendingRedetect: [UUID] = []

    let store: SongStore
    let engine: PlayerEngine
    let processing: ProcessingQueue

    init() {
        let store = SongStore()
        self.store = store
        self.engine = PlayerEngine()
        self.processing = ProcessingQueue(store: store)

        // Persist tempo / beat edits and practice notes made in the player and the study tab.
        self.engine.onSongChanged = { [weak store] song in
            store?.update(song)
        }
        self.engine.onNotesChanged = { [weak store] id, notes in
            store?.saveNotes(notes, for: id)
        }
    }

    // MARK: Import

    /// Copies picked audio files into the library as unprocessed songs.
    func importFiles(_ urls: [URL]) {
        let beatsPerBar = max(1, UserDefaults.standard.integer(forKey: AppSettings.defaultBeatsPerBarKey))
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let id = UUID()
            let folder = store.folder(for: id)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let ext = url.pathExtension.isEmpty ? "mp3" : url.pathExtension
                let dest = folder.appendingPathComponent("source.\(ext)")
                try FileManager.default.copyItem(at: url, to: dest)

                var duration = 0.0
                if let file = try? AVAudioFile(forReading: dest) {
                    duration = Double(file.length) / file.processingFormat.sampleRate
                }
                var song = Song(id: id,
                                title: url.deletingPathExtension().lastPathComponent,
                                createdAt: Date(),
                                duration: duration,
                                stemFiles: [:],
                                bpm: 120,
                                beatOffset: 0,
                                beatsPerBar: beatsPerBar,
                                detectedBeats: nil)
                song.sourceFile = dest.lastPathComponent
                store.add(song)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                processing.postLog("Could not import \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    // MARK: Open / process / edit

    /// Load a processed song into the player and jump to the Player tab.
    func open(_ song: Song, autoplay: Bool = false) {
        guard song.isProcessed else { return }
        do {
            try engine.load(song: song, folder: store.folder(for: song.id),
                            notes: store.loadNotes(for: song.id), hits: store.loadHits(for: song.id))
            noteTarget = nil
            tab = .player
            if autoplay { engine.play() }
        } catch {
            engine.errorMessage = "Could not open \"\(song.title)\": \(error.localizedDescription)"
            tab = .player
        }
    }

    func process(_ song: Song) {
        processing.enqueue(song)
    }

    /// Stems, beats and transcription again from the stored source audio.
    func reprocess(_ song: Song) {
        if engine.song?.id == song.id { engine.unload() }
        processing.enqueue(song)
    }

    func rename(_ song: Song, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var s = store.songs.first(where: { $0.id == song.id }) ?? song
        s.title = trimmed
        store.update(s)
        if engine.song?.id == s.id { engine.replaceSong(s) }
    }

    func delete(_ song: Song) {
        processing.cancel(song.id)
        if engine.song?.id == song.id {
            engine.unload()
        }
        store.delete(song)
    }

    func deleteAllSongs() {
        engine.unload()
        store.deleteAll()
    }

    // MARK: Beat detection / transcription for a finished song

    /// (Re-)detect beats, bars and meter from the drum stem of an existing song.
    func analyzeBeats(for song: Song) {
        guard analyzingSongID == nil, let drumsName = song.stemFiles["drums"] else { return }
        analyzingSongID = song.id
        analysisMessage = nil
        let url = store.folder(for: song.id).appendingPathComponent(drumsName)
        let id = song.id
        Task.detached(priority: .userInitiated) { [weak self] in
            var result: BeatAnalysisResult?
            var failure: String?
            do {
                result = try BeatAnalysisRunner.analyze(drumsURL: url)
            } catch {
                failure = error.localizedDescription
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.analyzingSongID = nil
                if let r = result {
                    self.applyAnalysis(r, toSongID: id)
                } else {
                    self.analysisMessage = failure ?? "No clear beat found in the drum track."
                }
                self.startNextRedetect()
            }
        }
    }

    // MARK: Sync test song

    /// Adds the synthetic sync-test song: exact beats and hits, no separation, detection or transcription involved.
    func createSyncTestSong() {
        do {
            let song = try SyncTestSong.create(in: store)
            analysisMessage = "Added \"\(song.title)\" to Favourites."
        } catch {
            analysisMessage = "Could not create the sync test song: \(error.localizedDescription)"
        }
    }

    // MARK: Reset all alignment

    /// Back to a clean slate for judging alignment: click timing 0 ms, transcription timing at its default, every song's own
    /// transcription nudge and bar-number shift removed, and every beat grid detected again from its drum stem (that also
    /// undoes manual beat-grid edits). Practice notes, flags and playback speeds are kept.
    func resetAllAlignment() {
        let defaults = UserDefaults.standard
        defaults.set(0.0, forKey: AppSettings.clickOffsetMsKey)
        defaults.set(AppSettings.defaultHitOffsetMs, forKey: AppSettings.hitOffsetMsKey)
        var redetect: [UUID] = []
        for song in store.songs {
            var s = currentSong(song.id) ?? song
            s.hitOffsetMs = nil
            s.hitBeatShift = nil
            s.metronomeOffsetMs = nil
            s.accentBeatShift = nil
            s.barShift = nil
            store.update(s)
            if engine.song?.id == s.id { engine.replaceSong(s) }
            if s.isProcessed, s.stemFiles["drums"] != nil { redetect.append(s.id) }
        }
        pendingRedetect = redetect
        resettingAlignment = !redetect.isEmpty
        analysisMessage = nil
        startNextRedetect()
    }

    /// Runs the next queued beat re-detection (one at a time; also called when any analysis finishes).
    private func startNextRedetect() {
        guard analyzingSongID == nil else { return }
        while !pendingRedetect.isEmpty {
            let id = pendingRedetect.removeFirst()
            if let song = store.songs.first(where: { $0.id == id }) {
                analyzeBeats(for: song)
                return
            }
        }
        if resettingAlignment {
            resettingAlignment = false
            analysisMessage = "Alignment reset."
        }
    }

    /// (Re-)transcribe the drum stem of a song into drum hits (kick, snare, toms, hi-hat, cymbals).
    func transcribe(song: Song) {
        guard transcribingSongID == nil, let drumsName = song.stemFiles["drums"] else { return }
        transcribingSongID = song.id
        transcriptionProgress = 0
        transcriptionMessage = nil
        let url = store.folder(for: song.id).appendingPathComponent(drumsName)
        let id = song.id
        let units = AppSettings.effectiveComputeChoice.units
        Task.detached(priority: .userInitiated) { [weak self] in
            var hits: [DrumHit]?
            var failure: String?
            do {
                hits = try TranscriptionRunner.transcribe(
                    drumsURL: url, computeUnits: units,
                    log: { print("[DrumAid] \($0)") },
                    progress: { p in DispatchQueue.main.async { self?.transcriptionProgress = p } })
            } catch {
                failure = error.localizedDescription
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.transcribingSongID = nil
                if let hits = hits {
                    self.applyTranscription(hits, toSongID: id)
                } else {
                    self.transcriptionMessage = failure ?? "Transcription failed."
                }
            }
        }
    }

    private func currentSong(_ id: UUID) -> Song? {
        engine.song?.id == id ? engine.song : store.songs.first(where: { $0.id == id })
    }

    private func applyTranscription(_ hits: [DrumHit], toSongID id: UUID) {
        store.saveHits(hits, for: id)
        if var s = currentSong(id) {
            s.hitCount = hits.count
            store.update(s)
            if engine.song?.id == id { engine.replaceSong(s) }
        }
        if engine.song?.id == id { engine.setHits(hits) }
        transcriptionMessage = "Transcribed \(hits.count) hits."
    }

    private func applyAnalysis(_ result: BeatAnalysisResult, toSongID id: UUID) {
        guard let base = currentSong(id) else { return }
        let updated = BeatAnalysisRunner.apply(result, to: base)
        store.update(updated)
        if engine.song?.id == id { engine.replaceSong(updated) }
        analysisMessage = "Detected \(updated.analysisSummary ?? "")"
    }

    // MARK: Exports (built when asked, so they always reflect the current beat grid)

    func beats(of song: Song) -> [Beat] {
        let base: [Beat]
        if let detected = song.detectedBeats, !detected.isEmpty {
            base = detected
        } else {
            base = BeatGrid.make(bpm: song.bpm, offset: song.beatOffset, beatsPerBar: song.beatsPerBar, duration: song.duration)
        }
        let shift = (song.metronomeOffsetMs ?? 0) / 1000.0
        return abs(shift) > 1e-9 ? BeatTools.shifted(base, by: shift) : base
    }

    /// The beats as the player shows them: shifted by the metronome offset and extended over the whole song (bar 1 = the bar
    /// the song starts in). Used for the bar numbers of the notes export; MIDI keeps the plain beats.
    func timelineBeats(of song: Song) -> [Beat] {
        let base = beats(of: song)
        guard let detected = song.detectedBeats, !detected.isEmpty else { return base }
        return BeatTools.covering(base, beatsPerBar: song.beatsPerBar, duration: song.duration).beats
    }

    /// Drum MIDI with a tempo map that follows the beats; hit times include the "hit timing offset" setting.
    func makeMIDIFile(for song: Song) -> URL? {
        let raw = store.loadHits(for: song.id)
        guard !raw.isEmpty else { return nil }
        let offset = HitTiming.totalMs(global: UserDefaults.standard.double(forKey: AppSettings.hitOffsetMsKey),
                                       beatShift: song.hitBeatShift ?? 0,
                                       bpm: BeatTools.bpm(beats(of: song)),
                                       fineMs: song.hitOffsetMs ?? 0) / 1000.0
        let hits = raw.map { DrumHit(time: max(0, $0.time + offset), cls: $0.cls, strength: $0.strength) }
        let data = MIDIWriter.drumFile(hits: hits, beats: beats(of: song), beatsPerBar: song.beatsPerBar,
                                       ternary: song.isTernary, fallbackBPM: song.bpm)
        let safe = song.title.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe) drums.mid")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    func notesText(for song: Song) -> String {
        NotesExport.text(title: song.title, notes: store.loadNotes(for: song.id),
                         map: BarMap(beats: timelineBeats(of: song), numberShift: song.barNumberShift))
    }
}
