import Foundation

/// One beat on the song's timeline. `beatInBar == 0` is the downbeat (accented click, bar start).
struct Beat: Codable, Equatable {
    var time: Double
    var beatInBar: Int
}

enum BeatGrid {
    /// Constant-tempo grid. Beat k sits at `offset + k * interval`; k % beatsPerBar == 0 is a downbeat.
    static func make(bpm: Double, offset: Double, beatsPerBar: Int, duration: Double) -> [Beat] {
        guard bpm >= 20, beatsPerBar > 0, duration > 0 else { return [] }
        let interval = 60.0 / bpm
        var k = -Int((offset / interval).rounded(.down))   // first beat at or after t = 0
        var beats: [Beat] = []
        while true {
            let t = offset + Double(k) * interval
            if t > duration { break }
            if t >= -1e-6 {
                let inBar = ((k % beatsPerBar) + beatsPerBar) % beatsPerBar
                beats.append(Beat(time: max(t, 0), beatInBar: inBar))
            }
            k += 1
        }
        return beats
    }
}

/// Pure helpers to edit a detected beat list (used by the player's correction buttons).
enum BeatTools {
    /// Index of the first downbeat, or 0 when none is labelled.
    static func downbeatIndex(_ beats: [Beat]) -> Int {
        beats.firstIndex(where: { $0.beatInBar == 0 }) ?? 0
    }

    /// Re-label `beatInBar` so that beat `downbeatIndex` is a downbeat and bars are `beatsPerBar` long.
    static func relabel(_ beats: [Beat], beatsPerBar: Int, downbeatIndex: Int) -> [Beat] {
        let m = max(beatsPerBar, 1)
        var out = beats
        for i in out.indices {
            out[i].beatInBar = (((i - downbeatIndex) % m) + m) % m
        }
        return out
    }

    /// The `beatInBar` label that gets the metronome's high beep: the downbeat (0) moved by `shift` whole beats
    /// (negative = earlier). Only the accent click follows this; the bar grid is not touched.
    static func accentLabel(shift: Int, beatsPerBar: Int) -> Int {
        let m = max(beatsPerBar, 1)
        return ((shift % m) + m) % m
    }

    /// Index of the beat closest to `time`.
    static func nearestIndex(_ beats: [Beat], to time: Double) -> Int? {
        guard !beats.isEmpty else { return nil }
        var best = 0
        var bestDist = abs(beats[0].time - time)
        for i in 1..<beats.count {
            let d = abs(beats[i].time - time)
            if d < bestDist { best = i; bestDist = d }
        }
        return best
    }

    /// Insert a beat half-way between every pair (tempo x2). The downbeat stays on the same beat.
    static func doubled(_ beats: [Beat], beatsPerBar: Int) -> [Beat] {
        guard beats.count > 1 else { return beats }
        let d = downbeatIndex(beats)
        var out: [Beat] = []
        for i in 0..<(beats.count - 1) {
            out.append(Beat(time: beats[i].time, beatInBar: 0))
            out.append(Beat(time: 0.5 * (beats[i].time + beats[i + 1].time), beatInBar: 0))
        }
        out.append(Beat(time: beats[beats.count - 1].time, beatInBar: 0))
        return relabel(out, beatsPerBar: beatsPerBar, downbeatIndex: 2 * d)
    }

    /// Keep every second beat (tempo / 2), keeping the downbeat's beat.
    static func halved(_ beats: [Beat], beatsPerBar: Int) -> [Beat] {
        guard beats.count > 3 else { return beats }
        let d = downbeatIndex(beats)
        let first = d % 2
        var out: [Beat] = []
        var i = first
        while i < beats.count {
            out.append(Beat(time: beats[i].time, beatInBar: 0))
            i += 2
        }
        return relabel(out, beatsPerBar: beatsPerBar, downbeatIndex: (d - first) / 2)
    }

    static func shifted(_ beats: [Beat], by seconds: Double) -> [Beat] {
        beats.map { Beat(time: max(0, $0.time + seconds), beatInBar: $0.beatInBar) }
    }

