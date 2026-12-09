import XCTest
import CoreML

/// Verifies the Swift ADTOF pipeline against golden data produced by the Python reference (tools/make_adtof_golden.py),
/// which itself is verified against the ADTOF-PyTorch package.
final class DrumTranscriberTests: XCTestCase {

    struct Golden: Decodable {
        struct GHit: Decodable { let t: Double; let c: Int; let v: Double }
        struct ChunkTest: Decodable { let frames: Int; let chunk: Int; let rows: [String: [Double]]; let sum: Double }
        let frames: Int
        let bins: Int
        let featureRows: [String: [Double]]
        let featureSum: Double
        let activations: [Double]
        let hits: [GHit]
        let chunkTest: ChunkTest
        let parityStarts: [Int]
        let parityChunk: Int
    }

    private func golden() throws -> Golden {
        try JSONDecoder().decode(Golden.self, from: Data(contentsOf: TestData.url("adtof_golden.json")))
    }

    // MARK: Front-end

    func testFilterbankShape() {
        let fb = DrumTranscriber.filterbank
        XCTAssertEqual(fb.count, 84)
        for w in fb.weights {
            XCTAssertEqual(w.reduce(0, +), 1.0, accuracy: 1e-4)
        }
    }

    func testFeaturesMatchPythonReference() throws {
        let g = try golden()
        let samples = try TestData.loadWAV("rock44.wav")
        let (feat, frames) = DrumTranscriber.features(samples)
        let bins = DrumTranscriber.filterbank.count
        XCTAssertEqual(frames, g.frames)
        XCTAssertEqual(bins, g.bins)

        for (key, expected) in g.featureRows {
            let t = Int(key)!
            var maxDiff = 0.0
            for b in 0..<bins { maxDiff = max(maxDiff, abs(Double(feat[t * bins + b]) - expected[b])) }
            XCTAssertLessThan(maxDiff, 1e-4, "feature row \(t)")
        }
        let sum = feat.reduce(0.0) { $0 + Double($1) }
        XCTAssertEqual(sum, g.featureSum, accuracy: abs(g.featureSum) * 1e-4)
    }

    // MARK: Chunk merging

    func testChunkMergeMatchesPythonReference() throws {
        let g = try golden()
        let samples = try TestData.loadWAV("rock44.wav")
        let (feat, _) = DrumTranscriber.features(samples)
        let bins = DrumTranscriber.filterbank.count
        let ct = g.chunkTest
        let prefix = Array(feat.prefix(ct.frames * bins))

        let out = DrumTranscriber.chunked(features: prefix, frames: ct.frames, bins: bins, chunk: ct.chunk) { window in
            var y = [Float](repeating: 0, count: ct.chunk * DrumTranscriber.classCount)
            for t in 0..<ct.chunk {
                for c in 0..<DrumTranscriber.classCount {
                    y[t * DrumTranscriber.classCount + c] = window[t * bins + 7 * c + 3] * 0.5
                }
            }
            return y
        }
        for (key, expected) in ct.rows {
            let t = Int(key)!
            for c in 0..<DrumTranscriber.classCount {
                XCTAssertEqual(Double(out[t * DrumTranscriber.classCount + c]), expected[c], accuracy: 1e-4, "row \(t) class \(c)")
            }
        }
        let sum = out.reduce(0.0) { $0 + Double($1) }
        XCTAssertEqual(sum, ct.sum, accuracy: abs(ct.sum) * 1e-4)
    }

    // MARK: Peak picking

    func testPeakPickingMatchesPythonReference() throws {
        let g = try golden()
        let activations = g.activations.map { Float($0) }
        let hits = DrumTranscriber.pickAll(activations: activations, frames: g.frames)

        XCTAssertLessThanOrEqual(abs(hits.count - g.hits.count), 1, "hit count \(hits.count) vs \(g.hits.count)")
        var matched = 0
        for gh in g.hits {
            if hits.contains(where: { $0.cls == gh.c && abs($0.time - gh.t) < 0.0051 }) { matched += 1 }
        }
        XCTAssertGreaterThanOrEqual(matched, g.hits.count - 1, "matched \(matched) of \(g.hits.count)")
        for gh in g.hits {
            if let h = hits.first(where: { $0.cls == gh.c && abs($0.time - gh.t) < 0.0051 }) {
                XCTAssertEqual(h.strength, gh.v, accuracy: 2e-3)
            }
        }
    }

