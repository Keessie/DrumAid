import Foundation

// Pure timing logic for the player (no AVFoundation), so it can be unit tested and mirrored in
// tools/playback_timing_reference.py. PlayerEngine does the audio plumbing around it.

/// Maps the host clock (seconds, from `mach_absolute_time`) to the position in the music and back.
/// `anchorHost` is the host time at which the music at `anchorPos` is AUDIBLE (the time-stretch latency is already in it).
/// The metronome and the position display both read this one clock, so they cannot disagree.
struct PlaybackClock: Equatable {
    var anchorHost: Double
    var anchorPos: Double
    var rate: Double

    init(anchorHost: Double = 0, anchorPos: Double = 0, rate: Double = 1) {
        self.anchorHost = anchorHost
        self.anchorPos = anchorPos
        self.rate = rate
    }

    /// Music position (seconds) that is audible at host time `host`. Not clamped: before the start it is below `anchorPos`.
    func position(atHost host: Double) -> Double {
        anchorPos + (host - anchorHost) * rate
    }

    /// Host time at which music position `pos` is audible.
    func host(forPosition pos: Double) -> Double {
        anchorHost + (pos - anchorPos) / rate
    }

    /// Continue the same timeline at a new playback rate (position stays continuous).
    /// Before the music is audible (`host < anchorHost`) only the rate changes: the audible start does not move.
    mutating func setRate(_ newRate: Double, atHost host: Double) {
        if host < anchorHost {
            rate = newRate
            return
        }
        anchorPos = position(atHost: host)
        anchorHost = host
        rate = newRate
    }

    /// The music turned out to be audible `seconds` later (positive) or earlier (negative) than this clock says.
    mutating func delayMusic(by seconds: Double) {
        anchorHost += seconds
    }
}

/// Finds where music really begins in decoded audio (first sample louder than a threshold).
enum OnsetFinder {
    /// -50 dBFS. Stem separation leaves some noise in silent parts, this stays well above it for real music.
    static let defaultThreshold: Float = 0.003

    /// Index of the first sample whose magnitude times `gain` is above `threshold`; nil when there is none.
    static func firstFrame(_ samples: UnsafePointer<Float>, count: Int, threshold: Float, gain: Float = 1) -> Int? {
        guard count > 0, gain > 0 else { return nil }
        let limit = threshold / gain
        for i in 0..<count where abs(samples[i]) > limit {
            return i
        }
        return nil
    }

    /// Convenience for arrays (tests).
    static func firstFrame(_ samples: [Float], threshold: Float, gain: Float = 1) -> Int? {
        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return nil }
            return firstFrame(base, count: buf.count, threshold: threshold, gain: gain)
        }
    }
}

/// How the player node's frame counter relates to real time while the stems play.
enum FrameDomain: Equatable {
    case media        // counter runs at the playback rate: counts frames of the music
    case output       // counter runs at 1x real time whatever the rate
    case ambiguous    // rate is about 1, so both readings agree
    case unknown      // not enough data, or something odd

    /// `ratio` = player seconds per real second, measured over some seconds.
    static func classify(ratio: Double, rate: Double) -> FrameDomain {
        if abs(rate - 1) < 0.05 {
            return abs(ratio - 1) < 0.05 ? .ambiguous : .unknown
        }
        if abs(ratio - rate) < 0.03 { return .media }
        if abs(ratio - 1) < 0.03 { return .output }
        return .unknown
    }
}

/// Least-squares slope of the player's rendered seconds against the host clock.
struct FrameRateEstimator {
    private var hosts: [Double] = []
    private var values: [Double] = []
    private let capacity = 240

    var count: Int { hosts.count }

    /// Host seconds covered by the samples.
    var span: Double {
        guard let a = hosts.first, let b = hosts.last else { return 0 }
        return b - a
    }

    mutating func reset() {
        hosts.removeAll(keepingCapacity: true)
        values.removeAll(keepingCapacity: true)
    }

    mutating func add(host: Double, seconds: Double) {
        hosts.append(host)
        values.append(seconds)
        if hosts.count > capacity {
            hosts.removeFirst()
            values.removeFirst()
        }
    }

    /// Player seconds per host second; nil with fewer than 4 samples or less than 1 s of data.
    var slope: Double? {
        let n = Double(hosts.count)
        guard hosts.count >= 4, span >= 1.0 else { return nil }
        let mx = hosts.reduce(0, +) / n
        let my = values.reduce(0, +) / n
        var sxy = 0.0
        var sxx = 0.0
        for i in 0..<hosts.count {
            let dx = hosts[i] - mx
            sxy += dx * (values[i] - my)
            sxx += dx * dx
        }
        return sxx > 0 ? sxy / sxx : nil
    }

    /// Parts per million by which the node clock runs fast (+) or slow (-) against the host clock.
    /// Only meaningful when the domain is known; `rate` is the playback rate during the window.
    static func driftPPM(ratio: Double, rate: Double, domain: FrameDomain) -> Double? {
        switch domain {
        case .media: return (ratio / rate - 1) * 1e6
        case .output, .ambiguous: return (ratio - 1) * 1e6
        case .unknown: return nil
        }
    }
}