    /// Median tempo of a beat list.
    static func bpm(_ beats: [Beat]) -> Double {
        guard beats.count > 1 else { return 0 }
        var diffs: [Double] = []
        for i in 1..<beats.count { diffs.append(beats[i].time - beats[i - 1].time) }
        diffs.sort()
        let mid = diffs.count / 2
        let median = diffs.count % 2 == 1 ? diffs[mid] : 0.5 * (diffs[mid - 1] + diffs[mid])
        return median > 0 ? 60.0 / median : 0
    }

    /// Downbeat times (bar starts).
    static func barStarts(_ beats: [Beat]) -> [Double] {
        beats.filter { $0.beatInBar == 0 }.map { $0.time }
    }

    /// Median interval of a beat list (seconds); 0 when there are fewer than two beats.
    static func medianInterval(_ beats: ArraySlice<Beat>) -> Double {
        let list = Array(beats)
        guard list.count > 1 else { return 0 }
        var diffs: [Double] = []
        for i in 1..<list.count { diffs.append(list[i].time - list[i - 1].time) }
        diffs.sort()
        let mid = diffs.count / 2
        return diffs.count % 2 == 1 ? diffs[mid] : 0.5 * (diffs[mid - 1] + diffs[mid])
    }

    /// Extends a beat list so that it covers the whole song at the tempo found at its start and end: backwards while the
    /// beats stay at t >= 0, forwards until the first beat at or after `duration`. A silent intro shows as empty bars and the
    /// first detected beat lands where the music really enters. The first bar starts at t = 0 and may be short (a pick-up
    /// bar, see `barLayout`). `prefix` is the number of beats added in front.
    static func covering(_ beats: [Beat], beatsPerBar: Int, duration: Double) -> (beats: [Beat], prefix: Int) {
        let m = max(beatsPerBar, 1)
        guard beats.count >= 2, duration > 0 else { return (beats, 0) }
        let head = medianInterval(beats.prefix(9))
        let tail = medianInterval(beats.suffix(9))
        guard head > 0.05, tail > 0.05 else { return (beats, 0) }

        var front: [Beat] = []
        var time = beats[0].time
        var beatInBar = beats[0].beatInBar
        while time - head >= -0.0005 && front.count < 4000 {
            time -= head
            beatInBar = (beatInBar - 1 + m) % m
            front.append(Beat(time: max(time, 0), beatInBar: beatInBar))
        }

        var back: [Beat] = []
        time = beats[beats.count - 1].time
        beatInBar = beats[beats.count - 1].beatInBar
        while time < duration && back.count < 20000 {
            time += tail
            beatInBar = (beatInBar + 1) % m
            back.append(Beat(time: time, beatInBar: beatInBar))
        }
        return (front.reversed() + beats + back, front.count)
    }

    /// Bar start times and the index in `beats` where each bar starts. Bar 1 always starts at t = 0 (the start of the song):
    /// when the list begins in the middle of a bar, those first beats form a short pick-up bar 1; when it begins on a downbeat
    /// that lies after 0, bar 1 still starts at 0.
    static func barLayout(_ beats: [Beat]) -> (starts: [Double], beatIndex: [Int]) {
        guard let first = beats.first else { return ([], []) }
        let downbeats = beats.indices.filter { beats[$0].beatInBar == 0 }
        let origin = min(0, first.time)
        if downbeats.isEmpty { return ([origin], [0]) }
        if downbeats[0] == 0 {
            var starts = downbeats.map { beats[$0].time }
            starts[0] = origin
            return (starts, downbeats)
        }
        return ([origin] + downbeats.map { beats[$0].time }, [0] + downbeats)
    }
}

// MARK: - Grid / hit alignment

/// Compares transcribed drum hits with the beat lines, so a shifted grid is visible as a number.
enum BeatAlignment {
    struct Result {
        /// Median of (hit time - nearest beat time), in seconds. Positive = hits come AFTER the beat lines.
        var medianOffset: Double
        /// Number of hits that were close enough to a beat line to be used.
        var count: Int
        /// Median absolute deviation (a spread measure), in seconds.
        var spread: Double
    }

