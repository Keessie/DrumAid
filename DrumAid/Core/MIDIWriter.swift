import Foundation

/// Writes drum hits as a Standard MIDI File (format 0, channel 10, General MIDI drum notes) with a tempo map that
/// follows the detected beats, so the notes land on the bar grid of a DAW. Mirrors tools/midi_reference.py.
enum MIDIWriter {
    static let ppq = 480

    static func drumFile(hits: [DrumHit], beats beatList: [Beat], beatsPerBar: Int, ternary: Bool,
                         fallbackBPM: Double = 120) -> Data {
        let m = max(1, beatsPerBar)
        let beatTicks = ternary ? ppq * 3 / 2 : ppq
        let maxT = hits.map { $0.time }.max() ?? 0

        var beats = beatList
        if beats.count < 2 {
            let iv = 60.0 / max(fallbackBPM, 20)
            let n = Int((maxT / iv).rounded(.up)) + 2
            beats = (0...n).map { Beat(time: Double($0) * iv, beatInBar: $0 % m) }
        }
        let times = beats.map { $0.time }
        let d0 = beats.firstIndex(where: { $0.beatInBar == 0 }) ?? 0
        let iv0 = times[1] - times[0]
        let tMin = hits.map { $0.time }.min() ?? times[0]
        var lead = Int((max(0.0, times[0] - tMin) / iv0).rounded(.up))
        while (d0 + lead) % m != 0 { lead += 1 }

        func toTick(_ t: Double) -> Double {
            if t <= times[0] {
                return (Double(lead) + (t - times[0]) / iv0) * Double(beatTicks)
            }
            if t >= times[times.count - 1] {
                let ivn = times[times.count - 1] - times[times.count - 2]
                return (Double(lead + times.count - 1) + (t - times[times.count - 1]) / ivn) * Double(beatTicks)
            }
            var lo = 0
            var hi = times.count - 1
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if times[mid] <= t { lo = mid } else { hi = mid }
            }
            let frac = (t - times[lo]) / (times[lo + 1] - times[lo])
            return (Double(lead + lo) + frac) * Double(beatTicks)
        }
        func rnd(_ x: Double) -> Int { Int((x + 0.5).rounded(.down)) }

        struct Event {
            let tick: Int
            let priority: Int
            let order: Int
            let bytes: [UInt8]
        }
        var events: [Event] = []
        func add(_ tick: Int, _ priority: Int, _ bytes: [UInt8]) {
            events.append(Event(tick: tick, priority: priority, order: events.count, bytes: bytes))
        }

        let nn = ternary ? m * 3 : m
        let dd = ternary ? 3 : 2
        add(0, 0, [0xFF, 0x58, 0x04, UInt8(nn), UInt8(dd), 24, 8])

        func tempoBytes(_ interval: Double) -> [UInt8] {
            var us = rnd(interval / (Double(beatTicks) / Double(ppq)) * 1e6)
            us = min(max(us, 200_000), 3_000_000)
            return [0xFF, 0x51, 0x03, UInt8((us >> 16) & 0xFF), UInt8((us >> 8) & 0xFF), UInt8(us & 0xFF)]
        }
        if lead > 0 { add(0, 1, tempoBytes(iv0)) }
        for i in 0..<times.count {
            let interval = i + 1 < times.count ? times[i + 1] - times[i] : times[i] - times[i - 1]
            add((lead + i) * beatTicks, 1, tempoBytes(interval))
        }

        for h in hits {
            let tick = max(0, rnd(toTick(h.time)))
            let vel = min(127, max(1, rnd(40.0 + 87.0 * min(max(h.strength, 0), 1))))
            let note = UInt8(DrumClass.midiNotes[min(max(h.cls, 0), 4)])
            add(tick, 3, [0x99, note, UInt8(vel)])
            add(tick + ppq / 8, 2, [0x89, note, 0])
        }

        events.sort { ($0.tick, $0.priority, $0.order) < ($1.tick, $1.priority, $1.order) }

        func vlq(_ value: Int) -> [UInt8] {
            var n = value
            var out: [UInt8] = [UInt8(n & 0x7F)]
            n >>= 7
            while n > 0 {
                out.append(UInt8((n & 0x7F) | 0x80))
                n >>= 7
            }
            return out.reversed()
        }

        var track: [UInt8] = []
        var last = 0
        for e in events {
            track += vlq(e.tick - last)
            track += e.bytes
            last = e.tick
        }
        track += vlq(0)
        track += [0xFF, 0x2F, 0x00]

        func be32(_ v: Int) -> [UInt8] { [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        func be16(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }

        var file: [UInt8] = Array("MThd".utf8)
        file += be32(6) + be16(0) + be16(1) + be16(ppq)
        file += Array("MTrk".utf8)
        file += be32(track.count)
        file += track
        return Data(file)
    }
}
