import Foundation
import SwiftUI
import UIKit

struct LogLine: Identifiable {
    let id = UUID()
    let text: String
}

enum ProcessingStatus: Equatable {
    case idle
    case queued
    case running(Double)
}

/// Processes imported songs one at a time: stem separation, then beat detection, then drum transcription.
/// Work happens in a temporary `_work` folder inside the song folder and replaces the old results only when
/// everything finished, so a cancelled re-process never leaves a half-written song behind.
final class ProcessingQueue: ObservableObject {
    @Published private(set) var runningID: UUID?
    @Published private(set) var queuedIDs: [UUID] = []
    @Published private(set) var progress: Double = 0
    @Published private(set) var stage: String = ""
    @Published private(set) var logLines: [LogLine] = []
    @Published private(set) var lastError: String?

    private let store: SongStore
    private var task: Task<Void, Never>?

    init(store: SongStore) {
        self.store = store
    }

    var isBusy: Bool { runningID != nil || !queuedIDs.isEmpty }

    func status(of id: UUID) -> ProcessingStatus {
        if runningID == id { return .running(progress) }
        return queuedIDs.contains(id) ? .queued : .idle
    }

    // MARK: Thread-safe posting

    func postLog(_ message: String) {
        let now = Date()
        print("[DrumAid] \(message)")
        DispatchQueue.main.async {
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss.SSS"
            self.logLines.append(LogLine(text: "\(f.string(from: now))  \(message)"))
        }
    }

    func postProgress(_ value: Double, _ stage: String) {
        DispatchQueue.main.async {
            self.progress = value
            self.stage = stage
        }
    }

    func clearLog() {
        logLines.removeAll()
    }

    func logText() -> String {
        logLines.map { $0.text }.joined(separator: "\n")
    }

    // MARK: Queue

    func enqueue(_ song: Song) {
        guard runningID != song.id, !queuedIDs.contains(song.id) else { return }
        queuedIDs.append(song.id)
        startNextIfIdle()
    }

    func cancel(_ id: UUID) {
        if runningID == id {
            postLog("Cancel requested - stopping after the current step...")
            task?.cancel()
        } else {
            queuedIDs.removeAll { $0 == id }
        }
    }

    private func startNextIfIdle() {
        guard runningID == nil else { return }
        while let next = queuedIDs.first {
            queuedIDs.removeFirst()
            if let song = store.songs.first(where: { $0.id == next }) {
                run(song)
                return
            }
        }
    }

    // MARK: One song

    private func run(_ song: Song) {
        guard let sourceName = song.sourceFile else {
            lastError = "\"\(song.title)\" has no source audio to process."
            postLog(lastError ?? "")
            startNextIfIdle()
            return
        }
        runningID = song.id
        progress = 0
        stage = "Starting"
        lastError = nil
        UIApplication.shared.isIdleTimerDisabled = true      // the app must stay in the foreground while processing

        let folder = store.folder(for: song.id)
        let input = folder.appendingPathComponent(sourceName)
        let work = folder.appendingPathComponent("_work", isDirectory: true)
        let choice = AppSettings.effectiveComputeChoice
        let format = StemConfig.outputFormat
        let transcribe = UserDefaults.standard.bool(forKey: AppSettings.autoTranscribeKey)
        let keepSource = UserDefaults.standard.bool(forKey: AppSettings.keepSourceKey)

        let device = UIDevice.current
        let ramGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        postLog("---- \(song.title) ----")
        postLog(String(format: "Device: %@, iOS %@, %.1f GB RAM, %ld cores",
                       device.model, device.systemVersion, ramGB, ProcessInfo.processInfo.activeProcessorCount))
        postLog("Thermal state: \(thermalStateString()), memory \(Int(memoryFootprintMB())) MB")
        postLog("Compute units: \(choice.rawValue), output format: \(format.rawValue)")

        task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }
            let separator = StemSeparator(
                log: { self.postLog($0) },
                progress: { self.postProgress($0, $1) }
            )
            do {
                let fm = FileManager.default
                try? fm.removeItem(at: work)
                try fm.createDirectory(at: work, withIntermediateDirectories: true)
                let result = try separator.separate(input: input, outputDir: work, computeUnits: choice.units)

                var updated = song
                var stemFiles: [String: String] = [:]
                for stem in result.files { stemFiles[stem.name] = stem.url.lastPathComponent }
                updated.stemFiles = stemFiles
                updated.duration = result.durationSeconds
                let drumsInWork = result.files.first(where: { $0.name == "drums" })?.url

                // beats, bars and meter
                self.postProgress(0.97, "Detecting beats")
                if let drums = drumsInWork {
                    do {
                        if let analysis = try BeatAnalysisRunner.analyze(
                            drumsURL: drums,
                            log: { self.postLog($0) },
                            progress: { self.postProgress(0.97 + 0.01 * $0, "Detecting beats") }) {
                            updated = BeatAnalysisRunner.apply(analysis, to: updated)
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        self.postLog("Beat analysis failed (manual grid used): \(error.localizedDescription)")
                    }
                }

                // drum transcription
                var hits: [DrumHit]?
                if transcribe, let drums = drumsInWork {
                    self.postProgress(0.98, "Transcribing drums")
                    do {
                        hits = try TranscriptionRunner.transcribe(
                            drumsURL: drums, computeUnits: choice.units,
                            log: { self.postLog($0) },
                            progress: { self.postProgress(0.98 + 0.02 * $0, "Transcribing drums") })
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        self.postLog("Drum transcription skipped: \(error.localizedDescription)")
                    }
                }
                try Task.checkCancellation()

                // everything worked: replace the old results
                for stem in result.files {
                    let dest = folder.appendingPathComponent(stem.url.lastPathComponent)
                    try? fm.removeItem(at: dest)
                    try fm.moveItem(at: stem.url, to: dest)
                }
                try? fm.removeItem(at: work)
                if !keepSource {
                    // the stems replace the original: do not keep a second copy of the song
                    try? fm.removeItem(at: input)
                    updated.sourceFile = nil
                }
                if let hits = hits {
                    self.store.saveHits(hits, for: song.id)
                    updated.hitCount = hits.count
                }
                self.finish(updated: updated, error: nil, cancelled: false, cleanup: nil)
            } catch is CancellationError {
                self.finish(updated: nil, error: nil, cancelled: true, cleanup: work)
            } catch {
                self.finish(updated: nil, error: error, cancelled: false, cleanup: work)
            }
        }
    }

    private func finish(updated: Song?, error: Error?, cancelled: Bool, cleanup: URL?) {
        if let cleanup = cleanup { try? FileManager.default.removeItem(at: cleanup) }
        if cancelled {
            postLog("Cancelled.")
        } else if let error = error {
            postLog("ERROR: \(error.localizedDescription)")
            postLog("  (\(error))")
        } else if let song = updated {
            postLog("Finished \"\(song.title)\".")
        }
        DispatchQueue.main.async {
            if let song = updated { self.store.update(song) }
            self.lastError = error?.localizedDescription
            self.runningID = nil
            self.progress = 0
            self.stage = ""
            UIApplication.shared.isIdleTimerDisabled = false
            self.startNextIfIdle()
        }
    }
}
