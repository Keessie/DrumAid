import Foundation

// Pure-Swift beat / downbeat / meter detector for a DRUM STEM (mono, 44.1 kHz).
// Mirrors tools/beat_reference.py step by step; keep the two in sync.
//
// Pipeline: band-wise spectral flux (kick / body / cymbals) at 100 fps
//   -> windowed autocorrelation + Viterbi = local tempo curve (follows tempo changes)
//   -> Ellis-style dynamic-programming beat tracking
//   -> per-beat features -> meter (3 / 4 / 5 / 7, or ternary 6/8-12/8) and downbeat phase.

struct BeatAnalysisResult {
    var beatTimes: [Double]
    var beatInBar: [Int]
    var beatsPerBar: Int
    var ternary: Bool
    var bpm: Double
    var phase: Int
    var doubled: Bool
}

enum BeatAnalyzer {
    // MARK: Constants (same names / values as the Python reference)

    static let sampleRate = 44_100.0
    static let hop = 441                       // 100 frames per second
    static let nfft = 2048
    static let fps = sampleRate / Double(hop)
    static let gamma = 100.0
    static let fluxLag = 2
    static let bandsHz: [(Double, Double)] = [(30, 150), (150, 1500), (1500, 9000)]
    static let bandWeights: [Double] = [1.0, 1.0, 0.6]
    static let bpmMin = 50.0
    static let bpmMax = 220.0
    static let priorBPM = 118.0
    static let priorSigmaOct = 0.6
    static let harmonic2 = 0.25
    static let doubleRatio = 0.55
    static let slowDoubleBPM = 66.0
    static let ternaryFourBPM = 105.0
    static let tempoWin = 800
    static let tempoHop = 200
    static let tempoSwitchPenalty = 6.0
    static let dpTightness = 100.0
    static let wFill = 1.5
    static let wReentry = 2.5
    static let wSection = 1.0

    // MARK: Entry point

    /// Returns nil when there is not enough rhythmic material (silence, < ~8 beats).
    static func analyze(samples: [Float], progress: ((Double) -> Void)? = nil) -> BeatAnalysisResult? {
        guard samples.count > Int(sampleRate * 4) else { return nil }

        let (o, flux) = onsetStrength(samples, progress: { progress?(0.6 * $0) })
        progress?(0.62)
        var period = localTempo(o)
        progress?(0.70)
        var path = refineAndTrim(trackBeats(o, period), o)
        progress?(0.80)
        guard path.count >= 8 else { return nil }

        var doubled = false
        let ratio = halfWayRatio(path, flux)
        var feats = beatFeatures(path, period, flux, o)
        let bpmNow = bpmOf(path)
        let looksTernary = isTernary(feats)
        let tooSlow = bpmNow < slowDoubleBPM && !looksTernary
        if (ratio > doubleRatio || tooSlow) && bpmNow * 2 <= bpmMax + 25 {
            period = period.map { $0 / 2.0 }
            path = refineAndTrim(trackBeats(o, period), o)
            guard path.count >= 8 else { return nil }
            doubled = true
            feats = beatFeatures(path, period, flux, o)
        }
        progress?(0.92)

        let act = beatActivity(path, o)
        let (m, ternary, phase) = estimateMeter(feats, act, bpmOf(path))

        let times = path.map { Double($0) / fps }
        let inBar = (0..<path.count).map { ((($0 - phase) % m) + m) % m }
        var diffs: [Double] = []
        for i in 1..<times.count { diffs.append(times[i] - times[i - 1]) }
        let bpm = 60.0 / max(median(diffs), 1e-6)
        progress?(1.0)
        return BeatAnalysisResult(beatTimes: times, beatInBar: inBar, beatsPerBar: m, ternary: ternary,
                                  bpm: bpm, phase: phase, doubled: doubled)
    }

    // MARK: Onset strength

