import Foundation
import Combine

/// A processed song. Stored as Documents/Songs/<id>/meta.json next to its stem files.
struct Song: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String
    var createdAt: Date
    var duration: Double
    /// stem name ("drums", ...) -> file name inside the song folder
    var stemFiles: [String: String]

    // Metronome grid (manual for now)
    var bpm: Double
    var beatOffset: Double       // time of a downbeat, in seconds
    var beatsPerBar: Int

    /// Filled by beat detection. When present it wins over the manual grid.
    var detectedBeats: [Beat]?

    // Added with beat detection (optional so older meta.json files still load)
    var ternary: Bool?             // ternary subdivision: 6/8, 9/8, 12/8 or shuffle feel
    var barShift: Int?             // displayed bar number = bar index + 1 + barShift
    var analysisSummary: String?   // e.g. "118.0 BPM, 4/4"
    var hitCount: Int?             // number of transcribed drum hits (drums.json), nil = not transcribed
    var sourceFile: String?        // imported original audio inside the song folder (kept for re-processing)
    var playbackRate: Double?      // practice speed for this song (1.0 = original), remembered between sessions
    var hitOffsetMs: Double?       // nudge of the drum transcription for this song (independent of the beat grid)
    var hitBeatShift: Int?         // whole beats the transcription is moved (on top of hitOffsetMs), scales with the tempo
    var loopStartBar: Int?         // section repeat: first and last bar (index) of the remembered loop region
    var loopEndBar: Int?
    var metronomeOffsetMs: Double? // shift of the beat grid (bar lines + click) for this song, applied on top of the detected beats
    var accentBeatShift: Int?      // whole beats the metronome's high beep (the accent) is moved from the downbeat; only the
                                   // accent moves - the bar grid, bar numbers and the transcription stay where they are

    /// False for an imported file that has not been separated yet.
    var isProcessed: Bool { !stemFiles.isEmpty }
    var isTernary: Bool { ternary ?? false }
    var barNumberShift: Int { barShift ?? 0 }

    /// "4/4", "3/4", "6/8" ...
    var meterLabel: String {
        isTernary ? "\(beatsPerBar * 3)/8" : "\(beatsPerBar)/4"
    }
}

/// Drum transcription of one song (Documents/Songs/<id>/drums.json).
struct DrumTranscription: Codable {
    var model: String
    var fps: Double
    var hits: [DrumHit]
}

/// A short practice note, anchored to a TIME (start of a bar) so it survives re-analysis
/// and downbeat / bar-number corrections. Stored in notes.json next to the stems.
struct SongNote: Codable, Identifiable, Equatable {
    var id: UUID
    var time: Double
    var text: String
    /// Informational only (written for people reading the file): bar number when last saved.
    var bar: Int?
    /// FlagColor raw value ("yellow", "red", ...). nil = the default flag color.
    var colorName: String?
}

/// Persistent library: one folder per song under Documents/Songs.
final class SongStore: ObservableObject {
    @Published private(set) var songs: [Song] = []
    let root: URL
    private let fm = FileManager.default

    /// `root` is injectable so tests can use a temporary folder; the app uses Documents/Songs.
    init(root: URL? = nil) {
        if let root = root {
            self.root = root
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            self.root = docs.appendingPathComponent("Songs", isDirectory: true)
        }
        try? fm.createDirectory(at: self.root, withIntermediateDirectories: true)
        reload()
    }

    func folder(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func reload() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        songs = dirs.compactMap { dir -> Song? in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")) else { return nil }
            return try? decoder.decode(Song.self, from: data)
        }
        .sorted { $0.createdAt > $1.createdAt }
    }

    func add(_ song: Song) {
        write(song)
        songs.removeAll { $0.id == song.id }
        songs.insert(song, at: 0)
    }

    func update(_ song: Song) {
        write(song)
        if let i = songs.firstIndex(where: { $0.id == song.id }) {
            songs[i] = song
        }
    }

    func delete(_ song: Song) {
        try? fm.removeItem(at: folder(for: song.id))
        songs.removeAll { $0.id == song.id }
    }

    func deleteAll() {
        for song in songs {
            try? fm.removeItem(at: folder(for: song.id))
        }
        songs = []
    }

    func totalSizeBytes() -> Int64 {
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    // MARK: Drum transcription (drums.json)

    func hitsURL(for id: UUID) -> URL {
        folder(for: id).appendingPathComponent("drums.json")
    }

    func loadHits(for id: UUID) -> [DrumHit] {
        guard let data = try? Data(contentsOf: hitsURL(for: id)),
              let t = try? JSONDecoder().decode(DrumTranscription.self, from: data) else { return [] }
        return t.hits.sorted { $0.time < $1.time }
    }

    func saveHits(_ hits: [DrumHit], for id: UUID) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let t = DrumTranscription(model: "ADTOF", fps: DrumTranscriber.fps, hits: hits)
        guard let data = try? encoder.encode(t) else { return }
        try? fm.createDirectory(at: folder(for: id), withIntermediateDirectories: true)
        try? data.write(to: hitsURL(for: id), options: .atomic)
    }

    // MARK: Notes sidecar (timecode file)

    func notesURL(for id: UUID) -> URL {
        folder(for: id).appendingPathComponent("notes.json")
    }

    func loadNotes(for id: UUID) -> [SongNote] {
        guard let data = try? Data(contentsOf: notesURL(for: id)) else { return [] }
        return ((try? JSONDecoder().decode([SongNote].self, from: data)) ?? []).sorted { $0.time < $1.time }
    }

    func saveNotes(_ notes: [SongNote], for id: UUID) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(notes.sorted { $0.time < $1.time }) else { return }
        try? fm.createDirectory(at: folder(for: id), withIntermediateDirectories: true)
        try? data.write(to: notesURL(for: id), options: .atomic)
    }

    private func write(_ song: Song) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(song) else { return }
        try? fm.createDirectory(at: folder(for: song.id), withIntermediateDirectories: true)
        try? data.write(to: folder(for: song.id).appendingPathComponent("meta.json"), options: .atomic)
    }
}
