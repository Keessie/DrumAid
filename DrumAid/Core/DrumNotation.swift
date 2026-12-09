import Foundation

// Drum notation model: turns the transcribed hits of one bar into notes on a 16th or triplet grid, in two voices
// (hands up: snare, toms, hi-hat, cymbals; feet down: kick). Pure Foundation, mirrored in tools/notation_reference.py.
// The drawing is in NotationView.swift.

/// A note (one or more drum classes struck on the same slot) with its length in slots, up to the next onset or the end of the beat.
struct NotatedNote: Equatable {
    var slot: Int
    var duration: Int
    var classes: [Int]
}

/// A rest: the whole beat when nothing is played in it, or the lead-in before the first note of the beat.
struct NotatedRest: Equatable {
    var slot: Int
    var duration: Int
}

struct NotatedBeat: Equatable {
    var notes: [NotatedNote]
    var rests: [NotatedRest]
}

struct NotatedBar: Equatable {
    /// Number of beats in the bar (2 for 6/8 felt in two).
    var beats: Int
    /// Slots per beat: 4 = 16th grid, 3 = triplet grid.
    var subs: Int
    /// Compound meter (6/8): counting "1 la li" instead of "1 & a".
    var compound: Bool
    var hands: [NotatedBeat]
    var feet: [NotatedBeat]
    var hitCount: Int

    var slotCount: Int { beats * subs }
    var isSilent: Bool { hitCount == 0 }

    /// The rests to draw in the hands voice for beat `b`: a whole-beat rest only when nothing is played in that beat by either
    /// voice (a beat with only bass drum notes shows no hand rests); the lead-in rest of a beat in which the hands do play stays.
    func handRests(beat b: Int) -> [NotatedRest] {
        guard b >= 0, b < hands.count else { return [] }
        if hands[b].notes.isEmpty && b < feet.count && !feet[b].notes.isEmpty { return [] }
        return hands[b].rests
    }
}

enum DrumNotation {
    static let handClasses = [1, 2, 3, 4]
    /// A triplet grid is only chosen when its mean residual beats the 16th grid by this (fraction of a beat).
    static let gridMargin = 0.02
    /// Hits up to this fraction of a beat before a bar line belong to that bar.
    static let edge = 0.125

    /// Number of beams a note of `duration` slots needs: 2 sixteenth, 1 eighth, 0 quarter or longer.
    static func beamLevel(duration: Int, subs: Int) -> Int {
        if subs == 4 { return duration == 1 ? 2 : ((duration == 2 || duration == 3) ? 1 : 0) }
        return duration == 1 ? 1 : 0
    }

    static func isDotted(duration: Int) -> Bool {
        duration == 3
    }

    /// Quantises the hits of one bar. `beatTimes` are the M + 1 boundaries (M beats and the next downbeat), `hits` is sorted by time.
    /// The grid (16ths or triplets) is chosen per bar from the hits themselves, except in a compound meter (always triplets).
    static func quantizeBar(beatTimes: [Double], hits: [DrumHit], compound: Bool, minStrength: Double = 0) -> NotatedBar {
        let m = beatTimes.count - 1
        guard m >= 1 else {
            return emptyBar(beats: 1, compound: compound)
        }
        let lo = beatTimes[0] - edge * (beatTimes[1] - beatTimes[0])
        let hi = beatTimes[m] - edge * (beatTimes[m] - beatTimes[m - 1])

        // hits inside [lo, hi)
        var first = 0
        var last = hits.count
        var a = 0, b = hits.count
        while a < b {
            let mid = (a + b) / 2
            if hits[mid].time < lo { a = mid + 1 } else { b = mid }
        }
        first = a
        a = first; b = hits.count
        while a < b {
            let mid = (a + b) / 2
            if hits[mid].time < hi { a = mid + 1 } else { b = mid }
        }
        last = a

        // position of every hit in beats from the bar start
        var positions: [(pos: Double, cls: Int)] = []
        if first < last {
            for i in first..<last {
                let hit = hits[i]
                if hit.strength < minStrength || hit.cls < 0 || hit.cls > 4 { continue }
                var j = upperBound(beatTimes, hit.time) - 1
                j = min(max(j, 0), m - 1)
                let frac = (hit.time - beatTimes[j]) / (beatTimes[j + 1] - beatTimes[j])
                positions.append((Double(j) + frac, hit.cls))
            }
        }

        func residual(_ subs: Int) -> Double {
            positions.reduce(0) { $0 + abs($1.pos * Double(subs) - (($1.pos * Double(subs)).rounded())) / Double(subs) }
        }
        let subs: Int
        if compound {
            subs = 3
        } else if positions.count >= 3 && residual(3) / Double(positions.count) + gridMargin < residual(4) / Double(positions.count) {
            subs = 3
        } else {
            subs = 4
        }

        let slotCount = m * subs
        var handSlots = [[Int]](repeating: [], count: slotCount)
        var footSlots = [[Int]](repeating: [], count: slotCount)
        for (pos, cls) in positions {
            let slot = min(max(Int((pos * Double(subs)).rounded()), 0), slotCount - 1)
            if cls == 0 {
                if !footSlots[slot].contains(0) { footSlots[slot] = [0] }
            } else if !handSlots[slot].contains(cls) {
                handSlots[slot].append(cls)
            }
        }
        for s in 0..<slotCount { handSlots[s].sort() }

        return NotatedBar(beats: m, subs: subs, compound: compound,
                          hands: voice(slots: handSlots, beats: m, subs: subs),
                          feet: voice(slots: footSlots, beats: m, subs: subs),
                          hitCount: positions.count)
    }

    static func emptyBar(beats: Int, compound: Bool) -> NotatedBar {
        let subs = compound ? 3 : 4
        let none = [[Int]](repeating: [], count: beats * subs)
        return NotatedBar(beats: beats, subs: subs, compound: compound,
                          hands: voice(slots: none, beats: beats, subs: subs),
                          feet: voice(slots: none, beats: beats, subs: subs),
                          hitCount: 0)
    }

    /// Splits a voice into beats: each note lasts until the next onset or the end of its beat; a beat without notes is one rest,
    /// a beat that starts late has a rest in front.
    static func voice(slots: [[Int]], beats m: Int, subs: Int) -> [NotatedBeat] {
        var out: [NotatedBeat] = []
        for b in 0..<m {
            let base = b * subs
            let onsets = (base..<(base + subs)).filter { $0 < slots.count && !slots[$0].isEmpty }
            var notes: [NotatedNote] = []
            for (i, s) in onsets.enumerated() {
                let next = i + 1 < onsets.count ? onsets[i + 1] : base + subs
                notes.append(NotatedNote(slot: s, duration: next - s, classes: slots[s]))
            }
            var rests: [NotatedRest] = []
            if onsets.isEmpty {
                rests.append(NotatedRest(slot: base, duration: subs))
            } else if onsets[0] > base {
                rests.append(NotatedRest(slot: base, duration: onsets[0] - base))
            }
            out.append(NotatedBeat(notes: notes, rests: rests))
        }
        return out
    }

    /// Index of the first element greater than `value` (like Python's bisect_right).
    private static func upperBound(_ values: [Double], _ value: Double) -> Int {
        var lo = 0
        var hi = values.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if values[mid] <= value { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}