    /// Returns (O normalised to mean 1, per-band flux [3][T]).
    static func onsetStrength(_ x: [Float], progress: ((Double) -> Void)?) -> ([Double], [[Double]]) {
        let n = x.count
        let frames = n / hop + 1
        let fft = FFT(n: nfft)

        var window = [Double](repeating: 0, count: nfft)
        var wsum = 0.0
        for i in 0..<nfft {
            window[i] = 0.5 - 0.5 * cos(2.0 * Double.pi * Double(i) / Double(nfft))
            wsum += window[i]
        }
        let norm = wsum / 2.0

        let binHz = sampleRate / Double(nfft)
        let bandBins: [(Int, Int)] = bandsHz.map { (Int(ceil($0.0 / binHz)), Int(ceil($0.1 / binHz))) }
        let kMax = (bandBins.map { $0.1 }.max() ?? 0)          // highest bin index we need (inclusive)

        let ringSize = fluxLag + 1
        var ring = [[Double]](repeating: [Double](repeating: 0, count: kMax + 1), count: ringSize)
        var flux = [[Double]](repeating: [Double](repeating: 0, count: frames), count: bandBins.count)
        var re = [Double](repeating: 0, count: nfft)
        var im = [Double](repeating: 0, count: nfft)

        for t in 0..<frames {
            let base = t * hop - nfft / 2
            for i in 0..<nfft {
                let idx = base + i
                re[i] = (idx >= 0 && idx < n) ? Double(x[idx]) * window[i] : 0
                im[i] = 0
            }
            re.withUnsafeMutableBufferPointer { r in
                im.withUnsafeMutableBufferPointer { m in
                    fft.transform(r.baseAddress!, m.baseAddress!)
                }
            }
            let slot = t % ringSize
            for k in 0...kMax {
                let mag = (re[k] * re[k] + im[k] * im[k]).squareRoot() / norm
                ring[slot][k] = log1p(gamma * mag)
            }
            if t >= fluxLag {
                let cur = ring[slot]
                let prev = ring[(t - fluxLag) % ringSize]
                for (b, bins) in bandBins.enumerated() {
                    var sum = 0.0
                    for k in bins.0..<bins.1 {
                        let pm = max(prev[k], max(prev[k - 1], prev[k + 1]))
                        let d = cur[k] - pm
                        if d > 0 { sum += d }
                    }
                    flux[b][t] = sum / Double(bins.1 - bins.0)
                }
            }
            if t % 500 == 0 { progress?(Double(t) / Double(frames)) }
        }

        // per-band scale: 95th percentile of the non-zero part
        for b in 0..<flux.count {
            let nz = flux[b].filter { $0 > 1e-6 }.sorted()
            var scale = 1.0
            if !nz.isEmpty {
                scale = nz[Int(0.95 * Double(nz.count - 1))]
            }
            scale = max(scale, 1e-6)
            for t in 0..<frames { flux[b][t] /= scale }
        }
        var o = [Double](repeating: 0, count: frames)
        for b in 0..<flux.count {
            let w = bandWeights[b]
            for t in 0..<frames { o[t] += w * flux[b][t] }
        }
        let mean = o.reduce(0, +) / Double(frames)
        let inv = 1.0 / max(mean, 1e-6)
        for t in 0..<frames { o[t] *= inv }
        return (o, flux)
    }

    // MARK: Local tempo

