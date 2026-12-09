import Foundation
import AVFoundation
import CoreML

// MARK: - Public types

struct StemFile: Identifiable {
    let id = UUID()
    let name: String
    let url: URL
}

struct SeparationResult {
    let files: [StemFile]
    let durationSeconds: Double
}

enum SeparatorError: LocalizedError {
    case modelNotFound
    case modelIO(String)
    case audio(String)

    var errorDescription: String? {
        switch self {
        case .modelNotFound:
            return "Core ML model not found in the app bundle (Models/htdemucs.mlmodelc). Run ./setup.sh, then rebuild."
        case .modelIO(let message):
            return "Unexpected model interface: \(message)"
        case .audio(let message):
            return "Audio error: \(message)"
        }
    }
}

// MARK: - Helpers

private struct DecodedAudio {
    let url: URL        // temporary 44.1 kHz float32 CAF
    let frames: Int
    let channels: Int
    let mean: Float     // of the mono mixdown, used for Demucs-style normalisation
    let std: Float
}

private struct LoadedModel {
    let model: MLModel
    let inputName: String
    let outputName: String
}

func memoryFootprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { infoPtr in
        infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
        }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576.0 : -1
}

func thermalStateString() -> String {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: return "nominal"
    case .fair: return "fair"
    case .serious: return "SERIOUS"
    case .critical: return "CRITICAL"
    @unknown default: return "unknown"
    }
}

private func formatDuration(_ seconds: Double) -> String {
    let s = max(0, Int(seconds.rounded()))
    return String(format: "%ld:%02ld", s / 60, s % 60)
}

// MARK: - Separator

/// Splits a song into drums / bass / other / vocals (+ "backing") using the
/// HTDemucs Core ML model. Synchronous and heavy: call it from a background task.
///
/// Pipeline:
///   1. Decode + resample input to 44.1 kHz float32 in a temp CAF (streamed, low memory)
///   2. Load the Core ML model
///   3. Run fixed 7.8 s segments with 25 % overlap, triangular-weighted overlap-add,
///      streaming finished audio straight into the output files
final class StemSeparator {
    typealias LogFn = (String) -> Void
    typealias ProgressFn = (Double, String) -> Void

    private let log: LogFn
    private let report: ProgressFn

    init(log: @escaping LogFn, progress: @escaping ProgressFn) {
        self.log = log
        self.report = progress
    }

    func separate(input: URL, outputDir: URL, computeUnits: MLComputeUnits) throws -> SeparationResult {
        let tStart = Date()

        report(0.0, "Decoding audio")
        let decoded = try decode(input)
        defer { try? FileManager.default.removeItem(at: decoded.url) }
        try Task.checkCancellation()

        report(0.10, "Loading model")
        let loaded = try loadModel(computeUnits: computeUnits)
        report(0.15, "Separating")
        try Task.checkCancellation()

        let files = try run(decoded: decoded, model: loaded, outputDir: outputDir)

        let total = Date().timeIntervalSince(tStart)
        let audioSeconds = Double(decoded.frames) / StemConfig.sampleRate
        log(String(format: "Finished in %.1f s for %.1f s of audio (%.1fx realtime overall)",
                   total, audioSeconds, audioSeconds / max(total, 0.001)))
        report(0.97, "Separation done")
        return SeparationResult(files: files, durationSeconds: audioSeconds)
    }

    // MARK: Stage 1 - decode

    private func decode(_ input: URL) throws -> DecodedAudio {
        let inFile: AVAudioFile
        do {
            inFile = try AVAudioFile(forReading: input)
        } catch {
            throw SeparatorError.audio("cannot open \(input.lastPathComponent): \(error.localizedDescription)")
        }

        let inFormat = inFile.processingFormat
        let channels = Int(inFormat.channelCount)
        let inRate = inFormat.sampleRate
        log(String(format: "Input: %@", input.lastPathComponent))
        log(String(format: "  %.0f Hz, %ld ch, %lld frames, %@",
                   inRate, channels, inFile.length, formatDuration(Double(inFile.length) / inRate)))

        // Keep the original channel count; we pick L/R ourselves afterwards.
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                            sampleRate: StemConfig.sampleRate,
                                            channels: inFormat.channelCount,
                                            interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw SeparatorError.audio("cannot create converter from \(inFormat) to 44.1 kHz float")
        }
        if inRate != StemConfig.sampleRate {
            log("  resampling \(Int(inRate)) Hz -> 44100 Hz")
        }
        if channels == 1 { log("  mono input: duplicating to stereo") }
        if channels > 2 { log("  \(channels) channels: using the first two") }

        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("drumaid_decoded_\(UUID().uuidString).caf")
        var outFile: AVAudioFile? = try AVAudioFile(forWriting: tmpURL,
                                                    settings: outFormat.settings,
                                                    commonFormat: .pcmFormatFloat32,
                                                    interleaved: false)

