import XCTest

/// Persistence (the library must remember everything between sessions), grid/hit alignment and lane snapping.
final class LibraryTests: XCTestCase {

    private func tempStore() -> (SongStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drumaid-tests-\(UUID().uuidString)")
        return (SongStore(root: dir), dir)
    }

    private func makeSong() -> Song {
        Song(id: UUID(), title: "Test", createdAt: Date(timeIntervalSince1970: 1_700_000_000), duration: 120,
             stemFiles: ["drums": "drums.m4a", "bass": "bass.m4a"], bpm: 118.5, beatOffset: 0.25, beatsPerBar: 4,
             detectedBeats: (0..<16).map { Beat(time: 0.5 + Double($0) * 0.5, beatInBar: $0 % 4) })
    }

    // MARK: Persistence

    func testEditedSongRoundTripsThroughDisk() throws {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        var song = makeSong()
        store.add(song)

        // the kinds of edits made in the player / study tab
        song.detectedBeats = BeatTools.relabel(song.detectedBeats!, beatsPerBar: 3, downbeatIndex: 2)
        song.beatsPerBar = 3
        song.barShift = -2
        song.ternary = true
        song.playbackRate = 0.75
        song.hitOffsetMs = 12.5
        song.hitCount = 321
        song.sourceFile = "source.mp3"
        store.update(song)

        let reloaded = SongStore(root: dir)
        let r = try XCTUnwrap(reloaded.songs.first(where: { $0.id == song.id }))
        XCTAssertEqual(r.detectedBeats, song.detectedBeats)
        XCTAssertEqual(r.beatsPerBar, 3)
        XCTAssertEqual(r.barShift, -2)
        XCTAssertEqual(r.ternary, true)
        XCTAssertEqual(r.playbackRate, 0.75)
        XCTAssertEqual(r.hitOffsetMs, 12.5)
        XCTAssertEqual(r.hitCount, 321)
        XCTAssertEqual(r.sourceFile, "source.mp3")
        XCTAssertTrue(r.isProcessed)
    }

    func testUnprocessedImportIsNotProcessed() {
        var song = makeSong()
        song.stemFiles = [:]
        XCTAssertFalse(song.isProcessed)
    }

