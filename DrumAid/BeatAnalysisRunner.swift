import Foundation
import AVFoundation

/// Glue between the stem files on disk and the pure BeatAnalyzer.
enum BeatAnalysisRunner {
    /// Reads a stem file and returns mono samples at 44.1 kHz.
    static func loadMono(url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url,
                                   commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        let format = file.processingFormat
        guard format.sampleRate == 44_100 else {
            throw SeparatorError.audio("beat analysis expects 44.1 kHz stems, got \(format.sampleRate) Hz")
        }
        let channels = Int(format.channelCount)
        let chunk: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
            throw SeparatorError.audio("cannot allocate analysis buffer")
        }
        var mono: [Float] = []
        mono.reserveCapacity(Int(file.length))
        while file.framePosition < file.length {
            buffer.frameLength = 0
            try file.read(into: buffer, frameCount: chunk)
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            guard let data = buffer.floatChannelData else { break }
            if channels >= 2 {
                let l = data[0], r = data[1]
                for i in 0..<n { mono.append(0.5 * (l[i] + r[i])) }
            } else {
                let l = data[0]
                for i in 0..<n { mono.append(l[i]) }
            }
        }
        return mono
    }

    /// Detects beats, bars and meter on the drum stem. Blocking: call from a background task.
    static func analyze(drumsURL: URL,
                        log: ((String) -> Void)? = nil,
                        progress: ((Double) -> Void)? = nil) throws -> BeatAnalysisResult? {
        let t0 = Date()
        let samples = try loadMono(url: drumsURL)
        log?(String(format: "Beat analysis: loaded %.1f s of drums", Double(samples.count) / 44_100.0))
        try Task.checkCancellation()
        let result = BeatAnalyzer.analyze(samples: samples, progress: progress)
        if let r = result {
            log?(String(format: "Beat analysis: %ld beats, %.1f BPM, %@%@ in %.1f s",
                        r.beatTimes.count, r.bpm,
                        r.ternary ? "\(r.beatsPerBar * 3)/8" : "\(r.beatsPerBar)/4",
                        r.doubled ? " (tempo doubled)" : "",
                        Date().timeIntervalSince(t0)))
        } else {
            log?("Beat analysis: not enough rhythmic material found")
        }
        return result
    }

    /// Fold an analysis result into a song (tempo, meter, beat list).
    static func apply(_ result: BeatAnalysisResult, to song: Song) -> Song {
        var s = song
        s.detectedBeats = zip(result.beatTimes, result.beatInBar).map { Beat(time: $0, beatInBar: $1) }
        s.beatsPerBar = result.beatsPerBar
        s.ternary = result.ternary
        s.bpm = (result.bpm * 10).rounded() / 10
        s.barShift = 0
        s.metronomeOffsetMs = nil
        s.accentBeatShift = nil
        s.analysisSummary = String(format: "%.0f BPM, %@", result.bpm,
                                   result.ternary ? "\(result.beatsPerBar * 3)/8" : "\(result.beatsPerBar)/4")
        return s
    }
}
