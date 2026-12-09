import XCTest

/// Verifies the Swift beat detector against (a) synthetic ground truth and (b) the Python reference
/// implementation (tools/beat_reference.py) on the same audio. Run with: ./build.sh test
final class BeatAnalyzerTests: XCTestCase {

    // MARK: Test data

    struct Track: Decodable {
        let name: String
        let file: String
        let beatsPerBar: Int
        let ternary: Bool
        let truthBeats: [Double]
        let truthDownbeats: [Double]
        let refBeats: [Double]
        let refBeatInBar: [Int]
        let refBeatsPerBar: Int
        let refTernary: Bool
    }

    struct Expected: Decodable {
        let tracks: [Track]
    }

    private func testDataURL(_ name: String) throws -> URL {
        let bundle = Bundle(for: BeatAnalyzerTests.self)
        guard let url = bundle.url(forResource: name, withExtension: nil, subdirectory: "TestData") else {
            throw NSError(domain: "tests", code: 1, userInfo: [NSLocalizedDescriptionKey: "missing TestData/\(name)"])
        }
        return url
    }

    /// Minimal RIFF/WAVE reader: 16-bit PCM mono.
    private func loadWAV(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        func u32(_ o: Int) -> Int { Int(data[o]) | Int(data[o + 1]) << 8 | Int(data[o + 2]) << 16 | Int(data[o + 3]) << 24 }
        var pos = 12
        while pos + 8 <= data.count {
            let id = String(decoding: data[pos..<pos + 4], as: UTF8.self)
            let size = u32(pos + 4)
            if id == "data" {
                let count = size / 2
                var out = [Float](repeating: 0, count: count)
                for i in 0..<count {
                    let lo = Int(data[pos + 8 + 2 * i])
                    let hi = Int(data[pos + 9 + 2 * i])
                    var v = lo | (hi << 8)
                    if v >= 32768 { v -= 65536 }
                    out[i] = Float(v) / 32768.0
                }
                return out
            }
            pos += 8 + size + (size % 2)
        }
        throw NSError(domain: "tests", code: 2, userInfo: [NSLocalizedDescriptionKey: "no data chunk"])
    }

    private func fMeasure(_ est: [Double], _ ref: [Double], tolerance: Double = 0.07) -> Double {
        var used = [Bool](repeating: false, count: ref.count)
        var tp = 0
        for e in est {
            var bestJ = -1
            var bestD = Double.infinity
            for (j, r) in ref.enumerated() where abs(r - e) < bestD {
                bestD = abs(r - e)
                bestJ = j
            }
            if bestJ >= 0, bestD <= tolerance, !used[bestJ] {
                used[bestJ] = true
                tp += 1
            }
        }
        let p = est.isEmpty ? 0 : Double(tp) / Double(est.count)
        let r = ref.isEmpty ? 0 : Double(tp) / Double(ref.count)
        return p + r == 0 ? 0 : 2 * p * r / (p + r)
    }

    // MARK: Beat detector

    func testSyntheticTracksAgainstTruthAndReference() throws {
        let expected = try JSONDecoder().decode(Expected.self, from: Data(contentsOf: testDataURL("expected.json")))
        XCTAssertFalse(expected.tracks.isEmpty)

        for track in expected.tracks {
            let samples = try loadWAV(testDataURL(track.file))
            let start = Date()
            guard let result = BeatAnalyzer.analyze(samples: samples) else {
                XCTFail("\(track.name): analyzer returned nil")
                continue
            }
            let elapsed = Date().timeIntervalSince(start)

            // 1. beats vs ground truth
            let beatF = fMeasure(result.beatTimes, track.truthBeats)
            XCTAssertGreaterThanOrEqual(beatF, 0.95, "\(track.name): beat F-measure \(beatF)")

            // 2. meter
            XCTAssertEqual(result.beatsPerBar, track.beatsPerBar, "\(track.name): beats per bar")
            XCTAssertEqual(result.ternary, track.ternary, "\(track.name): ternary flag")

            // 3. downbeats vs ground truth
            let downbeats = zip(result.beatTimes, result.beatInBar).filter { $0.1 == 0 }.map { $0.0 }
            let downF = fMeasure(downbeats, track.truthDownbeats)
            XCTAssertGreaterThanOrEqual(downF, 0.9, "\(track.name): downbeat F-measure \(downF)")

            // 4. same beats as the Python reference (cross-implementation check)
            let agree = fMeasure(result.beatTimes, track.refBeats, tolerance: 0.02)
            XCTAssertGreaterThanOrEqual(agree, 0.95, "\(track.name): agreement with Python reference \(agree)")
            XCTAssertEqual(result.beatsPerBar, track.refBeatsPerBar, "\(track.name): reference meter")
            XCTAssertEqual(result.ternary, track.refTernary, "\(track.name): reference ternary")

            print(String(format: "[BeatAnalyzerTests] %@: beatF %.3f downF %.3f agree %.3f  %.1f BPM  %ld/%@  %.2f s",
                         track.name, beatF, downF, agree, result.bpm, result.beatsPerBar,
                         result.ternary ? "ternary" : "binary", elapsed))
        }
    }

