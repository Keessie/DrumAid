import Foundation

// Pure-Swift parts of the ADTOF drum transcription pipeline. Mirrors tools/adtof_reference.py, which is verified
// against the ADTOF-PyTorch package (features within 5e-7, identical peak picking).
//
//   audio (mono, 44.1 kHz) -> STFT 2048 / hop 441 / symmetric Hann -> 84-band log filterbank -> log10(1 + x)
//   -> Core ML model (fixed number of frames per call) -> class activations at 100 fps -> peak picking -> hits

/// One transcribed drum hit.
struct DrumHit: Codable, Equatable {
    var time: Double
    /// 0 kick, 1 snare, 2 toms, 3 hi-hat, 4 cymbals
    var cls: Int
    /// 0...1, the peak activation above its recent average (used for MIDI velocity and display)
    var strength: Double
}

enum DrumClass {
    static let names = ["kick", "snare", "toms", "hi-hat", "cymbals"]
    static let shortNames = ["BD", "SD", "TT", "HH", "CY"]   // BD = bass drum (was "KD" before v20)
    static let midiNotes = [35, 38, 47, 42, 49]
}

enum DrumTranscriber {
    static let sampleRate = 44_100.0
    static let hop = 441
    static let nfft = 2048
    static let fps = 100.0
    static let classCount = 5
    static let thresholds: [Double] = [0.22, 0.24, 0.32, 0.22, 0.30]

    // MARK: Filterbank

    /// Triangular filters over the FFT bins (12 per octave, 20 Hz ... 20 kHz), stored sparsely.
    struct Filterbank {
        let starts: [Int]
        let weights: [[Float]]
        var count: Int { starts.count }
    }

    static let filterbank: Filterbank = makeFilterbank()

    static func makeFilterbank() -> Filterbank {
        var freqs: [Double] = []
        var f = 20.0
        let factor = pow(2.0, 1.0 / 12.0)
        while f <= 20_000.0 * (1.0 + 1e-12) {
            freqs.append(f)
            f *= factor
        }
        let nBins = nfft / 2
        let binHz = sampleRate / Double(nfft)

        var bins: [Int] = []
        var last = -1
        for fr in freqs {
            var best = 0
            var bestDist = abs(0.0 - fr)
            for k in 1..<nBins {
                let d = abs(Double(k) * binHz - fr)
                if d < bestDist { bestDist = d; best = k }
            }
            if best > last {
                bins.append(best)
                last = best
            }
        }

        var starts: [Int] = []
        var weights: [[Float]] = []
        for i in 0..<(bins.count - 2) {
            let left = bins[i], centre = bins[i + 1], right = bins[i + 2]
            if right - left < 2 {
                starts.append(left)
                weights.append([1.0])
                continue
            }
            let end = min(right, nBins)
            var row = [Float](repeating: 0, count: max(end - left, centre - left + 1))
            if centre > left {
                for b in left..<centre { row[b - left] = Float(b - left) / Float(centre - left) }
            }
            row[centre - left] = 1.0
            if right > centre + 1 {
                for b in (centre + 1)..<end { row[b - left] = Float(right - b) / Float(right - centre) }
            }
            let sum = row.reduce(0, +)
            let norm = sum == 0 ? 1 : sum
            starts.append(left)
            weights.append(row.map { $0 / norm })
        }
        return Filterbank(starts: starts, weights: weights)
    }

    // MARK: Front-end