    /// Per-frame beat period in frames.
    static func localTempo(_ o: [Double]) -> [Double] {
        let frames = o.count
        let lagMin = Int(floor(60.0 * fps / bpmMax))
        let lagMax = Int(ceil(60.0 * fps / bpmMin))
        let lags = Array(lagMin...lagMax)
        let nLags = lags.count

        // high-pass: subtract moving average of 1 s (window [i-50, i+49] like numpy 'same')
        let k = Int(fps)
        var prefix = [Double](repeating: 0, count: frames + 1)
        for i in 0..<frames { prefix[i + 1] = prefix[i] + o[i] }
        var h = [Double](repeating: 0, count: frames)
        for i in 0..<frames {
            let lo = max(0, i - k / 2)
            let hi = min(frames - 1, i + (k - 1) / 2)
            let ma = (prefix[hi + 1] - prefix[lo]) / Double(k)
            h[i] = max(o[i] - ma, 0)
        }

        var centers: [Double] = []
        var rows: [[Double]] = []
        var start = 0
        while true {
            let end = min(start + tempoWin, frames)
            if end - start < tempoWin / 2 && !centers.isEmpty { break }
            let len = end - start
            // autocorrelation up to 2 * lagMax
            let acLen = 2 * lagMax + 1
            var ac = [Double](repeating: 0, count: acLen)
            h.withUnsafeBufferPointer { hp in
                let w = hp.baseAddress! + start
                var l = 1
                while l < min(acLen, len - 1) {
                    var dot = 0.0
                    for i in 0..<(len - l) { dot += w[i] * w[i + l] }
                    ac[l] = dot / Double(len - l)
                    l += 1
                }
            }
            var ac0 = 0.0
            for i in 0..<len { ac0 += h[start + i] * h[start + i] }
            ac0 = max(ac0 / Double(len), 1e-9)
            for l in 0..<acLen { ac[l] /= ac0 }

            var row = [Double](repeating: 0, count: nLags)
            for (i, l) in lags.enumerated() {
                var e = ac[l]
                if 2 * l < acLen { e += harmonic2 * ac[2 * l] }
                let bpm = 60.0 * fps / Double(l)
                let z = log2(bpm / priorBPM) / priorSigmaOct
                row[i] = e * exp(-0.5 * z * z)
            }
            rows.append(row)
            centers.append(Double(start + end) / 2.0)
            if end >= frames { break }
            start += tempoHop
        }

        var smax = 1e-9
        for r in rows { for v in r where v > smax { smax = v } }
        for w in 0..<rows.count { for i in 0..<nLags { rows[w][i] /= smax } }

        // Viterbi over lag index, penalty on |log2 change|
        let logl = lags.map { log2(Double($0)) }
        let wCount = rows.count
        var score = rows[0]
        var back = [[Int]](repeating: [Int](repeating: 0, count: nLags), count: wCount)
        for w in 1..<max(wCount, 1) {
            var next = [Double](repeating: 0, count: nLags)
            for to in 0..<nLags {
                var best = -Double.infinity
                var arg = 0
                for from in 0..<nLags {
                    let c = score[from] - tempoSwitchPenalty * abs(logl[to] - logl[from])
                    if c > best { best = c; arg = from }
                }
                back[w][to] = arg
                next[to] = rows[w][to] + best
            }
            score = next
        }
        var path = [Int](repeating: 0, count: wCount)
        var bestEnd = 0
        for i in 0..<nLags where score[i] > score[bestEnd] { bestEnd = i }
        path[wCount - 1] = bestEnd
        if wCount > 1 {
            for w in stride(from: wCount - 1, to: 0, by: -1) {
                path[w - 1] = back[w][path[w]]
            }
        }

        // parabolic refinement of the chosen lag
        var period = [Double](repeating: 0, count: wCount)
        for w in 0..<wCount {
            let i = path[w]
            var p = Double(lags[i])
            if i > 0 && i < nLags - 1 {
                let a = rows[w][i - 1], b = rows[w][i], c = rows[w][i + 1]
                let den = a - 2 * b + c
                if abs(den) > 1e-12 { p += 0.5 * (a - c) / den }
            }
            period[w] = p
        }
        return interpolate(frames: frames, xs: centers, ys: period)
    }