    func testSilenceReturnsNil() {
        let silence = [Float](repeating: 0, count: 44_100 * 10)
        XCTAssertNil(BeatAnalyzer.analyze(samples: silence))
    }

    // MARK: FFT

    func testFFTMatchesNaiveDFT() {
        let n = 64
        var re = (0..<n).map { sin(Double($0) * 0.37) + 0.3 * cos(Double($0) * 1.9) + Double($0 % 5) * 0.1 }
        var im = [Double](repeating: 0, count: n)
        let input = re
        // naive DFT
        var expRe = [Double](repeating: 0, count: n)
        var expIm = [Double](repeating: 0, count: n)
        for k in 0..<n {
            for t in 0..<n {
                let a = -2.0 * Double.pi * Double(k * t) / Double(n)
                expRe[k] += input[t] * cos(a)
                expIm[k] += input[t] * sin(a)
            }
        }
        let fft = FFT(n: n)
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { m in
                fft.transform(r.baseAddress!, m.baseAddress!)
            }
        }
        for k in 0..<n {
            XCTAssertEqual(re[k], expRe[k], accuracy: 1e-9)
            XCTAssertEqual(im[k], expIm[k], accuracy: 1e-9)
        }
    }

    // MARK: Beat tools

    func testBeatGridLabelsAndOffset() {
        let beats = BeatGrid.make(bpm: 120, offset: 1.3, beatsPerBar: 4, duration: 5.0)
        XCTAssertEqual(beats.first!.time, 0.3, accuracy: 1e-9)       // first beat at/after t = 0
        XCTAssertEqual(beats.first!.beatInBar, 2)                     // 1.3 is beat 0, so 0.3 is two beats earlier
        XCTAssertEqual(beats.first(where: { $0.beatInBar == 0 })!.time, 1.3, accuracy: 1e-9)
    }

    func testRelabelAndShift() {
        let beats = (0..<12).map { Beat(time: Double($0) * 0.5, beatInBar: 0) }
        let a = BeatTools.relabel(beats, beatsPerBar: 4, downbeatIndex: 3)
        XCTAssertEqual(a.map { $0.beatInBar }, [1, 2, 3, 0, 1, 2, 3, 0, 1, 2, 3, 0])
        XCTAssertEqual(BeatTools.downbeatIndex(a), 3)
        XCTAssertEqual(BeatTools.barStarts(a), [1.5, 3.5, 5.5])
        let b = BeatTools.relabel(a, beatsPerBar: 3, downbeatIndex: BeatTools.downbeatIndex(a))
        XCTAssertEqual(b.map { $0.beatInBar }, [0, 1, 2, 0, 1, 2, 0, 1, 2, 0, 1, 2])
    }

    func testDoubleAndHalveKeepDownbeat() {
        let base = BeatTools.relabel((0..<9).map { Beat(time: Double($0), beatInBar: 0) }, beatsPerBar: 4, downbeatIndex: 1)
        let dbl = BeatTools.doubled(base, beatsPerBar: 4)
        XCTAssertEqual(dbl.count, 17)
        XCTAssertEqual(dbl[1].time, 0.5, accuracy: 1e-9)
        XCTAssertEqual(dbl[BeatTools.downbeatIndex(dbl)].time, base[1].time, accuracy: 1e-9)
        let back = BeatTools.halved(dbl, beatsPerBar: 4)
        XCTAssertEqual(back.map { $0.time }, base.map { $0.time })
        XCTAssertEqual(BeatTools.downbeatIndex(back), 1)
    }

    func testBpmAndNearest() {
        let beats = (0..<10).map { Beat(time: 0.5 * Double($0), beatInBar: $0 % 4) }
        XCTAssertEqual(BeatTools.bpm(beats), 120, accuracy: 1e-9)
        XCTAssertEqual(BeatTools.nearestIndex(beats, to: 1.26), 3)
    }
}

/// The metronome accent: the high beep moved from the downbeat by whole beats (BeatTools.accentLabel),
/// independent of the bar grid.
final class AccentLabelTests: XCTestCase {
    func testAccentLabel() {
        XCTAssertEqual(BeatTools.accentLabel(shift: 0, beatsPerBar: 4), 0)   // on the downbeat
        XCTAssertEqual(BeatTools.accentLabel(shift: 1, beatsPerBar: 4), 1)   // one beat later
        XCTAssertEqual(BeatTools.accentLabel(shift: -1, beatsPerBar: 4), 3)  // one beat before the downbeat
        XCTAssertEqual(BeatTools.accentLabel(shift: 4, beatsPerBar: 4), 0)   // a whole bar = back on the one
        XCTAssertEqual(BeatTools.accentLabel(shift: -4, beatsPerBar: 4), 0)
        XCTAssertEqual(BeatTools.accentLabel(shift: 5, beatsPerBar: 4), 1)
        XCTAssertEqual(BeatTools.accentLabel(shift: -5, beatsPerBar: 4), 3)
        XCTAssertEqual(BeatTools.accentLabel(shift: -1, beatsPerBar: 3), 2)  // 3/4 and 6/8
        XCTAssertEqual(BeatTools.accentLabel(shift: 0, beatsPerBar: 1), 0)
    }
}