    /// Returns a flat [frames * bins] matrix (row = frame) and the number of frames.
    static func features(_ x: [Float], progress: ((Double) -> Void)? = nil) -> (data: [Float], frames: Int) {
        let n = x.count
        let frames = 1 + n / hop
        let fb = filterbank
        let bins = fb.count
        let fft = FFT(n: nfft)

        var window = [Double](repeating: 0, count: nfft)
        for i in 0..<nfft {
            window[i] = 0.5 - 0.5 * cos(2.0 * Double.pi * Double(i) / Double(nfft - 1))   // symmetric Hann (np.hanning)
        }

        var out = [Float](repeating: 0, count: frames * bins)
        var re = [Double](repeating: 0, count: nfft)
        var im = [Double](repeating: 0, count: nfft)
        var mag = [Double](repeating: 0, count: nfft / 2)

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
            for k in 0..<(nfft / 2) {
                mag[k] = (re[k] * re[k] + im[k] * im[k]).squareRoot()
            }
            for r in 0..<bins {
                let s = fb.starts[r]
                let w = fb.weights[r]
                var acc = 0.0
                for j in 0..<w.count { acc += Double(w[j]) * mag[s + j] }
                out[t * bins + r] = Float(log10(1.0 + acc))
            }
            if t % 500 == 0 { progress?(Double(t) / Double(frames)) }
        }
        return (out, frames)
    }

    // MARK: Chunked inference

    /// Runs `run` on fixed-length windows (50 % overlap, triangular weights) and merges the results.
    /// `run` receives a flat [chunk * bins] window and returns a flat [chunk * classCount] result.
    static func chunked(features: [Float], frames: Int, bins: Int, chunk: Int,
                        progress: ((Double) -> Void)? = nil,
                        run: ([Float]) throws -> [Float]) rethrows -> [Float] {
        let hopFrames = chunk / 2
        var acc = [Double](repeating: 0, count: frames * classCount)
        var wsum = [Double](repeating: 0, count: frames)
        var weight = [Double](repeating: 0, count: chunk)
        for j in 0..<chunk {
            weight[j] = max(1.0 - abs((Double(j) + 0.5) / Double(chunk) * 2.0 - 1.0), 0.02)
        }
        var window = [Float](repeating: 0, count: chunk * bins)
        var start = 0
        while true {
            let n = min(chunk, frames - start)
            for i in 0..<window.count { window[i] = 0 }
            for i in 0..<(n * bins) { window[i] = features[start * bins + i] }
            let y = try run(window)
            for t in 0..<n {
                let w = weight[t]
                for c in 0..<classCount {
                    acc[(start + t) * classCount + c] += Double(y[t * classCount + c]) * w
                }
                wsum[start + t] += w
            }
            progress?(Double(min(start + chunk, frames)) / Double(frames))
            if start + chunk >= frames { break }
            start += hopFrames
        }
        var out = [Float](repeating: 0, count: frames * classCount)
        for t in 0..<frames {
            for c in 0..<classCount {
                out[t * classCount + c] = Float(acc[t * classCount + c] / wsum[t])
            }
        }
        return out
    }

    // MARK: Peak picking (port of ADTOF-PyTorch's NotePeakPickingProcessor)

    /// Picks onsets in one activation curve. Returns frame indices and rectified peak values.
    static func pick(_ activation: [Float], threshold: Double,
                     preAvg: Double = 0.1, postAvg: Double = 0.01,
                     preMax: Double = 0.02, postMax: Double = 0.01,
                     combine: Double = 0.02) -> [(frame: Int, value: Double)] {
        let n = activation.count
        guard n > 0 else { return [] }
        let pa = Int((preAvg * fps).rounded())
        let qa = Int((postAvg * fps).rounded())
        let k = pa + 1 + qa

        // trailing/leading moving average with edge padding
        var padded = [Double](repeating: 0, count: n + pa + qa)
        for i in 0..<padded.count {
            let src = min(max(i - pa, 0), n - 1)
            padded[i] = Double(activation[src])
        }
        var prefix = [Double](repeating: 0, count: padded.count + 1)
        for i in 0..<padded.count { prefix[i + 1] = prefix[i] + padded[i] }
        var proc = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let avg = (prefix[i + k] - prefix[i]) / Double(k)
            proc[i] = max(0.0, Double(activation[i]) - avg)
        }

        let pm = Int((preMax * fps).rounded())
        let qm = Int((postMax * fps).rounded())
        var peaks: [Int] = []
        for i in 0..<n {
            var wmax = -Double.infinity
            for j in (i - pm)...(i + qm) {
                let v = proc[min(max(j, 0), n - 1)]
                if v > wmax { wmax = v }
            }
            if proc[i] >= wmax && proc[i] >= threshold { peaks.append(i) }
        }
        guard !peaks.isEmpty else { return [] }

        let comb = max(1, Int((combine * fps).rounded()))
        var kept: [Int] = []
        var group = [peaks[0]]
        func best(_ g: [Int]) -> Int {
            var b = g[0]
            for i in g where proc[i] > proc[b] { b = i }
            return b
        }
        for idx in peaks.dropFirst() {
            if idx - group[group.count - 1] <= comb {
                group.append(idx)
            } else {
                kept.append(best(group))
                group = [idx]
            }
        }
        kept.append(best(group))
        return kept.map { ($0, proc[$0]) }
    }

    /// activations: flat [frames * classCount]. Returns hits sorted by time.
    static func pickAll(activations: [Float], frames: Int, thresholds: [Double] = DrumTranscriber.thresholds) -> [DrumHit] {
        var hits: [DrumHit] = []
        for c in 0..<classCount {
            var curve = [Float](repeating: 0, count: frames)
            for t in 0..<frames { curve[t] = activations[t * classCount + c] }
            for p in pick(curve, threshold: thresholds[c]) {
                hits.append(DrumHit(time: Double(p.frame) / fps, cls: c, strength: min(max(p.value, 0), 1)))
            }
        }
        hits.sort { ($0.time, $0.cls) < ($1.time, $1.cls) }
        return hits
    }

    /// Hits per second in `binSeconds` bins, smoothed, scaled so ordinary dense playing is ~1. Used by the density timeline.
    static func density(hits: [DrumHit], duration: Double, binSeconds: Double = 0.5) -> [Float] {
        guard duration > 0 else { return [] }
        let bins = max(1, Int((duration / binSeconds).rounded(.up)))
        var counts = [Double](repeating: 0, count: bins)
        for h in hits {
            let b = min(bins - 1, max(0, Int(h.time / binSeconds)))
            counts[b] += 1
        }
        var smooth = counts
        for i in 0..<bins {
            let a = counts[max(i - 1, 0)], b = counts[i], c = counts[min(i + 1, bins - 1)]
            smooth[i] = 0.25 * a + 0.5 * b + 0.25 * c
        }
        let sorted = smooth.sorted()
        let ref = max(sorted[min(bins - 1, Int(0.95 * Double(bins - 1)))], 1e-6)
        return smooth.map { Float(min($0 / ref, 1.25)) }
    }
}