    func testOldMetaFilesStillLoad() throws {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        let folder = store.folder(for: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // a v2-era meta.json without any of the newer optional fields
        let json = """
        {"id":"\(id.uuidString)","title":"Old","createdAt":"2026-01-01T00:00:00Z","duration":60,
         "stemFiles":{"drums":"drums.m4a"},"bpm":120,"beatOffset":0,"beatsPerBar":4}
        """
        try json.write(to: folder.appendingPathComponent("meta.json"), atomically: true, encoding: .utf8)
        let reloaded = SongStore(root: dir)
        XCTAssertEqual(reloaded.songs.count, 1)
        XCTAssertNil(reloaded.songs[0].playbackRate)
        XCTAssertEqual(reloaded.songs[0].barNumberShift, 0)
    }

    func testNotesKeepTheirColorAndTime() {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = makeSong()
        store.add(song)
        let notes = [SongNote(id: UUID(), time: 12.5, text: "Fill", bar: 7, colorName: "red"),
                     SongNote(id: UUID(), time: 3.0, text: "Break", bar: 2, colorName: nil)]
        store.saveNotes(notes, for: song.id)
        let loaded = SongStore(root: dir).loadNotes(for: song.id)
        XCTAssertEqual(loaded.map { $0.text }, ["Break", "Fill"])           // sorted by time
        XCTAssertEqual(loaded.last?.colorName, "red")
        XCTAssertEqual(loaded.last?.time ?? 0, 12.5, accuracy: 1e-9)
    }

    func testHitsRoundTrip() {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = makeSong()
        store.add(song)
        let hits = [DrumHit(time: 1.0, cls: 0, strength: 0.9), DrumHit(time: 0.5, cls: 3, strength: 0.4)]
        store.saveHits(hits, for: song.id)
        let loaded = SongStore(root: dir).loadHits(for: song.id)
        XCTAssertEqual(loaded.map { $0.time }, [0.5, 1.0])
    }

    // MARK: Alignment

    func testAlignmentMeasuresAConstantOffset() throws {
        let beats = (0..<40).map { Beat(time: 0.5 * Double($0), beatInBar: $0 % 4) }
        let hits = (0..<40).map { DrumHit(time: 0.5 * Double($0) + 0.012, cls: $0 % 2, strength: 1) }
        let r = try XCTUnwrap(BeatAlignment.measure(hits: hits, beats: beats))
        XCTAssertEqual(r.medianOffset, 0.012, accuracy: 1e-9)
        XCTAssertEqual(r.count, 40)
    }

    func testAlignmentIgnoresOffBeatHitsAndHiHats() throws {
        let beats = (0..<40).map { Beat(time: 0.5 * Double($0), beatInBar: $0 % 4) }
        var hits = (0..<40).map { DrumHit(time: 0.5 * Double($0) - 0.006, cls: 0, strength: 1) }
        hits += (0..<40).map { DrumHit(time: 0.5 * Double($0) + 0.25, cls: 1, strength: 1) }     // eighth-note offbeats: too far
        hits += (0..<40).map { DrumHit(time: 0.5 * Double($0) + 0.03, cls: 3, strength: 1) }     // hi-hat: ignored class
        hits.sort { $0.time < $1.time }
        let r = try XCTUnwrap(BeatAlignment.measure(hits: hits, beats: beats))
        XCTAssertEqual(r.medianOffset, -0.006, accuracy: 1e-9)
        XCTAssertEqual(r.count, 40)
    }

    func testAlignmentNeedsEvidence() {
        let beats = (0..<10).map { Beat(time: 0.5 * Double($0), beatInBar: $0 % 4) }
        let hits = [DrumHit(time: 0.5, cls: 0, strength: 1)]
        XCTAssertNil(BeatAlignment.measure(hits: hits, beats: beats))
    }

    // MARK: Lane snapping

    func testSnapToBarsAndSections() {
        // plain bar snapping just clamps
        XCTAssertEqual(BarSnap.target(currentIndex: 5, offsetBars: 3, snap: 1, barCount: 100, numberShift: 0), 8)
        XCTAssertEqual(BarSnap.target(currentIndex: 5, offsetBars: -10, snap: 1, barCount: 100, numberShift: 0), 0)
        XCTAssertEqual(BarSnap.target(currentIndex: 95, offsetBars: 20, snap: 1, barCount: 100, numberShift: 0), 99)
        // 8-bar sections: bar numbers 1, 9, 17 ... (indices 0, 8, 16)
        XCTAssertEqual(BarSnap.target(currentIndex: 5, offsetBars: 6, snap: 8, barCount: 100, numberShift: 0), 8)    // raw 11 -> bar 9
        XCTAssertEqual(BarSnap.target(currentIndex: 5, offsetBars: 9, snap: 8, barCount: 100, numberShift: 0), 16)   // raw 14 -> bar 17
        XCTAssertEqual(BarSnap.target(currentIndex: 20, offsetBars: -3, snap: 4, barCount: 100, numberShift: 0), 16)
        // bar numbers shifted by 2 (index 0 shows as bar 3): sections now start at indices where (i + 3 - 1) % 8 == 0
        XCTAssertEqual(BarSnap.target(currentIndex: 0, offsetBars: 5, snap: 8, barCount: 100, numberShift: 2), 6)    // bar 9 is index 6
    }

    // MARK: Notes export / bar map

    func testNotesExportUsesDisplayedBarNumbers() {
        let beats = (0..<16).map { Beat(time: 1.0 + 0.5 * Double($0), beatInBar: $0 % 4) }   // bars start at 1, 3, 5, 7
        let map = BarMap(beats: beats, numberShift: 2)                                      // first bar is shown as 3
        XCTAssertEqual(map.index(at: 5.0), 2)
        XCTAssertEqual(map.index(at: 0.4), 0)                                               // bar 1 starts at t = 0
        XCTAssertEqual(map.number(forIndex: 2), 5)
        let notes = [SongNote(id: UUID(), time: 5.0, text: "Fill", bar: nil, colorName: "red"),
                     SongNote(id: UUID(), time: 0.4, text: "Count-in", bar: nil, colorName: nil)]
        let text = NotesExport.text(title: "Song", notes: notes, map: map)
        XCTAssertTrue(text.contains("Bar 3 | 0:00.4 | Count-in"), text)
        XCTAssertTrue(text.contains("Bar 5 | 0:05.0 | Fill"), text)
    }
}