/// A section repeat. The players run on one sample timeline that never wraps: first the stretch of the song from where playback
/// started up to the end of the section, then the section over and over (a looping buffer). `LoopMap` converts between that
/// timeline and positions in the song.
struct LoopMap: Equatable {
    var start: Double          // section start (song seconds)
    var end: Double            // section end
    var mediaStart: Double     // where playback started (< end)

    var length: Double { end - start }
    var firstLength: Double { end - mediaStart }

    /// Song position that is playing `tau` seconds (of music time) after playback started.
    func media(forTimeline tau: Double) -> Double {
        if tau < firstLength { return mediaStart + max(tau, 0) }
        let rel = (tau - firstLength).truncatingRemainder(dividingBy: length)
        return start + rel
    }

    /// The pieces of song time that make up timeline [a, b): (song from, song to, timeline at the piece's start).
    func pieces(timelineFrom a: Double, to b: Double) -> [(mediaFrom: Double, mediaTo: Double, timeline: Double)] {
        var out: [(mediaFrom: Double, mediaTo: Double, timeline: Double)] = []
        var tau = max(a, 0)
        guard length > 0 else { return out }
        while tau < b && out.count < 64 {
            if tau < firstLength {
                let stop = min(b, firstLength)
                out.append((mediaStart + tau, mediaStart + stop, tau))
                tau = stop
            } else {
                let rel = (tau - firstLength).truncatingRemainder(dividingBy: length)
                let stop = min(b, tau + (length - rel))
                out.append((start + rel, start + rel + (stop - tau), tau))
                tau = stop
            }
        }
        return out
    }
}

/// Queues events (metronome clicks, hit ticks) on the players' own sample timeline, a little ahead of what has been rendered.
/// An event at media time `t` goes to sample frame `(t - mediaStart) * sampleRate` of a player that was started together with the
/// stems, so it is processed exactly like the music (same mixer, same stretch unit) and cannot be offset from it.
/// Successive calls hand out every event exactly once: `scheduledUntil` (a media position) moves up by the look-ahead.
enum MediaSchedule {
    static let ahead = 0.4          // media seconds queued ahead of the render position
    static let margin = 0.08        // nothing is queued closer than this to the render position (it would arrive late)

    struct Plan: Equatable {
        var events: [(index: Int, frame: Int64)]
        var scheduledUntil: Double

        static func == (l: Plan, r: Plan) -> Bool {
            l.scheduledUntil == r.scheduledUntil && l.events.count == r.events.count
                && zip(l.events, r.events).allSatisfy { $0.index == $1.index && $0.frame == $1.frame }
        }
    }

    /// `time(i)` is the (ascending) media time of event i, offsets included. `initial` is the first call after the players were
    /// started (nothing has been rendered yet, so the margin does not apply).
    static func plan(count: Int, time: (Int) -> Double, mediaStart: Double, render: Double, scheduledUntil: Double,
                     initial: Bool, sampleRate: Double, loop: LoopMap? = nil) -> Plan {
        let horizon = (initial ? mediaStart : render) + ahead
        let from = max(scheduledUntil, initial ? mediaStart - 0.001 : render + margin)

        func lowerBound(_ value: Double) -> Int {
            var lo = 0
            var hi = count
            while lo < hi {
                let mid = (lo + hi) / 2
                if time(mid) < value { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }

        // inside a section repeat the timeline is not the song time: walk the pieces of song time that fill [from, horizon)
        if let loop = loop {
            var looped: [(index: Int, frame: Int64)] = []
            for piece in loop.pieces(timelineFrom: from - mediaStart, to: horizon - mediaStart) {
                var j = lowerBound(piece.mediaFrom)
                while j < count {
                    let t = time(j)
                    if t >= piece.mediaTo { break }
                    looped.append((j, Int64(((piece.timeline + (t - piece.mediaFrom)) * sampleRate).rounded())))
                    j += 1
                }
            }
            return Plan(events: looped, scheduledUntil: max(scheduledUntil, horizon))
        }

        var events: [(index: Int, frame: Int64)] = []
        var i = lowerBound(from)
        while i < count {
            let t = time(i)
            if t >= horizon { break }
            let frame = Int64(((t - mediaStart) * sampleRate).rounded())
            if frame >= 0 { events.append((i, frame)) }
            i += 1
        }
        return Plan(events: events, scheduledUntil: max(scheduledUntil, horizon))
    }
}

/// Short percussive sounds (metronome click, hit ticks) for the player that runs through the time-stretch unit. The unit stretches them
/// together with the music, so they are generated pre-compressed: at speed `rate` the source is `rate` times as long and decays
/// `1 / rate` times as fast, which after the stretch gives the same length and decay as at 100 %. The pitch is kept (the unit keeps it).
enum ClickSynth {
    static func frameCount(duration: Double, sampleRate: Double, rate: Double) -> Int {
        max(8, Int((duration * rate * sampleRate).rounded()))
    }

    static func decay(_ decay: Double, rate: Double) -> Double {
        decay / max(rate, 0.01)
    }

    static func samples(frequency: Double, duration: Double, decay: Double, amplitude: Double,
                        sampleRate: Double, rate: Double) -> [Float] {
        let count = frameCount(duration: duration, sampleRate: sampleRate, rate: rate)
        let k = ClickSynth.decay(decay, rate: rate)
        return (0..<count).map { i in
            let t = Double(i) / sampleRate
            return Float(sin(2.0 * Double.pi * frequency * t) * exp(-t * k) * amplitude)
        }
    }
}