    func testDensityIsNormalised() {
        let hits = (0..<200).map { DrumHit(time: Double($0) * 0.25, cls: 0, strength: 1) }
        let d = DrumTranscriber.density(hits: hits, duration: 50)
        XCTAssertEqual(d.count, 100)
        XCTAssertLessThanOrEqual(d.max() ?? 0, 1.25)
        XCTAssertGreaterThan(d.max() ?? 0, 0.5)
    }

    // MARK: MIDI

    func testMIDIWriterMatchesPythonBytes() throws {
        struct Case: Decodable {
            struct B: Decodable { let time: Double; let beatInBar: Int }
            struct H: Decodable { let time: Double; let cls: Int; let strength: Double }
            let name: String
            let beatsPerBar: Int
            let ternary: Bool
            let beats: [B]
            let hits: [H]
            let hex: String
        }
        struct File: Decodable { let cases: [Case] }
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: TestData.url("midi_golden.json")))
        XCTAssertFalse(file.cases.isEmpty)
        for c in file.cases {
            let data = MIDIWriter.drumFile(
                hits: c.hits.map { DrumHit(time: $0.time, cls: $0.cls, strength: $0.strength) },
                beats: c.beats.map { Beat(time: $0.time, beatInBar: $0.beatInBar) },
                beatsPerBar: c.beatsPerBar, ternary: c.ternary)
            let hex = data.map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(hex, c.hex, "MIDI bytes differ for case \(c.name)")
            XCTAssertEqual(Array(data.prefix(4)), Array("MThd".utf8))
        }
    }

    // MARK: Core ML parity (the shipped model vs the PyTorch reference)

    func testCoreMLModelMatchesPyTorch() async throws {
        let g = try golden()
        let pkg: URL
        do {
            pkg = try TestData.url("ADTOF.mlpackage", subdirectory: "ModelSources")
        } catch {
            throw XCTSkip("ModelSources/ADTOF.mlpackage is not in the test bundle")
        }
        let compiled = try await MLModel.compileModel(at: pkg)
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: compiled, configuration: config)
        let desc = model.modelDescription
        let inName = try XCTUnwrap(desc.inputDescriptionsByName.keys.sorted().first)
        let outName = try XCTUnwrap(desc.outputDescriptionsByName.keys.sorted().first)
        let shape = try XCTUnwrap(desc.inputDescriptionsByName[inName]?.multiArrayConstraint?.shape.map { $0.intValue })
        let chunk = shape[1]
        guard chunk == g.parityChunk else {
            throw XCTSkip("model has \(chunk) frames per call, the golden data is for \(g.parityChunk)")
        }

        let expectedData = try Data(contentsOf: TestData.url("adtof_parity_expected.f32"))
        let expected: [Float] = expectedData.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }

        let samples = try TestData.loadWAV("rock44.wav")
        let (feat, _) = DrumTranscriber.features(samples)
        let bins = DrumTranscriber.filterbank.count
        let input = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
        let inPtr = input.dataPointer.assumingMemoryBound(to: Float.self)

        var worst: Float = 0
        for (k, start) in g.parityStarts.enumerated() {
            for i in 0..<(chunk * bins) { inPtr[i] = feat[start * bins + i] }
            let provider = try MLDictionaryFeatureProvider(dictionary: [inName: MLFeatureValue(multiArray: input)])
            let out = try model.prediction(from: provider)
            let arr = try XCTUnwrap(out.featureValue(for: outName)?.multiArrayValue)
            let strides = arr.strides.map { $0.intValue }
            let p = arr.dataPointer.assumingMemoryBound(to: Float.self)
            for t in 0..<chunk {
                for c in 0..<DrumTranscriber.classCount {
                    let got = p[t * strides[1] + c * strides[2]]
                    let want = expected[(k * chunk + t) * DrumTranscriber.classCount + c]
                    worst = max(worst, abs(got - want))
                }
            }
        }
        print("[DrumTranscriberTests] Core ML vs PyTorch max |diff| = \(worst)")
        XCTAssertLessThan(worst, 2e-3, "Core ML output deviates from the PyTorch reference")
    }
}