        let inCapacity: AVAudioFrameCount = 32_768
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: inCapacity) else {
            throw SeparatorError.audio("cannot allocate input buffer")
        }
        let outCapacity = AVAudioFrameCount(Double(inCapacity) * StemConfig.sampleRate / inRate) + 4_096
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCapacity) else {
            throw SeparatorError.audio("cannot allocate output buffer")
        }

        let expectedOutFrames = Double(inFile.length) * StemConfig.sampleRate / inRate
        var reachedEnd = false
        var totalFrames = 0
        var sum = 0.0
        var sumSq = 0.0
        var lastProgressStep = -1

        while true {
            try Task.checkCancellation()

            outBuf.frameLength = 0
            var convError: NSError?
            let status = converter.convert(to: outBuf, error: &convError) { _, inputStatus in
                if reachedEnd {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inBuf.frameLength = 0
                do {
                    try inFile.read(into: inBuf)
                } catch {
                    reachedEnd = true
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                if inBuf.frameLength == 0 {
                    reachedEnd = true
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return inBuf
            }

            if status == .error {
                throw SeparatorError.audio("conversion failed: \(convError?.localizedDescription ?? "unknown error")")
            }

            let n = Int(outBuf.frameLength)
            if n > 0, let data = outBuf.floatChannelData, let file = outFile {
                let l = data[0]
                let r = data[channels > 1 ? 1 : 0]
                for i in 0..<n {
                    let m = Double((l[i] + r[i]) * 0.5)
                    sum += m
                    sumSq += m * m
                }
                try file.write(from: outBuf)
                totalFrames += n
            }

            let step = Int(min(1.0, Double(totalFrames) / max(expectedOutFrames, 1)) * 20)
            if step != lastProgressStep {
                lastProgressStep = step
                report(0.10 * Double(step) / 20.0, "Decoding audio")
            }

            if status == .endOfStream { break }
        }

        outFile = nil // closes + flushes the temp file

        guard totalFrames > 0 else {
            throw SeparatorError.audio("decoded 0 frames - is this a valid audio file?")
        }

        let mean = sum / Double(totalFrames)
        let variance = max(sumSq / Double(totalFrames) - mean * mean, 0)
        let std = max(variance.squareRoot(), 1e-8)
        log(String(format: "Decoded %ld frames (%@). mono mean %.5f, std %.5f",
                   totalFrames, formatDuration(Double(totalFrames) / StemConfig.sampleRate), mean, std))

        return DecodedAudio(url: tmpURL, frames: totalFrames, channels: channels,
                            mean: Float(mean), std: Float(std))
    }

    // MARK: Stage 2 - model

    private func loadModel(computeUnits: MLComputeUnits) throws -> LoadedModel {
        guard let url = Bundle.main.url(forResource: StemConfig.modelName,
                                        withExtension: "mlmodelc",
                                        subdirectory: StemConfig.modelSubdirectory) else {
            throw SeparatorError.modelNotFound
        }

        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        log("Loading model with compute units: \(computeUnitsName(computeUnits)) (first load can take a while)")

        let t0 = Date()
        let model = try MLModel(contentsOf: url, configuration: config)
        log(String(format: "Model loaded in %.1f s, memory %.0f MB",
                   Date().timeIntervalSince(t0), memoryFootprintMB()))

        let desc = model.modelDescription
        for (name, d) in desc.inputDescriptionsByName {
            let shape = d.multiArrayConstraint?.shape.map { $0.stringValue }.joined(separator: "x") ?? "?"
            log("  input  '\(name)': \(shape)")
        }
        for (name, d) in desc.outputDescriptionsByName {
            let shape = d.multiArrayConstraint?.shape.map { $0.stringValue }.joined(separator: "x") ?? "?"
            log("  output '\(name)': \(shape)")
        }

        // The model card says "mix" -> "sources"; fall back to whatever exists.
        let inputNames = desc.inputDescriptionsByName.keys.sorted()
        let outputNames = desc.outputDescriptionsByName.keys.sorted()
        guard let inputName = inputNames.contains("mix") ? "mix" : inputNames.first,
              let outputName = outputNames.contains("sources") ? "sources" : outputNames.first else {
            throw SeparatorError.modelIO("model has no inputs/outputs")
        }
        return LoadedModel(model: model, inputName: inputName, outputName: outputName)
    }

    private func computeUnitsName(_ u: MLComputeUnits) -> String {
        switch u {
        case .cpuOnly: return "CPU only"
        case .cpuAndGPU: return "CPU + GPU"
        case .all: return "All (CPU + GPU + ANE)"
        case .cpuAndNeuralEngine: return "CPU + Neural Engine"
        @unknown default: return "unknown"
        }
    }

    // MARK: Stage 3 - chunked separation with streamed overlap-add

    private func run(decoded: DecodedAudio, model m: LoadedModel, outputDir: URL) throws -> [StemFile] {
        let S = StemConfig.segmentFrames
        let stride = Int(Double(S) * (1.0 - StemConfig.overlap))
        let N = decoded.frames
        let sr = StemConfig.sampleRate
        let chunkCount = N <= S ? 1 : Int(ceil(Double(N - S) / Double(stride))) + 1
        let stemCount = StemConfig.demucsStems.count          // 4
        let modelChannels = stemCount * 2                      // 8

        log("Segments: \(chunkCount) x \(S) frames (\(String(format: "%.1f", Double(S) / sr)) s), stride \(stride)")

        // Output files (stems + optional backing track)
        var names = StemConfig.demucsStems
        if StemConfig.writeBackingTrack { names.append("backing") }
        let ext = StemConfig.outputFormat.fileExtension
        var outURLs: [URL] = []
        var outFiles: [AVAudioFile] = []
        for name in names {
            let url = outputDir.appendingPathComponent("\(name).\(ext)")
            outURLs.append(url)
            outFiles.append(try AVAudioFile(forWriting: url,
                                            settings: StemConfig.outputFormat.settings(),
                                            commonFormat: .pcmFormatFloat32,
                                            interleaved: false))
        }
        guard let writeBuf = AVAudioPCMBuffer(pcmFormat: outFiles[0].processingFormat,
                                              frameCapacity: AVAudioFrameCount(S)) else {
            throw SeparatorError.audio("cannot allocate write buffer")
        }

        // Input reader (random access into the decoded temp file)
        let reader = try AVAudioFile(forReading: decoded.url,
                                     commonFormat: .pcmFormatFloat32,
                                     interleaved: false)
        guard let readBuf = AVAudioPCMBuffer(pcmFormat: reader.processingFormat,
                                             frameCapacity: AVAudioFrameCount(S)) else {
            throw SeparatorError.audio("cannot allocate read buffer")
        }

        // Model input (reused for every chunk)
        let inputArray = try MLMultiArray(shape: [1, 2, NSNumber(value: S)], dataType: .float32)
        let inPtr = inputArray.dataPointer.assumingMemoryBound(to: Float.self)

        // Overlap-add state: weighted sums for the current window + weight sum
        let acc = UnsafeMutablePointer<Float>.allocate(capacity: modelChannels * S)
        acc.initialize(repeating: 0, count: modelChannels * S)
        let wsum = UnsafeMutablePointer<Float>.allocate(capacity: S)
        wsum.initialize(repeating: 0, count: S)
        let weight = UnsafeMutablePointer<Float>.allocate(capacity: S)
        defer {
            acc.deallocate()
            wsum.deallocate()
            weight.deallocate()
        }
        // Triangular window, same shape as Demucs' apply_model
        let half = S / 2
        let wmax = Float(S - half)
        for j in 0..<S {
            weight[j] = (j < half ? Float(j + 1) : Float(S - j)) / wmax
        }

        let mean = decoded.mean
        let std = decoded.std
        let invStd = 1.0 / std
        let rChannel = decoded.channels > 1 ? 1 : 0

        var start = 0
        var chunkIndex = 0
        let tLoop = Date()

        while true {
            try Task.checkCancellation()
            let tChunk = Date()
            let n = min(S, N - start)
            let isLast = start + S >= N

            // 1. read + normalise
            reader.framePosition = AVAudioFramePosition(start)
            readBuf.frameLength = 0
            try reader.read(into: readBuf, frameCount: AVAudioFrameCount(n))
            guard Int(readBuf.frameLength) == n, let chans = readBuf.floatChannelData else {
                throw SeparatorError.audio("short read at frame \(start)")
            }
            let left = chans[0]
            let right = chans[rChannel]
            for t in 0..<n {
                inPtr[t] = (left[t] - mean) * invStd
                inPtr[S + t] = (right[t] - mean) * invStd
            }
            if n < S {
                for t in n..<S {
                    inPtr[t] = 0
                    inPtr[S + t] = 0
                }
            }

            // 2. predict + weighted accumulate
            let tPred = Date()
            try autoreleasepool {
                let provider = try MLDictionaryFeatureProvider(
                    dictionary: [m.inputName: MLFeatureValue(multiArray: inputArray)])
                let output = try m.model.prediction(from: provider)
                guard let arr = output.featureValue(for: m.outputName)?.multiArrayValue else {
                    throw SeparatorError.modelIO("output '\(m.outputName)' is not a multi-array")
                }
                let shape = arr.shape.map { $0.intValue }
                let strides = arr.strides.map { $0.intValue }
                guard arr.dataType == .float32, shape.count == 3,
                      shape[1] == modelChannels, shape[2] == S else {
                    throw SeparatorError.modelIO("expected float32 [1,\(modelChannels),\(S)], got \(shape) type \(arr.dataType.rawValue)")
                }
                let src = arr.dataPointer.assumingMemoryBound(to: Float.self)
                let timeStride = strides[2]
                for c in 0..<modelChannels {
                    let row = src + c * strides[1]
                    let dst = acc + c * S
                    for t in 0..<S {
                        dst[t] += row[t * timeStride] * weight[t]
                    }
                }
                for t in 0..<S {
                    wsum[t] += weight[t]
                }
            }
            let predTime = Date().timeIntervalSince(tPred)

            // 3. finalise the frames no later segment can touch, write them out
            let finalFrames = isLast ? n : stride
            for (index, file) in outFiles.enumerated() {
                writeBuf.frameLength = AVAudioFrameCount(finalFrames)
                guard let wch = writeBuf.floatChannelData else { continue }
                for k in 0..<2 {
                    let dst = wch[k]
                    if index < stemCount {
                        let srcRow = acc + (index * 2 + k) * S
                        for t in 0..<finalFrames {
                            dst[t] = srcRow[t] / wsum[t] * std + mean
                        }
                    } else {
                        // backing = every stem except drums (index 0)
                        for t in 0..<finalFrames {
                            var s: Float = 0
                            for stem in 1..<stemCount {
                                s += acc[(stem * 2 + k) * S + t]
                            }
                            dst[t] = s / wsum[t] * std + mean
                        }
                    }
                }
                try file.write(from: writeBuf)
            }

            // 4. slide the window forward by one stride
            if !isLast {
                let keep = S - stride
                for c in 0..<modelChannels {
                    let p = acc + c * S
                    memmove(p, p + stride, keep * MemoryLayout<Float>.size)
                    (p + keep).update(repeating: 0, count: stride)
                }
                memmove(wsum, wsum + stride, keep * MemoryLayout<Float>.size)
                (wsum + keep).update(repeating: 0, count: stride)
            }

            // 5. progress + logging
            chunkIndex += 1
            let chunkTime = Date().timeIntervalSince(tChunk)
            let elapsed = Date().timeIntervalSince(tLoop)
            let eta = elapsed / Double(chunkIndex) * Double(chunkCount - chunkIndex)
            let realtime = (Double(finalFrames) / sr) / max(chunkTime, 0.001)
            let warmup = chunkIndex == 1 ? "  (includes warm-up)" : ""
            log(String(format: "chunk %2ld/%ld  predict %.2fs  total %.2fs  %.1fx realtime  mem %.0f MB  thermal %@  ETA %@%@",
                       chunkIndex, chunkCount, predTime, chunkTime, realtime, memoryFootprintMB(),
                       thermalStateString(), formatDuration(eta), warmup))
            report(0.15 + 0.80 * Double(chunkIndex) / Double(chunkCount),
                   "Separating chunk \(chunkIndex)/\(chunkCount)")

            if isLast { break }
            start += stride
        }

        // Closing the files flushes the AAC encoder.
        report(0.96, "Finalizing files")
        outFiles.removeAll()

        var results: [StemFile] = []
        for (name, url) in zip(names, outURLs) {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            log(String(format: "  wrote %@ (%.1f MB)", url.lastPathComponent, Double(size) / 1_048_576.0))
            results.append(StemFile(name: name, url: url))
        }
        return results
    }
}
