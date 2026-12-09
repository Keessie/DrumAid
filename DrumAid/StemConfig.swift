import Foundation
import AVFoundation
import CoreML

/// Tunables for the separation pipeline. Everything here is a plain constant
/// so you can experiment without touching the engine code.
enum StemConfig {
    static let sampleRate: Double = 44_100

    /// Fixed by the Core ML model: 343 980 frames = 7.8 s at 44.1 kHz.
    static let segmentFrames = 343_980

    /// Fraction of each segment shared with the next one (Demucs default: 0.25).
    static let overlap = 0.25

    /// Bundle location of the compiled model: Models/htdemucs.mlmodelc
    static let modelName = "htdemucs"
    static let modelSubdirectory = "Models"

    /// Channel pair order produced by the model (2 channels per stem).
    static let demucsStems = ["drums", "bass", "other", "vocals"]

    /// Also write "backing" = bass + other + vocals. Off: the player mixes the four stems itself.
    static let writeBackingTrack = false

    /// Chosen in Settings (UserDefaults), AAC by default.
    static var outputFormat: OutputFormat {
        OutputFormat(rawValue: UserDefaults.standard.string(forKey: AppSettings.outputFormatKey) ?? "") ?? .aac
    }
}

/// UserDefaults keys + defaults shared by Settings, the engine and the processor.
enum AppSettings {
    static let computeChoiceKey = "computeChoice"
    static let experimentalComputeKey = "experimentalCompute"
    static let outputFormatKey = "outputFormat"
    static let metronomeVolumeKey = "metronomeVolume"
    static let clickOffsetMsKey = "clickOffsetMs"
    static let defaultBeatsPerBarKey = "defaultBeatsPerBar"
    static let flagColorKey = "flagColor"
    static let jumpRunUpBarsKey = "jumpRunUpBars"
    static let autoTranscribeKey = "autoTranscribe"
    static let timelineStyleKey = "timelineStyle"      // "density" or "plain"
    static let metronomeOnKey = "metronomeOn"
    static let laneSnapKey = "laneSnap"                // bars: 1, 4, 8 or 16
    static let hitOffsetMsKey = "hitOffsetMs"          // added to transcribed hit times for display / export
    /// Fine-tune of the MOVING PLAYHEAD only (ms): clicks and hit ticks go through the same audio path as the music and need no calibration.
    static let displayDelayMsKey = "playheadDelayMs"
    static let keepSourceKey = "keepSourceAudio"       // keep the imported file after processing (needed to re-process)

    /// The model places hits early (about 7 ms on synthetic drums; the user found 6 ms more on real music); this is the built-in compensation.
    static let defaultHitOffsetMs = 13.0

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            computeChoiceKey: ComputeChoice.cpuOnly.rawValue,
            experimentalComputeKey: false,
            outputFormatKey: OutputFormat.aac.rawValue,
            metronomeVolumeKey: 0.7,
            clickOffsetMsKey: 0.0,
            defaultBeatsPerBarKey: 4,
            flagColorKey: "yellow",
            jumpRunUpBarsKey: 0,
            autoTranscribeKey: true,
            timelineStyleKey: "density",
            metronomeOnKey: false,
            laneSnapKey: 1,
            hitOffsetMsKey: defaultHitOffsetMs,
            displayDelayMsKey: 0.0,
            keepSourceKey: false
        ])
    }

    /// GPU modes crash the current model on device, so they are only honoured
    /// when "experimental" is switched on in Settings.
    static var effectiveComputeChoice: ComputeChoice {
        guard UserDefaults.standard.bool(forKey: experimentalComputeKey) else { return .cpuOnly }
        return ComputeChoice(rawValue: UserDefaults.standard.string(forKey: computeChoiceKey) ?? "") ?? .cpuOnly
    }
}

enum OutputFormat: String {
    case aac   // small files (.m4a, 256 kbps)
    case wav   // lossless 16-bit (.wav), roughly 10x bigger

    var fileExtension: String {
        switch self {
        case .aac: return "m4a"
        case .wav: return "wav"
        }
    }

    func settings() -> [String: Any] {
        switch self {
        case .aac:
            return [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: StemConfig.sampleRate,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 256_000
            ]
        case .wav:
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: StemConfig.sampleRate,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false
            ]
        }
    }
}

/// Which Core ML compute units to request. The model card is contradictory
/// about GPU on iOS, so this is exposed in the UI for experimentation.
enum ComputeChoice: String, CaseIterable, Identifiable {
    case cpuOnly = "CPU"
    case cpuAndGPU = "CPU+GPU"
    case all = "All"

    var id: String { rawValue }

    var units: MLComputeUnits {
        switch self {
        case .cpuOnly: return .cpuOnly
        case .cpuAndGPU: return .cpuAndGPU
        case .all: return .all
        }
    }
}
