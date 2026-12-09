import Foundation
import AVFoundation

/// Writes the synthetic sync-test song (see SyncTestSignal) into the library as a normal song.
enum SyncTestSong {
    static func create(in store: SongStore) throws -> Song {
        let id = UUID()
        let folder = store.folder(for: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let sampleRate = 44_100.0
        let beats = SyncTestSignal.beats()
        let samples = SyncTestSignal.render(beats: beats, duration: SyncTestSignal.duration, sampleRate: sampleRate)

        let url = folder.appendingPathComponent("drums.wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let data = buffer.floatChannelData else {
            throw NSError(domain: "DrumAid", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not create the test audio buffer"])
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for i in 0..<samples.count {
            data[0][i] = samples[i]
            data[1][i] = samples[i]
        }
        try file.write(from: buffer)

        let hits = SyncTestSignal.hits(beats: beats)
        let song = Song(id: id,
                        title: "Sync test (120 BPM)",
                        createdAt: Date(),
                        duration: SyncTestSignal.duration,
                        stemFiles: ["drums": "drums.wav"],
                        bpm: SyncTestSignal.bpm,
                        beatOffset: SyncTestSignal.firstBeat,
                        beatsPerBar: SyncTestSignal.beatsPerBar,
                        detectedBeats: beats,
                        ternary: false,
                        analysisSummary: "Synthetic: exact beats and hits",
                        hitCount: hits.count,
                        // the global hit offset (default +7 ms) corrects the model's bias on real drums; these hits are exact
                        hitOffsetMs: -UserDefaults.standard.double(forKey: AppSettings.hitOffsetMsKey))
        store.saveHits(hits, for: id)
        store.add(song)
        return song
    }
}
