import Foundation

/// A synthetic "song" with exactly known timing, to separate the audio path from beat detection and transcription:
/// 120 BPM 4/4, 64 beats starting at 1.0 s (so there is a silent lead-in), a low thump on every beat (higher and louder
/// on beat 1 of each bar). Beat k sits at exactly `firstBeat + k * 0.5` s, the thump starts at full amplitude on that sample.
enum SyncTestSignal {
    static let bpm = 120.0
    static let firstBeat = 1.0
    static let beatsPerBar = 4
    static let beatCount = 64
    static let duration = 34.0

    static func beats() -> [Beat] {
        let interval = 60.0 / bpm
        return (0..<beatCount).map { Beat(time: firstBeat + Double($0) * interval, beatInBar: $0 % beatsPerBar) }
    }

    /// Mono samples of the thump track.
    static func render(beats: [Beat], duration: Double, sampleRate: Double) -> [Float] {
        let total = Int(duration * sampleRate)
        var out = [Float](repeating: 0, count: total)
        let burst = Int(0.12 * sampleRate)
        for beat in beats {
            let start = Int((beat.time * sampleRate).rounded())
            let accent = beat.beatInBar == 0
            let frequency = accent ? 160.0 : 100.0
            let amplitude = accent ? 0.9 : 0.6
            for n in 0..<burst where start + n < total && start + n >= 0 {
                let t = Double(n) / sampleRate
                out[start + n] += Float(amplitude * cos(2.0 * Double.pi * frequency * t) * exp(-t * 40.0))
            }
        }
        return out
    }

    /// Transcription for the same song: a kick on every beat (to test the hit ticks).
    static func hits(beats: [Beat]) -> [DrumHit] {
        beats.map { DrumHit(time: $0.time, cls: 0, strength: $0.beatInBar == 0 ? 1.0 : 0.7) }
    }
}
