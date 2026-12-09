import Foundation
import CoreML

enum TranscriptionError: LocalizedError {
    case modelMissing
    case badModel(String)

    var errorDescription: String? {
        switch self {
        case .modelMissing:
            return "Drum transcription model not found (Models/adtof.mlmodelc). Put ADTOF.mlpackage in ModelSources/, run ./setup.sh and rebuild."
        case .badModel(let message):
            return "Unexpected transcription model interface: \(message)"
        }
    }
}

/// Runs the ADTOF Core ML model over a drum stem: front-end (Swift) -> fixed-length chunks (Core ML) -> peak picking.
enum TranscriptionRunner {
    /// Blocking: call from a background task.
    static func transcribe(drumsURL: URL,
                           computeUnits: MLComputeUnits,
                           log: ((String) -> Void)? = nil,
                           progress: ((Double) -> Void)? = nil) throws -> [DrumHit] {
        let t0 = Date()
        let samples = try BeatAnalysisRunner.loadMono(url: drumsURL)
        try Task.checkCancellation()

        // 1. front-end
        let (feat, frames) = DrumTranscriber.features(samples) { progress?(0.25 * $0) }
        let bins = DrumTranscriber.filterbank.count
        log?(String(format: "Transcription: %.1f s of drums, %ld frames, features in %.1f s",
                    Double(samples.count) / 44_100.0, frames, Date().timeIntervalSince(t0)))
        try Task.checkCancellation()

        // 2. model
        guard let url = Bundle.main.url(forResource: "adtof", withExtension: "mlmodelc", subdirectory: "Models") else {
            throw TranscriptionError.modelMissing
        }
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        let tLoad = Date()
        let model = try MLModel(contentsOf: url, configuration: config)
        let desc = model.modelDescription
        guard let inName = desc.inputDescriptionsByName.keys.sorted().first,
              let outName = desc.outputDescriptionsByName.keys.sorted().first,
              let shape = desc.inputDescriptionsByName[inName]?.multiArrayConstraint?.shape.map({ $0.intValue }),
              shape.count == 4, shape[2] == bins else {
            throw TranscriptionError.badModel("expected input [1, T, \(bins), 1]")
        }
        let chunk = shape[1]
        log?(String(format: "Transcription model loaded in %.1f s: input '%@' %@, %ld frames per call",
                    Date().timeIntervalSince(tLoad), inName, shape.map(String.init).joined(separator: "x"), chunk))

        let input = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
        let inPtr = input.dataPointer.assumingMemoryBound(to: Float.self)
        var calls = 0
        var predictTime = 0.0

        // 3. chunked inference
        let activations = try DrumTranscriber.chunked(
            features: feat, frames: frames, bins: bins, chunk: chunk,
            progress: { progress?(0.25 + 0.7 * $0) }
        ) { window in
            try Task.checkCancellation()
            for i in 0..<window.count { inPtr[i] = window[i] }
            let t1 = Date()
            let out = try autoreleasepool { () -> [Float] in
                let provider = try MLDictionaryFeatureProvider(dictionary: [inName: MLFeatureValue(multiArray: input)])
                let result = try model.prediction(from: provider)
                guard let arr = result.featureValue(for: outName)?.multiArrayValue else {
                    throw TranscriptionError.badModel("output '\(outName)' is not a multi-array")
                }
                return try readActivations(arr, frames: chunk)
            }
            predictTime += Date().timeIntervalSince(t1)
            calls += 1
            return out
        }

        let hits = DrumTranscriber.pickAll(activations: activations, frames: frames)
        var counts = [Int](repeating: 0, count: DrumClass.names.count)
        for h in hits { counts[h.cls] += 1 }
        log?(String(format: "Transcription: %ld hits (%@) in %.1f s; %ld model calls, %.0f ms each",
                    hits.count,
                    zip(DrumClass.shortNames, counts).map { "\($0)=\($1)" }.joined(separator: " "),
                    Date().timeIntervalSince(t0), calls, calls > 0 ? 1000 * predictTime / Double(calls) : 0))
        progress?(1.0)
        return hits
    }

    private static func readActivations(_ arr: MLMultiArray, frames: Int) throws -> [Float] {
        let shape = arr.shape.map { $0.intValue }
        guard shape.count == 3, shape[1] == frames, shape[2] == DrumTranscriber.classCount else {
            throw TranscriptionError.badModel("output shape \(shape)")
        }
        let strides = arr.strides.map { $0.intValue }
        var out = [Float](repeating: 0, count: frames * DrumTranscriber.classCount)
        if arr.dataType == .float32 {
            let p = arr.dataPointer.assumingMemoryBound(to: Float.self)
            for t in 0..<frames {
                for c in 0..<DrumTranscriber.classCount {
                    out[t * DrumTranscriber.classCount + c] = p[t * strides[1] + c * strides[2]]
                }
            }
        } else {
            for t in 0..<frames {
                for c in 0..<DrumTranscriber.classCount {
                    out[t * DrumTranscriber.classCount + c] = arr[[0, t, c] as [NSNumber]].floatValue
                }
            }
        }
        return out
    }
}