    private static func interpolate(frames: Int, xs: [Double], ys: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: frames)
        if xs.count == 1 {
            return [Double](repeating: ys[0], count: frames)
        }
        var j = 0
        for t in 0..<frames {
            let x = Double(t)
            if x <= xs[0] { out[t] = ys[0]; continue }
            if x >= xs[xs.count - 1] { out[t] = ys[ys.count - 1]; continue }
            while j + 1 < xs.count - 1 && xs[j + 1] <= x { j += 1 }
            let f = (x - xs[j]) / (xs[j + 1] - xs[j])
            out[t] = ys[j] + f * (ys[j + 1] - ys[j])
        }
        return out
    }

    // MARK: Beat tracking (dynamic programming)

    static func trackBeats(_ o: [Double], _ period: [Double]) -> [Int] {
        let frames = o.count
        let mean = o.reduce(0, +) / Double(frames)
        var varSum = 0.0
        for v in o { varSum += (v - mean) * (v - mean) }
        let std = max((varSum / Double(frames)).squareRoot(), 1e-6)

        var c = [Double](repeating: 0, count: frames)
        var back = [Int](repeating: -1, count: frames)
        for t in 0..<frames {
            let p = period[t]
            let lo = max(0, t - Int((2.0 * p).rounded()))
            let hi = t - Int((0.5 * p).rounded())
            var best = 0.0
            var arg = -1
            if hi >= lo {
                for tau in lo...hi {
                    let r = log(Double(t - tau) / p)
                    let sc = c[tau] - dpTightness * r * r
                    if sc > best { best = sc; arg = tau }
                }
            }
            c[t] = o[t] / std + best
            back[t] = arg
        }
        let tail = max(0, frames - 1 - Int(period[frames - 1].rounded()))
        var t = tail
        for i in tail..<frames where c[i] > c[t] { t = i }
        var path: [Int] = []
        while t >= 0 {
            path.append(t)
            t = back[t]
        }
        path.reverse()
        return path
    }

    /// Drop leading / trailing beats that sit in silence.
    static func refineAndTrim(_ path: [Int], _ o: [Double]) -> [Int] {
        if path.count < 4 { return path }
        let strength: [Double] = path.map { p in
            var m = 0.0
            let lo = max(0, p - 4)
            let hi = min(o.count - 1, p + 4)
            if hi >= lo { for i in lo...hi where o[i] > m { m = o[i] } }
            return m
        }
        let thr = 0.25 * median(strength)
        var first = -1
        var last = -1
        for (i, s) in strength.enumerated() where s >= thr {
            if first < 0 { first = i }
            last = i
        }
        if first < 0 { return path }
        return Array(path[first...last])
    }

    // MARK: Beat features / meter

    private static func peak(_ arr: [Double], _ centre: Double, _ half: Double) -> Double {
        var lo = Int((centre - half).rounded())
        var hi = Int((centre + half).rounded()) + 1
        lo = max(lo, 0)
        hi = min(hi, arr.count)
        guard hi > lo else { return 0 }
        var m = arr[lo]
        for i in lo..<hi where arr[i] > m { m = arr[i] }
        return m
    }

    /// Per beat: [low, mid, high] on the beat + O at 1/2, 1/3, 2/3 of the following interval.
    static func beatFeatures(_ path: [Int], _ period: [Double], _ flux: [[Double]], _ o: [Double]) -> [[Double]] {
        var feats: [[Double]] = []
        for (i, p) in path.enumerated() {
            var per = period[min(p, period.count - 1)]
            if i + 1 < path.count { per = Double(path[i + 1] - p) }
            let half = 0.10 * per
            var row: [Double] = []
            for b in 0..<3 { row.append(peak(flux[b], Double(p), half)) }
            for f in [1.0 / 2.0, 1.0 / 3.0, 2.0 / 3.0] {
                row.append(peak(o, Double(p) + f * per, 0.05 * per))
            }
            feats.append(row)
        }
        return feats
    }

    /// Energy (kick + body bands) half-way between tracked beats relative to on the beat.
    static func halfWayRatio(_ path: [Int], _ flux: [[Double]]) -> Double {
        if path.count < 8 { return 0 }
        let lm = zip(flux[0], flux[1]).map { $0 + $1 }
        var on = 0.0
        var half = 0.0
        let count = path.count - 1
        for i in 0..<count {
            let per = Double(path[i + 1] - path[i])
            on += peak(lm, Double(path[i]), 0.1 * per)
            half += peak(lm, Double(path[i]) + 0.5 * per, 0.07 * per)
        }
        return (half / Double(count)) / (on / Double(count) + 1e-9)
    }

    /// Summed onset strength inside each beat interval (fills = high, breaks ~ 0).
    static func beatActivity(_ path: [Int], _ o: [Double]) -> [Double] {
        var a: [Double] = []
        for i in 0..<path.count {
            let start = path[i]
            let end: Int
            if i + 1 < path.count {
                end = path[i + 1]
            } else {
                end = start + (i > 0 ? path[i] - path[i - 1] : 50)
            }
            let hi = min(max(end, start + 1), o.count)
            var s = 0.0
            if start < hi { for k in start..<hi { s += o[k] } }
            a.append(s)
        }
        return a
    }

    private static func isTernary(_ f: [[Double]]) -> Bool {
        let n = Double(f.count)
        var a = 0.0, b = 0.0, c = 0.0, on = 0.0
        for row in f {
            a += row[3]; b += row[4]; c += row[5]
            on += row[0] + row[1] + row[2]
        }
        a /= n; b /= n; c /= n
        let onMean = on / (3.0 * n) + 1e-9
        let subT = 0.5 * (b + c)
        return subT > 1.2 * a && subT > 0.15 * onMean
    }

    private static func zScores(_ f: [[Double]]) -> [[Double]] {
        let n = f.count
        let cols = f[0].count
        var z = f
        for c in 0..<cols {
            var mean = 0.0
            for r in 0..<n { mean += f[r][c] }
            mean /= Double(n)
            var v = 0.0
            for r in 0..<n { v += (f[r][c] - mean) * (f[r][c] - mean) }
            let std = (v / Double(n)).squareRoot()
            for r in 0..<n { z[r][c] = (f[r][c] - mean) / (std + 1e-9) }
        }
        return z
    }

    /// Per-beat 'downbeat-ness' from drum evidence only.
    static func downbeatCue(_ f: [[Double]], _ act: [Double], _ m: Int) -> [Double] {
        let z = zScores(f)
        let n = f.count
        var d = [Double](repeating: 0, count: n)
        for i in 0..<n { d[i] = z[i][0] + 0.5 * (z[i][0] + z[i][1] + z[i][2]) }

        let med = median(act)
        let mad = 1.4826 * median(act.map { abs($0 - med) }) + 1e-9
        let az: [Double] = act.map { min(max(($0 - med) / mad, 0), 4) / 4 }
        var fillPrev = [Double](repeating: 0, count: n)
        if n > 1 { for i in 1..<n { fillPrev[i] = az[i - 1] } }
        let silent = act.map { $0 < 0.15 * med }
        var reentry = [Double](repeating: 0, count: n)
        if n > 2 {
            for i in 2..<n where silent[i - 1] && silent[i - 2] && !silent[i] { reentry[i] = 1 }
        }
        var sz = [Double](repeating: 0, count: n)
        if n - m > m {
            for i in m..<(n - m) {
                var after = 0.0
                var before = 0.0
                for k in 0..<m { after += act[i + k]; before += act[i - m + k] }
                let sect = abs(after / Double(m) - before / Double(m))
                sz[i] = min(max(sect / (med + 1e-9), 0), 1)
            }
        }
        for i in 0..<n {
            d[i] += wFill * fillPrev[i] + wReentry * reentry[i] + wSection * sz[i]
        }
        return d
    }

    /// Returns (beats per bar, ternary, downbeat phase).
    static func estimateMeter(_ f: [[Double]], _ act: [Double], _ bpm: Double) -> (Int, Bool, Int) {
        let n = f.count
        let ternary = isTernary(f)
        let z = zScores(f)

        func sim(_ lag: Int) -> Double {
            if n - lag < 4 { return 0 }
            var total = 0.0
            for i in 0..<(n - lag) {
                var num = 0.0, aa = 0.0, bb = 0.0
                for c in 0..<z[i].count {
                    let x = z[i][c], y = z[i + lag][c]
                    num += x * y; aa += x * x; bb += y * y
                }
                total += num / ((aa * bb).squareRoot() + 1e-9)
            }
            return total / Double(n - lag)
        }

        var m: Int
        if ternary {
            m = bpm >= ternaryFourBPM ? 4 : 2
            if sim(3) > max(sim(2), sim(4)) + 0.2 { m = 3 }
        } else {
            let cands: [(Int, Double)] = [(4, 1.0), (3, 0.85), (5, 0.6), (7, 0.55)]
            var bestScore = -Double.infinity
            m = 4
            for (cand, prior) in cands {
                let s = prior * max(sim(cand), 0)
                if s > bestScore { bestScore = s; m = cand }
            }
        }

        let d = downbeatCue(f, act, m)
        var phase = 0
        var bestPhase = -Double.infinity
        for ph in 0..<m {
            var sum = 0.0
            var count = 0
            var i = ph
            while i < d.count { sum += d[i]; count += 1; i += m }
            let mean = count > 0 ? sum / Double(count) : -1e9
            if mean > bestPhase { bestPhase = mean; phase = ph }
        }
        return (m, ternary, phase)
    }

    // MARK: Small helpers

    private static func bpmOf(_ path: [Int]) -> Double {
        guard path.count > 1 else { return 0 }
        var diffs: [Double] = []
        for i in 1..<path.count { diffs.append(Double(path[i] - path[i - 1])) }
        return 60.0 * fps / max(median(diffs), 1e-6)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        let mid = s.count / 2
        return s.count % 2 == 1 ? s[mid] : 0.5 * (s[mid - 1] + s[mid])
    }
}

