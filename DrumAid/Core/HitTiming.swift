import Foundation

/// Total shift of a song's transcription: the global default, whole beats (the -beat / +beat buttons) and a fine value in ms (the slider).
/// Whole beats scale with the song's tempo, so "2 beats" stays musically 2 beats when the tempo is doubled or halved.
enum HitTiming {
    static func beatMs(bpm: Double) -> Double {
        bpm > 0 ? 60_000.0 / bpm : 0
    }

    static func totalMs(global: Double, beatShift: Int, bpm: Double, fineMs: Double) -> Double {
        global + Double(beatShift) * beatMs(bpm: bpm) + fineMs
    }
}