    /// Uses kick and snare hits that fall within `window` of a beat line. Returns nil with too little evidence.
    static func measure(hits: [DrumHit], beats: [Beat], classes: Set<Int> = [0, 1],
                        window: Double = 0.045, minimumCount: Int = 8) -> Result? {
        guard beats.count >= 2 else { return nil }
        var offsets: [Double] = []
        var j = 0
        for h in hits where classes.contains(h.cls) {
            while j + 1 < beats.count && beats[j + 1].time <= h.time { j += 1 }
            var best = beats[j].time
            if j + 1 < beats.count, abs(beats[j + 1].time - h.time) < abs(best - h.time) { best = beats[j + 1].time }
            let d = h.time - best
            if abs(d) <= window { offsets.append(d) }
        }
        guard offsets.count >= minimumCount else { return nil }
        let med = median(offsets)
        let spread = median(offsets.map { abs($0 - med) })
        return Result(medianOffset: med, count: offsets.count, spread: spread)
    }

    private static func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        let mid = s.count / 2
        return s.count % 2 == 1 ? s[mid] : 0.5 * (s[mid - 1] + s[mid])
    }
}

// MARK: - Bar snapping for the draggable lane

enum BarSnap {
    /// Where a lane drag ends up. `currentIndex` is the bar index the drag started from, `offsetBars` how many bars the
    /// finger moved (positive = later in the song), `snap` the section size in bars (1, 4, 8 or 16). Snapping uses the
    /// DISPLAYED bar numbers: with snap 8 the targets are bars 1, 9, 17, ...
    static func target(currentIndex: Int, offsetBars: Int, snap: Int, barCount: Int, numberShift: Int) -> Int {
        guard barCount > 0 else { return 0 }
        let raw = min(max(currentIndex + offsetBars, 0), barCount - 1)
        guard snap > 1 else { return raw }
        // displayed number of bar index i is i + 1 + numberShift; section starts are numbers n with (n - 1) % snap == 0
        let number = raw + 1 + numberShift
        let sectionStartNumber = ((number - 1) / snap) * snap + 1
        let candidates = [sectionStartNumber, sectionStartNumber + snap]
        var bestIndex = raw
        var bestDistance = Int.max
        for n in candidates {
            let idx = n - 1 - numberShift
            guard idx >= 0 && idx < barCount else { continue }
            let d = abs(idx - raw)
            if d < bestDistance { bestDistance = d; bestIndex = idx }
        }
        return bestIndex
    }
}

// MARK: - Bar map + notes export (shared by the player and the song options)

/// Bar boundaries of a song: which bar a time belongs to, and the number shown for it.
struct BarMap {
    let starts: [Double]
    let numberShift: Int

    init(beats: [Beat], numberShift: Int = 0) {
        self.starts = BeatTools.barLayout(beats).starts
        self.numberShift = numberShift
    }

    /// Index of the bar containing `time` (last bar start at or before it), -1 before the first bar.
    func index(at time: Double) -> Int {
        var lo = 0
        var hi = starts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if starts[mid] <= time + 0.02 { lo = mid + 1 } else { hi = mid }
        }
        return lo - 1
    }

    func number(forIndex index: Int) -> Int { index + 1 + numberShift }
}

enum NotesExport {
    /// Plain-text timecode list, e.g. "Bar 33 | 1:23.4 | Fill into the chorus".
    static func text(title: String, notes: [SongNote], map: BarMap) -> String {
        var lines = ["\(title) - practice notes"]
        for n in notes.sorted(by: { $0.time < $1.time }) {
            let idx = map.index(at: n.time)
            let bar = idx >= 0 ? "Bar \(map.number(forIndex: idx))" : "Intro"
            let minutes = Int(n.time) / 60
            let seconds = n.time - Double(minutes * 60)
            lines.append(String(format: "%@ | %ld:%04.1f | %@", bar, minutes, seconds, n.text))
        }
        return lines.joined(separator: "\n")
    }
}