// MARK: - FFT (iterative radix-2, in place)

final class FFT {
    let n: Int
    private let rev: [Int]
    private let cosT: [Double]
    private let sinT: [Double]

    init(n: Int) {
        precondition(n > 1 && (n & (n - 1)) == 0, "FFT size must be a power of two")
        var bits = 0
        while (1 << bits) < n { bits += 1 }
        var reversed = [Int](repeating: 0, count: n)
        for i in 0..<n {
            var r = 0
            var x = i
            for _ in 0..<bits {
                r = (r << 1) | (x & 1)
                x >>= 1
            }
            reversed[i] = r
        }
        self.n = n
        self.rev = reversed
        self.cosT = (0..<(n / 2)).map { cos(2.0 * Double.pi * Double($0) / Double(n)) }
        self.sinT = (0..<(n / 2)).map { -sin(2.0 * Double.pi * Double($0) / Double(n)) }
    }

    /// Forward transform, in place.
    func transform(_ re: UnsafeMutablePointer<Double>, _ im: UnsafeMutablePointer<Double>) {
        for i in 0..<n {
            let j = rev[i]
            if j > i {
                let tr = re[i]; re[i] = re[j]; re[j] = tr
                let ti = im[i]; im[i] = im[j]; im[j] = ti
            }
        }
        var size = 2
        while size <= n {
            let half = size / 2
            let step = n / size
            var start = 0
            while start < n {
                var k = 0
                for j in start..<(start + half) {
                    let wr = cosT[k]
                    let wi = sinT[k]
                    let tr = re[j + half] * wr - im[j + half] * wi
                    let ti = re[j + half] * wi + im[j + half] * wr
                    re[j + half] = re[j] - tr
                    im[j + half] = im[j] - ti
                    re[j] += tr
                    im[j] += ti
                    k += step
                }
                start += size
            }
            size <<= 1
        }
    }
}
