import Foundation
import AVFoundation
import SwiftUI

struct StemChannel: Identifiable {
    let id: String               // stem name: drums / bass / other / vocals
    var isAvailable: Bool
    var level: Double = 1.0
    var muted = false
    var soloed = false
}

enum MixPreset {
    case all, drumsOnly, minusDrums
}

/// Multi-stem player.
///
/// Graph:  4 x AVAudioPlayerNode -> stem mixer -> AVAudioUnitTimePitch -> main mixer
///         click player ---------------------------------------------^
///
/// * All stems feed ONE time-stretch unit, so they can never drift apart and CPU stays low.
/// * Stem levels are applied per player node (before the stretch).
/// * Media position is computed from one host-clock `PlaybackClock` (audible start time, start position, rate)
///   instead of polling the nodes. The metronome and the hit ticks use the same clock, so clicks stay locked
///   to the music at any playback rate.
/// * The first seconds of every stem are decoded into memory before play is pressed (`PreloadInfo`), so starting
///   never waits for the disk or the AAC decoder.
/// * What the audio really did is checked, not assumed: the players' own frame counter gives a late start and the
///   drift. Results go to the playback log (Settings), see "Start and drift measurement" below. The remaining fixed
///   latency of the stem path needs no calibration: the click and the hit ticks run through the same path.
///
/// All methods must be called on the main thread.
/// First and last bar (index) of a section repeat.
struct LoopRegion: Equatable {
    var startBar: Int
    var endBar: Int
}

final class PlayerEngine: ObservableObject {
    // MARK: Published state

    @Published private(set) var song: Song?
    @Published private(set) var isPlaying = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var rate: Double = 1.0
    @Published private(set) var metronomeOn = false
    @Published private(set) var hitTickOn = false
    @Published private(set) var currentBeatInBar: Int = -1
    /// Section repeat: first and last bar (index) of the remembered loop region, and whether it is switched on.
    @Published private(set) var loop: LoopRegion?
    @Published private(set) var loopEnabled = false
    @Published private(set) var currentBarIndex: Int = -1        // index into `bars`, -1 = before the first bar
    @Published private(set) var bars: [Double] = []               // bar start times (downbeats)
    @Published var notes: [SongNote] = []
    @Published private(set) var hits: [DrumHit] = []              // transcribed drum hits, sorted by time
    @Published private(set) var density: [Float] = []             // playing density per 0.5 s (for the timeline)
    @Published var channels: [StemChannel] = []
    @Published var errorMessage: String?
    /// Timing diagnostics of the player (start latency, late starts, drift, audio route). Shown in Settings > Playback log.
    @Published private(set) var diagLines: [String] = []

    /// Called when tempo settings of the loaded song change, so the store can persist them.
    var onSongChanged: ((Song) -> Void)?
    /// Called when practice notes change, so they can be written to notes.json.
    var onNotesChanged: ((UUID, [SongNote]) -> Void)?

    // MARK: Audio graph

    private let sampleRate = 44_100.0
    private let engine = AVAudioEngine()
    private let stemMixer = AVAudioMixerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let clickPlayer = AVAudioPlayerNode()
    private let hitPlayer = AVAudioPlayerNode()                    // audible ticks on the transcribed hits (alignment check)
    private var hitTicks: [AVAudioPCMBuffer] = []
    private var players: [AVAudioPlayerNode] = []
    private var files: [AVAudioFile?] = []
    private var normalClick: AVAudioPCMBuffer
    private var accentClick: AVAudioPCMBuffer
    private var tickFrequencies: [Double] = []
    private let monoFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!

    // MARK: Timeline (host clock seconds)

    /// Music position <-> host time (see PlaybackTiming.swift). Drives the position, the clicks and the hit ticks.
    private var clock = PlaybackClock()
    private var pausedPos = 0.0

    // MARK: Metronome

    private var activeLoop: LoopMap?                // the loop the players were scheduled with (nil = plain playback)
    private var preparedLoop: (start: Double, end: Double)?
    private static let maxLoopMemorySeconds = 60.0  // a loop up to this long is kept in memory and repeated gaplessly
    private var beats: [Beat] = []
    private var beatPrefix = 0                    // beats added in front of the detected ones to reach t = 0
    private var barBeatIndex: [Int] = []          // index into `beats` of every bar start
    private var nextBeatIndex = 0

    // MARK: Timers / seek press

    private static let sessionQueue = DispatchQueue(label: "drumaid.audiosession")
    private var sessionReady = false
    private var sessionActivating = false
    private var afterSession: [() -> Void] = []
    private var ratePersistWork: DispatchWorkItem?
    private var rawHits: [DrumHit] = []
    private var appliedHitOffset = 0.0
    private var nextHitIndex = 0

    // Starting playback: the heavy part (stopping, scheduling the stem files) runs on its own queue, and is done in
    // advance whenever playback is stopped, so that pressing play only has to start the players.
    private static let prepQueue = DispatchQueue(label: "drumaid.prepare", qos: .userInitiated)
    private var scheduleGen = 0
    private var preparedPos: Double?
    private var preloadInfo: PreloadInfo?                // head of the stems decoded for `preparedPos`
    private var pressHost: Double?                     // host time of the play press / seek that started the current start

    // Start and drift measurement (see "Start and drift measurement")
    private var startInfo: StartInfo?
    private var nodeStartPending = false
    private var startSnapTimer: Timer?
    /// Playhead delay (Settings) that is built into `clock`, in seconds. The clock only drives what is DRAWN (position, bar
    /// highlight, counters); the sound itself (music, click, ticks) is scheduled on the players' own sample timeline.
    private var displayDelay = 0.0
    private var configuredDisplayDelay: Double {
        UserDefaults.standard.double(forKey: AppSettings.displayDelayMsKey) / 1000.0
    }

    /// Media position at which the players were started, and how far clicks / ticks have been handed to the players (media seconds).
    private var mediaStart = 0.0
    private var clickScheduledUntil = 0.0
    private var hitScheduledUntil = 0.0
    private var frameEstimator = FrameRateEstimator()
    private var nodeBaseline: Double?
    private var lastRateChangeHost = 0.0
    private var nextDriftCheckHost = 0.0
    private var driftCorrections = 0
    private var driftMaxAbs = 0.0

    private var timer: Timer?
    private var seekTimer: Timer?
    private var seekPressStart: Date?
    private var seekScanning = false

    // MARK: Init

    init() {
        let stereo = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let mono = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        normalClick = PlayerEngine.makeClick(frequency: 1_000, format: mono, rate: 1)
        accentClick = PlayerEngine.makeClick(frequency: 1_600, format: mono, rate: 1)

        engine.attach(stemMixer)
        engine.attach(timePitch)
        engine.attach(clickPlayer)
        engine.attach(hitPlayer)
        for _ in StemConfig.demucsStems {
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: stemMixer, format: stereo)
            players.append(node)
        }
        engine.connect(stemMixer, to: timePitch, format: stereo)
        engine.connect(timePitch, to: engine.mainMixerNode, format: stereo)
        // The metronome click and the hit ticks go through the SAME path as the music (stem mixer -> time stretch -> output) and are
        // scheduled on the music's own sample timeline, so they cannot be offset from the music, at any speed, on any device.
        engine.connect(clickPlayer, to: stemMixer, format: mono)
        engine.connect(hitPlayer, to: stemMixer, format: mono)
        tickFrequencies = [260.0, 1_500.0, 620.0, 3_200.0, 2_200.0]       // kick, snare, toms, hi-hat, cymbals
        hitTicks = tickFrequencies.map { PlayerEngine.makeTick(frequency: $0, format: mono, rate: 1) }
        hitPlayer.volume = 0                      // ticks are off until switched on

        timePitch.rate = 1.0
        timePitch.pitch = 0
        clickPlayer.volume = 0                    // set from the metronome switch below

        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self = self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                self.pause()
            case .ended:
                self.sessionReady = false          // must be activated again before the next play
            @unknown default:
                break
            }
        }
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.handleConfigurationChange()
        }
        nc.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.clickPlayer.volume = self.metronomeOn ? Float(UserDefaults.standard.double(forKey: AppSettings.metronomeVolumeKey)) : 0
            if abs(self.totalHitOffset - self.appliedHitOffset) > 1e-9 { self.applyHitOffset() }
            self.applyDisplayDelayChange()
        }

        // remembered between sessions
        metronomeOn = UserDefaults.standard.bool(forKey: AppSettings.metronomeOnKey)
        clickPlayer.volume = metronomeOn ? Float(UserDefaults.standard.double(forKey: AppSettings.metronomeVolumeKey)) : 0
        appliedHitOffset = UserDefaults.standard.double(forKey: AppSettings.hitOffsetMsKey) / 1000.0

        // activate the audio session now (off the main thread), not when play is pressed
        withActiveSession { }
    }

    deinit {
        timer?.invalidate()
        seekTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: Loading

    func load(song: Song, folder: URL, notes: [SongNote] = [], hits: [DrumHit] = []) throws {
        scheduleGen += 1
        preparedPos = nil
        preparedLoop = nil
        activeLoop = nil
        preloadInfo = nil
        loopEnabled = false
        if let a = song.loopStartBar, let b = song.loopEndBar { loop = LoopRegion(startBar: a, endBar: b) } else { loop = nil }
        stopNodes()
        stopTimer()
        isPlaying = false
        errorMessage = nil

        var opened: [AVAudioFile?] = []
        var newChannels: [StemChannel] = []
        for name in StemConfig.demucsStems {
            if let fileName = song.stemFiles[name] {
                let file = try AVAudioFile(forReading: folder.appendingPathComponent(fileName))
                opened.append(file)
                newChannels.append(StemChannel(id: name, isAvailable: true))
            } else {
                opened.append(nil)
                newChannels.append(StemChannel(id: name, isAvailable: false))
            }
        }
        guard opened.contains(where: { $0 != nil }) else {
            throw SeparatorError.audio("this song has no stem files")
        }

        let shortest = opened.compactMap { $0 }.map { Double($0.length) / sampleRate }.min() ?? song.duration

        files = opened
        channels = newChannels
        self.song = song
        self.notes = notes
        duration = min(song.duration > 0 ? song.duration : shortest, shortest)
        pausedPos = 0
        position = 0
        currentBeatInBar = -1
        currentBarIndex = -1
        setRate(song.playbackRate ?? 1.0, persist: false)
        applyStretchMode()
        applyGains()
        rebuildBeats()
        setHits(hits)
        refreshIndicators(at: 0)
        withActiveSession { [weak self] in
            guard let self = self else { return }
            self.ensureEngineRunning()
            self.preparePlayback(from: self.pausedPos)
        }
    }

    func unload() {
        scheduleGen += 1
        preparedPos = nil
        preparedLoop = nil
        activeLoop = nil
        loop = nil
        loopEnabled = false
        preloadInfo = nil
        stopNodes()
        stopTimer()
        isPlaying = false
        song = nil
        files = []
        channels = []
        beats = []
        bars = []
        barBeatIndex = []
        notes = []
        rawHits = []
        hits = []
        density = []
        position = 0
        duration = 0
        pausedPos = 0
        currentBeatInBar = -1
        currentBarIndex = -1
    }

    // MARK: Transport

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard song != nil, !isPlaying else { return }
        pressHost = nowHost()
        withActiveSession { [weak self] in
            guard let self = self, self.song != nil, !self.isPlaying else { return }
            let start = self.pausedPos >= self.duration - 0.05 ? 0 : self.pausedPos
            self.startPlayback(from: start)
        }
    }

    func pause() {
        guard isPlaying else { return }
        logDriftSummary()
        pausedPos = currentPosition()
        scheduleGen += 1                       // cancels a start that is still being prepared
        stopNodes()
        stopTimer()
        isPlaying = false
        position = pausedPos
        refreshIndicators(at: pausedPos)
        preparePlayback(from: pausedPos)
    }

    // MARK: Scrubbing (dragging the progress bar): the position, bar numbers and upcoming bars follow the finger live

    private var isScrubbing = false

    func beginScrub() {
        isScrubbing = true
    }

    /// Shows `time` everywhere (position, current bar, beat dots) without touching the audio.
    func scrub(to time: Double) {
        guard song != nil else { return }
        let t = min(max(0, time), max(0, duration - 0.05))
        position = t
        refreshIndicators(at: t)
    }

    /// Finger lifted: now the audio goes there.
    func endScrub(commit time: Double) {
        isScrubbing = false
        seek(to: time)
    }

    func seek(to time: Double) {
        guard song != nil else { return }
        let target = min(max(0, time), max(0, duration - 0.05))
        if isPlaying {
            logDriftSummary()
            pressHost = nowHost()
            clickPlayer.stop()                 // the old queue belongs to the old position
            hitPlayer.stop()
            startPlayback(from: target, lead: 0.08)
        } else {
            pausedPos = target
            position = target
            refreshIndicators(at: target)
            preparePlayback(from: target)
        }
    }

    func seek(by delta: Double) {
        seek(to: currentPosition() + delta)
    }

    /// Press-and-hold support for the rewind / fast-forward buttons:
    /// a short tap skips `tapStep` seconds, holding scans `scanStep` seconds every 0.2 s.
    func seekPressBegan(scanStep: Double) {
        guard seekPressStart == nil else { return }
        seekPressStart = Date()
        seekScanning = false
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self = self, let started = self.seekPressStart,
                  Date().timeIntervalSince(started) > 0.4 else { return }
            self.seekScanning = true
            self.seek(by: scanStep)
        }
        RunLoop.main.add(t, forMode: .common)
        seekTimer = t
    }

    func seekPressEnded(tapStep: Double) {
        seekTimer?.invalidate()
        seekTimer = nil
        if !seekScanning {
            seek(by: tapStep)
        }
        seekPressStart = nil
        seekScanning = false
    }

    // MARK: Rate

    func setRate(_ newRate: Double, persist: Bool = true) {
        let r = min(max(newRate, 0.25), 2.0)
        guard abs(r - rate) > 0.0001 else { return }
        let bypassBefore = timePitch.bypass
        let positionBefore = isPlaying ? currentPosition() : pausedPos
        if isPlaying {
            // Re-anchor so the computed position stays continuous across the rate change.
            clock.setRate(r, atHost: nowHost())
            noteRateChange()
        }
        rate = r
        timePitch.rate = Float(r)
        rebuildClickBuffers()
        if bypassBefore != wantsStretchBypass {
            // Crossing 100 %: the audio path changes (the stretch unit delays the music, the pass-through does not), so the
            // players restart at the same place and the clock is rebuilt for the new path.
            timePitch.bypass = wantsStretchBypass
            if isPlaying {
                logDriftSummary()
                pressHost = nowHost()
                startPlayback(from: positionBefore, lead: 0.08)
            }
        } else if isPlaying {
            reanchorClicks()
        }
        if persist { scheduleRatePersist() }
    }

    /// Saves the practice speed with the song shortly after the last change (the -/+ buttons repeat quickly).
    private func scheduleRatePersist() {
        ratePersistWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, var s = self.song else { return }
            s.playbackRate = self.rate
            self.song = s
            self.onSongChanged?(s)
        }
        ratePersistWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// Step the playback tempo in whole BPM (the number shown in the player is song BPM x rate).
    /// Falls back to 5 % steps when the song has no usable tempo.
    func stepBPM(_ delta: Double) {
        guard let s = song else { return }
        if s.bpm >= 20 {
            setRate(((s.bpm * rate).rounded() + delta) / s.bpm)
        } else {
            setRate(rate + 0.05 * delta)
        }
    }

    /// Settings > Playhead delay changed while playing: move the drawn position at once (the sound is not affected).
    private func applyDisplayDelayChange() {
        let wanted = configuredDisplayDelay
        guard isPlaying, abs(wanted - displayDelay) > 1e-6 else { return }
        clock.delayMusic(by: wanted - displayDelay)
        displayDelay = wanted
    }

    /// The click and the ticks are stretched together with the music, so their source is pre-compressed for the current speed
    /// (they keep the length and the decay they have at 100 %). Clicks that are already queued keep the old buffers.
    private func rebuildClickBuffers() {
        normalClick = PlayerEngine.makeClick(frequency: 1_000, format: monoFormat, rate: rate)
        accentClick = PlayerEngine.makeClick(frequency: 1_600, format: monoFormat, rate: rate)
        hitTicks = tickFrequencies.map { PlayerEngine.makeTick(frequency: $0, format: monoFormat, rate: rate) }
    }

    /// The time-stretch unit is always in the path, also at exactly 100 %: one path, so the same timing at every speed.
    /// (A bypass at 100 % measured 15 ms different from the stretched path, which made 100 % a special case.)
    private var wantsStretchBypass: Bool { false }

    private func applyStretchMode() {
        if timePitch.bypass != wantsStretchBypass { timePitch.bypass = wantsStretchBypass }
    }

    // MARK: Section repeat

    /// Loop region as song times, or nil when no valid region exists.
    private var loopRegionTimes: (start: Double, end: Double)? {
        guard let l = loop, l.startBar >= 0, l.endBar < bars.count, l.startBar <= l.endBar,
              let start = barStart(l.startBar) else { return nil }
        let end = min(barEnd(l.endBar), duration)
        guard end > start + 0.05 else { return nil }
        return (max(0, start), end)
    }

    /// The loop that applies when playback starts at `pos`: only when it is switched on and the start is before the end of the region.
    private func loopTimes(for pos: Double) -> (start: Double, end: Double)? {
        guard loopEnabled, let times = loopRegionTimes, pos < times.end - 0.01 else { return nil }
        return times
    }

    private static func sameLoop(_ a: (start: Double, end: Double)?, _ b: (start: Double, end: Double)?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?): return abs(x.start - y.start) < 1e-9 && abs(x.end - y.end) < 1e-9
        default: return false
        }
    }

    func isInLoop(bar index: Int) -> Bool {
        guard let l = loop else { return false }
        return index >= l.startBar && index <= l.endBar
    }

    /// Selects whole bars `from...to` (any order) as the loop and switches it on.
    func setLoop(from first: Int, to last: Int) {
        guard !bars.isEmpty else { return }
        let a = min(max(min(first, last), 0), bars.count - 1)
        let b = min(max(max(first, last), 0), bars.count - 1)
        loop = LoopRegion(startBar: a, endBar: b)
        loopEnabled = true
        persistLoop()
        loopChanged()
    }

    func clearLoop() {
        guard loop != nil else { return }
        loop = nil
        loopEnabled = false
        persistLoop()
        loopChanged()
    }

    func toggleLoop() {
        guard loop != nil else { return }
        loopEnabled.toggle()
        loopChanged()
    }

    private func persistLoop() {
        guard var s = song else { return }
        s.loopStartBar = loop?.startBar
        s.loopEndBar = loop?.endBar
        song = s
        onSongChanged?(s)
    }

    /// The players' queues depend on the loop: schedule them again from where we are (one short gap when playing).
    private func loopChanged() {
        preparedPos = nil
        preparedLoop = nil
        if isPlaying {
            let pos = currentPosition()
            clickPlayer.stop()
            hitPlayer.stop()
            logDriftSummary()
            pressHost = nowHost()
            startPlayback(from: pos, lead: 0.08)
        } else {
            preparePlayback(from: pausedPos)
        }
    }

    // MARK: Mixer

    func setLevel(_ stem: String, _ value: Double) {
        guard let i = channels.firstIndex(where: { $0.id == stem }) else { return }
        channels[i].level = min(max(value, 0), 1)
        applyGains()
    }

    func toggleMute(_ stem: String) {
        guard let i = channels.firstIndex(where: { $0.id == stem }) else { return }
        channels[i].muted.toggle()
        applyGains()
    }

    func toggleSolo(_ stem: String) {
        guard let i = channels.firstIndex(where: { $0.id == stem }) else { return }
        channels[i].soloed.toggle()
        applyGains()
    }

    func applyPreset(_ preset: MixPreset) {
        for i in channels.indices {
            channels[i].soloed = false
            switch preset {
            case .all:
                channels[i].muted = false
            case .drumsOnly:
                channels[i].muted = channels[i].id != "drums"
            case .minusDrums:
                channels[i].muted = channels[i].id == "drums"
            }
        }
        applyGains()
    }

    private func applyGains() {
        let anySolo = channels.contains { $0.soloed && $0.isAvailable }
        for (i, ch) in channels.enumerated() where i < players.count {
            var gain = ch.level
            if !ch.isAvailable || ch.muted { gain = 0 }
            else if anySolo && !ch.soloed { gain = 0 }
            players[i].volume = Float(gain)
        }
    }

    // MARK: Metronome / tempo

    var usesDetectedBeats: Bool {
        !(song?.detectedBeats ?? []).isEmpty
    }

    func setMetronome(_ on: Bool) {
        metronomeOn = on
        UserDefaults.standard.set(on, forKey: AppSettings.metronomeOnKey)
        clickPlayer.volume = on ? Float(UserDefaults.standard.double(forKey: AppSettings.metronomeVolumeKey)) : 0
        if on && isPlaying {
            clickScheduledUntil = renderPosition()
            scheduleClicks()
        }
    }

    /// Edit the manual beat grid of the loaded song (and persist it through `onSongChanged`).
    func updateTempo(bpm: Double? = nil, offset: Double? = nil, beatsPerBar: Int? = nil) {
        guard var s = song else { return }
        if let bpm = bpm { s.bpm = min(max(bpm, 30), 300) }
        if let offset = offset { s.beatOffset = offset }
        if let beatsPerBar = beatsPerBar { s.beatsPerBar = min(max(beatsPerBar, 1), 12) }
        song = s
        rebuildBeats()
        if isPlaying && metronomeOn { reanchorClicks() }
        refreshIndicators(at: currentPosition())
        onSongChanged?(s)
    }

    // MARK: Correcting detected beats

    /// Change the number of beats per bar, keeping the first downbeat where it is.
    func setBeatsPerBar(_ m: Int) {
        guard let s = song else { return }
        if let detected = s.detectedBeats, !detected.isEmpty {
            let relabeled = BeatTools.relabel(detected, beatsPerBar: m, downbeatIndex: BeatTools.downbeatIndex(detected))
            commitDetected(relabeled, beatsPerBar: min(max(m, 1), 12))
        } else {
            updateTempo(beatsPerBar: m)
        }
    }

    /// The beat nearest to the playhead becomes a downbeat (bar 1 of a new phase).
    func setDownbeatHere() {
        guard let s = song, let detected = s.detectedBeats, !detected.isEmpty,
              let d = BeatTools.nearestIndex(beats, to: currentPosition()) else { return }
        commitDetected(BeatTools.relabel(detected, beatsPerBar: s.beatsPerBar, downbeatIndex: d - beatPrefix))
    }

    /// Moves the metronome's high beep (the accent) one beat earlier (-1) or later (+1). Only the accent moves: the bar
    /// grid, the bar numbers and the transcription stay where they are. To move the bar lines themselves (which beat is
    /// "1") use `setDownbeatHere` / "Beat 1 = here".
    func shiftMetronomeAccent(by delta: Int) {
        guard var s = song else { return }
        let n = (s.accentBeatShift ?? 0) + delta
        s.accentBeatShift = n == 0 ? nil : n
        song = s
        if isPlaying && metronomeOn { reanchorClicks() }
        onSongChanged?(s)
    }

    /// Moves every bar line one beat earlier / later in the VIEW: chooses which beat is shown as "1". The notes, bar
    /// numbers, loops and the drawn playhead follow the new bar structure; NO audio timing changes - hit times, clicks
    /// and hit ticks keep their places. The fix when a song's upbeat is drawn as beat 1 but really is, say, beat 3.
    func shiftDownbeat(by delta: Int) {
        guard let s = song, let detected = s.detectedBeats, !detected.isEmpty else { return }
        let d = BeatTools.downbeatIndex(detected) + delta
        commitDetected(BeatTools.relabel(detected, beatsPerBar: s.beatsPerBar, downbeatIndex: d))
    }

    /// The beat nearest to `time` becomes a downbeat (long-press on a beat in the Study grid: any beat, not only each 4th bar).
    func setDownbeat(nearTime time: Double) {
        guard let s = song, let detected = s.detectedBeats, !detected.isEmpty,
              let d = BeatTools.nearestIndex(beats, to: time) else { return }
        commitDetected(BeatTools.relabel(detected, beatsPerBar: s.beatsPerBar, downbeatIndex: d - beatPrefix))
    }

    /// Moves the transcription by one whole beat (direction -1 / +1). It is kept as a beat count next to the fine value,
    /// so the fine slider keeps its full range after a beat step. The beat grid is not touched.
    func shiftHitsByBeat(_ direction: Int) {
        guard var s = song else { return }
        let n = (s.hitBeatShift ?? 0) + direction
        s.hitBeatShift = n == 0 ? nil : n
        song = s
        applyHitOffset()
        onSongChanged?(s)
    }

    var songHitBeatShift: Int { song?.hitBeatShift ?? 0 }

    /// Back to the global default only: no beats, no fine value.
    func resetSongHitTiming() {
        guard var s = song else { return }
        s.hitBeatShift = nil
        s.hitOffsetMs = nil
        song = s
        applyHitOffset()
        onSongChanged?(s)
    }

    func doubleTempo() {
        guard let s = song, let detected = s.detectedBeats, !detected.isEmpty else { return }
        commitDetected(BeatTools.doubled(detected, beatsPerBar: s.beatsPerBar))
    }

    func halveTempo() {
        guard let s = song, let detected = s.detectedBeats, !detected.isEmpty else { return }
        commitDetected(BeatTools.halved(detected, beatsPerBar: s.beatsPerBar))
    }

    /// Moves the whole grid (detected beats or manual grid) by `seconds`.
    func shiftGrid(by seconds: Double) {
        guard let s = song else { return }
        if let detected = s.detectedBeats, !detected.isEmpty {
            commitDetected(BeatTools.shifted(detected, by: seconds))
        } else {
            updateTempo(offset: s.beatOffset + seconds)
        }
    }

    func nudgeBeats(milliseconds: Double) {
        guard let s = song, let detected = s.detectedBeats, !detected.isEmpty else { return }
        commitDetected(BeatTools.shifted(detected, by: milliseconds / 1000.0))
    }

    /// Drop the detected beats and fall back to the manual BPM grid.
    func useManualGrid() {
        guard var s = song else { return }
        s.detectedBeats = nil
        s.beatOffset = BeatTools.barStarts(beats).first ?? 0
        song = s
        rebuildBeats()
        if isPlaying && metronomeOn { reanchorClicks() }
        refreshIndicators(at: currentPosition())
        onSongChanged?(s)
    }

    /// Make the bar under the playhead show as bar 1.
    func setBarNumberHere() {
        guard var s = song, currentBarIndex >= 0 else { return }
        s.barShift = -currentBarIndex
        song = s
        persistNotes()           // refresh the informational bar numbers in notes.json
        onSongChanged?(s)
    }

    /// A fresh analysis result was stored elsewhere; show it.
    func replaceSong(_ s: Song) {
        song = s
        applyHitOffset()
        rebuildBeats()
        if isPlaying && metronomeOn { reanchorClicks() }
        refreshIndicators(at: currentPosition())
        persistNotes()
    }

    private func commitDetected(_ newBeats: [Beat], beatsPerBar: Int? = nil) {
        guard var s = song else { return }
        s.detectedBeats = newBeats
        if let m = beatsPerBar { s.beatsPerBar = m }
        s.bpm = (BeatTools.bpm(newBeats) * 10).rounded() / 10
        song = s
        rebuildBeats()
        if isPlaying && metronomeOn { reanchorClicks() }
        refreshIndicators(at: currentPosition())
        persistNotes()
        onSongChanged?(s)
    }

    private func rebuildBeats() {
        guard let s = song else {
            beats = []
            bars = []
            return
        }
        let base: [Beat]
        if let detected = s.detectedBeats, !detected.isEmpty {
            base = detected
        } else {
            base = BeatGrid.make(bpm: s.bpm, offset: s.beatOffset, beatsPerBar: s.beatsPerBar, duration: duration)
        }
        let shift = (s.metronomeOffsetMs ?? 0) / 1000.0
        let placed = abs(shift) > 1e-9 ? BeatTools.shifted(base, by: shift) : base
        if let detected = s.detectedBeats, !detected.isEmpty {
            // the whole song gets bars: a silent intro shows as empty bars, the click keeps ticking in silent parts, bar 1 is
            // the bar the song starts in
            let full = BeatTools.covering(placed, beatsPerBar: s.beatsPerBar, duration: duration)
            beats = full.beats
            beatPrefix = full.prefix
        } else {
            beats = placed
            beatPrefix = 0
        }
        let layout = BeatTools.barLayout(beats)
        bars = layout.starts
        barBeatIndex = layout.beatIndex
        // whole-beat transcription shifts follow the tempo
        if abs(totalHitOffset - appliedHitOffset) > 1e-9 { applyHitOffset() }
    }

    /// The beat list currently driving the metronome and bar lines (detected or manual grid).
    var currentBeats: [Beat] { beats }

    // MARK: Drum hits (transcription)

    /// Global "hit timing offset" (Settings) plus this song's own nudge, in seconds.
    var totalHitOffset: Double {
        let bpm = BeatTools.bpm(beats)
        return HitTiming.totalMs(global: UserDefaults.standard.double(forKey: AppSettings.hitOffsetMsKey),
                                 beatShift: song?.hitBeatShift ?? 0,
                                 bpm: bpm > 0 ? bpm : (song?.bpm ?? 0),
                                 fineMs: song?.hitOffsetMs ?? 0) / 1000.0
    }

    var songHitOffsetMs: Double { song?.hitOffsetMs ?? 0 }

    /// `newHits` are the raw transcription times; the global offset and the song's nudge are added for display,
    /// the metronome-independent hit ticks and the MIDI export.
    func setHits(_ newHits: [DrumHit]) {
        rawHits = newHits.sorted { $0.time < $1.time }
        applyHitOffset()
    }

    private func applyHitOffset() {
        let offset = totalHitOffset
        appliedHitOffset = offset
        hits = rawHits.map { DrumHit(time: max(0, $0.time + offset), cls: $0.cls, strength: $0.strength) }
        density = DrumTranscriber.density(hits: hits, duration: duration)
        if isPlaying && hitTickOn { reanchorHitTicks() }
    }

    /// Moves only the transcription (not the beat grid / metronome) by `ms`, saved with the song.
    func nudgeHits(by ms: Double) {
        setSongHitOffset((song?.hitOffsetMs ?? 0) + ms)
    }

    /// `persist: false` while a slider is being dragged (live, not saved); `commitTimingEdit()` saves when it is released.
    func setSongHitOffset(_ ms: Double, persist: Bool = true) {
        guard var s = song else { return }
        s.hitOffsetMs = abs(ms) < 0.0005 ? nil : (ms * 10).rounded() / 10
        song = s
        applyHitOffset()
        if persist { onSongChanged?(s) }
    }

    /// Shift of the beat grid (bar lines + click) of this song in ms, for aligning the metronome with the audio.
    var metronomeOffsetMs: Double { song?.metronomeOffsetMs ?? 0 }

    func setMetronomeOffsetMs(_ ms: Double, persist: Bool = true) {
        guard var s = song else { return }
        let rounded = (ms * 10).rounded() / 10
        s.metronomeOffsetMs = abs(rounded) < 0.05 ? nil : rounded
        song = s
        rebuildBeats()
        if isPlaying && metronomeOn { reanchorClicks() }
        refreshIndicators(at: currentPosition())
        if persist { commitTimingEdit() }
    }

    /// Whole beats the metronome's high beep is moved from the downbeat (the Align panel's metronome -beat/+beat).
    var metronomeAccentShift: Int { song?.accentBeatShift ?? 0 }

    /// Back to grid 0 ms and the high beep on the downbeat (the metronome row's "0" button).
    func resetMetronomeTiming() {
        guard var s = song else { return }
        s.metronomeOffsetMs = nil
        s.accentBeatShift = nil
        song = s
        rebuildBeats()
        if isPlaying && metronomeOn { reanchorClicks() }
        refreshIndicators(at: currentPosition())
        commitTimingEdit()
    }

    /// Saves the current timing offsets of the song (called when a timing slider is released).
    func commitTimingEdit() {
        guard let s = song else { return }
        persistNotes()           // bar indices of the notes depend on the beat grid
        onSongChanged?(s)
    }

    // MARK: Audible hit ticks (to hear whether the transcription lines up with the music)

    func setHitTicks(_ on: Bool) {
        hitTickOn = on
        hitPlayer.volume = on ? 0.6 : 0
        if on && isPlaying {
            hitScheduledUntil = renderPosition()
            scheduleHitTicks()
        }
    }

    private func lowerBoundHits(_ time: Double) -> Int {
        var lo = 0
        var hi = hits.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if hits[mid].time < time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Hit ticks are scheduled like the clicks: on the players' sample timeline, ahead of what has been rendered.
    private func reanchorHitTicks() {
        scheduleHitTicks()
    }

    private func scheduleHitTicks(initial: Bool = false) {
        guard hitTickOn, isPlaying, !hits.isEmpty else { return }
        let plan = MediaSchedule.plan(count: hits.count, time: { self.hits[$0].time },
                                      mediaStart: mediaStart, render: initial ? mediaStart : renderPosition(),
                                      scheduledUntil: hitScheduledUntil, initial: initial, sampleRate: sampleRate,
                                      loop: activeLoop)
        for event in plan.events {
            let tick = hitTicks[min(max(hits[event.index].cls, 0), hitTicks.count - 1)]
            hitPlayer.scheduleBuffer(tick, at: AVAudioTime(sampleTime: event.frame, atRate: sampleRate),
                                     options: [], completionHandler: nil)
        }
        hitScheduledUntil = plan.scheduledUntil
    }

    /// Hits inside bar `index` (from its downbeat up to the next one).
    func hitsInBar(_ index: Int) -> [DrumHit] {
        guard let start = barStart(index) else { return [] }
        let end = barEnd(index)
        var lo = 0
        var hi = hits.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if hits[mid].time < start - 0.02 { lo = mid + 1 } else { hi = mid }
        }
        var out: [DrumHit] = []
        var i = lo
        while i < hits.count && hits[i].time < end - 0.02 {
            out.append(hits[i])
            i += 1
        }
        return out
    }

    /// Beat times inside bar `index`, followed by the bar's end time. Used to place hits on a bar's beat grid.
    func beatTimesInBar(_ index: Int) -> [Double] {
        guard barBeatIndex.indices.contains(index) else { return [] }
        let s = barBeatIndex[index]
        let e = index + 1 < barBeatIndex.count ? barBeatIndex[index + 1] : beats.count
        var times = beats[s..<e].map { $0.time }
        times.append(barEnd(index))
        return times
    }

    /// Slot (0-based) inside bar `index` where the metronome's high beep falls; nil when the accent is on the downbeat.
    func accentSlot(inBar index: Int) -> Int? {
        guard let s = song else { return nil }
        let label = BeatTools.accentLabel(shift: s.accentBeatShift ?? 0, beatsPerBar: s.beatsPerBar)
        guard label != 0, barBeatIndex.indices.contains(index) else { return nil }
        let start = barBeatIndex[index]
        let end = index + 1 < barBeatIndex.count ? barBeatIndex[index + 1] : beats.count
        for j in start..<end where beats[j].beatInBar == label { return j - start }
        return nil
    }

    private func lowerBound(_ time: Double) -> Int {
        var lo = 0
        var hi = beats.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if beats[mid].time < time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Media position the players have rendered so far (what clicks and ticks must be scheduled behind). The players' own frame
    /// counter follows the music (checked in the playback log: "counter follows the music"), also at other speeds.
    private func renderPosition() -> Double {
        guard isPlaying else { return mediaStart }
        if let snap = playerSnapshot() {
            return mediaStart + snap.seconds + max(0, nowHost() - snap.host) * rate
        }
        return mediaStart
    }

    /// Re-evaluates what must still be queued (after tempo, offset or beat changes). Clicks that were already handed to the
    /// players (at most `scheduleAhead` seconds) play as scheduled; from there on the new beat times apply.
    private func reanchorClicks() {
        scheduleClicks()
        scheduleHitTicks()
    }

    /// Hands every click in the next 0.4 media seconds to the click player, on the music's own sample timeline.
    private func scheduleClicks(initial: Bool = false) {
        guard metronomeOn, isPlaying, !beats.isEmpty else { return }
        let offset = UserDefaults.standard.double(forKey: AppSettings.clickOffsetMsKey) / 1000.0
        let plan = MediaSchedule.plan(count: beats.count, time: { self.beats[$0].time + offset },
                                      mediaStart: mediaStart, render: initial ? mediaStart : renderPosition(),
                                      scheduledUntil: clickScheduledUntil, initial: initial, sampleRate: sampleRate,
                                      loop: activeLoop)
        let accentLabel = BeatTools.accentLabel(shift: song?.accentBeatShift ?? 0,
                                                beatsPerBar: song?.beatsPerBar ?? 4)
        for event in plan.events {
            let buffer = beats[event.index].beatInBar == accentLabel ? accentClick : normalClick
            clickPlayer.scheduleBuffer(buffer, at: AVAudioTime(sampleTime: event.frame, atRate: sampleRate),
                                       options: [], completionHandler: nil)
        }
        clickScheduledUntil = plan.scheduledUntil
    }

    /// Updates the beat-in-bar and bar counters for a position (works while playing and while paused).
    private func refreshIndicators(at pos: Double) {
        var beatValue = -1
        if !beats.isEmpty {
            let idx = lowerBound(pos + 0.0005) - 1       // last beat at or before pos
            if idx >= 0 { beatValue = beats[idx].beatInBar }
        }
        if beatValue != currentBeatInBar { currentBeatInBar = beatValue }
        let barIdx = barIndex(at: pos)
        if barIdx != currentBarIndex { currentBarIndex = barIdx }
    }

    // MARK: Bars

    /// Index of the bar containing `time` (last bar start at or before it), -1 before the first bar.
    func barIndex(at time: Double) -> Int {
        var lo = 0
        var hi = bars.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if bars[mid] <= time + 0.02 { lo = mid + 1 } else { hi = mid }
        }
        return lo - 1
    }

    /// Bar number shown to the user (1-based, adjustable with `setBarNumberHere`).
    func barNumber(forIndex index: Int) -> Int {
        index + 1 + (song?.barNumberShift ?? 0)
    }

    func barStart(_ index: Int) -> Double? {
        bars.indices.contains(index) ? bars[index] : nil
    }

    func barEnd(_ index: Int) -> Double {
        index + 1 < bars.count ? bars[index + 1] : duration
    }

    /// Jump to a flag. Settings can add a run-up of some bars before the flagged bar.
    func seekToNote(_ note: SongNote) {
        let index = barIndex(at: note.time)
        guard index >= 0 else {
            seek(to: note.time)
            return
        }
        let runUp = max(0, UserDefaults.standard.integer(forKey: AppSettings.jumpRunUpBarsKey))
        seekToBar(max(index - runUp, 0))
    }

    func seekToBar(_ index: Int) {
        if let t = barStart(index) { seek(to: t) }
    }

    // MARK: Notes (time-anchored; shown on the bar that contains them)

    func notesInBar(_ index: Int) -> [SongNote] {
        notes.filter { barIndex(at: $0.time) == index }
    }

    func addNote(_ text: String, atBarIndex index: Int, colorName: String? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, song != nil else { return }
        let time = barStart(index) ?? currentPosition()
        notes.append(SongNote(id: UUID(), time: time, text: trimmed, bar: nil, colorName: colorName))
        persistNotes()
    }

    func updateNote(_ id: UUID, text: String, barIndex index: Int?, colorName: String?) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            notes.remove(at: i)
        } else {
            notes[i].text = trimmed
            notes[i].colorName = colorName
            if let index = index, let t = barStart(index) { notes[i].time = t }
        }
        persistNotes()
    }

    /// One-tap note while drumming: a preset flag on the current bar.
    func addQuickNote(_ preset: NotePreset) {
        guard song != nil, !bars.isEmpty else { return }
        addNote(preset.text, atBarIndex: max(currentBarIndex, 0), colorName: preset.color.rawValue)
    }

    /// Color of a bar's first note (nil when the bar has no note).
    func noteColor(inBar index: Int) -> Color? {
        notesInBar(index).first.map { FlagColor.color(named: $0.colorName) }
    }

    func deleteNote(_ id: UUID) {
        notes.removeAll { $0.id == id }
        persistNotes()
    }

    private func persistNotes() {
        notes.sort { $0.time < $1.time }
        for i in notes.indices {
            let idx = barIndex(at: notes[i].time)
            notes[i].bar = idx >= 0 ? barNumber(forIndex: idx) : nil
        }
        if let s = song { onNotesChanged?(s.id, notes) }
    }

    /// Plain-text timecode list for sharing, e.g. "Bar 33 | 1:23.4 | Fill into the chorus".
    func notesExportText() -> String {
        NotesExport.text(title: song?.title ?? "Notes", notes: notes,
                         map: BarMap(beats: beats, numberShift: song?.barNumberShift ?? 0))
    }

    // MARK: Core playback

    /// Seconds of every stem decoded into memory ahead of a start. Idle (paused / loaded) the longer head is prepared,
    /// a start that has to schedule on demand (seek while playing) uses the shorter one so it begins sooner.
    private static let preloadSeconds = 4.0
    private static let onDemandPreloadSeconds = 1.5
    /// How far ahead of the play call the players are told to start (room for main-thread jitter).
    private static let startLead = 0.06

    /// Decoded head of the stems that were scheduled for `startFrame`.
    private struct PreloadInfo {
        var startFrame: AVAudioFramePosition
        var headSeconds: Double
        var decodeMs: Double
    }

    /// Starts playback at `pos`. If the stems were already scheduled for that position (they are, whenever playback is
    /// stopped) the players start immediately; otherwise scheduling happens on a background queue first.
    private func startPlayback(from pos: Double, lead: Double = PlayerEngine.startLead) {
        guard engine.isRunning else {
            ensureEngineRunning()
            guard engine.isRunning else { return }
            startPlayback(from: pos, lead: lead)
            return
        }
        let wantedLoop = loopTimes(for: pos)
        if let prepared = preparedPos, abs(prepared - pos) < 1e-6, PlayerEngine.sameLoop(preparedLoop, wantedLoop) {
            beginPlayers(from: pos, lead: lead, prepared: true)
            return
        }
        scheduleOnQueue(from: pos, head: PlayerEngine.onDemandPreloadSeconds, loop: wantedLoop) { [weak self] scheduled in
            guard let self = self else { return }
            if scheduled > 0 {
                self.beginPlayers(from: pos, lead: lead, prepared: false)
            } else {
                self.finishPlayback()
            }
        }
    }

    /// Schedules the stems for `pos` without starting them, so a later play press is instant.
    private func preparePlayback(from pos: Double) {
        guard song != nil, engine.isRunning, !isPlaying else { return }
        scheduleOnQueue(from: pos, head: PlayerEngine.preloadSeconds, loop: loopTimes(for: pos)) { _ in }
    }

    /// Stops the players and schedules the audio of every stem from `pos`: the first `head` seconds as decoded memory
    /// buffers (nothing left to read or decode when the players start), the rest streamed from the file.
    /// Runs on `prepQueue` so the main thread (UI, timers) is never blocked by file access; `done` is called on the
    /// main thread with the stem count.
    private func scheduleOnQueue(from pos: Double, head: Double, loop: (start: Double, end: Double)?,
                                 done: @escaping (Int) -> Void) {
        scheduleGen += 1
        let gen = scheduleGen
        preparedPos = nil
        preparedLoop = nil
        preloadInfo = nil
        let files = self.files
        let players = self.players
        let sr = sampleRate
        let startFrame = AVAudioFramePosition(pos * sr)
        let headFrames = AVAudioFramePosition(head * sr)
        PlayerEngine.prepQueue.async { [weak self] in
            let began = Date()
            for player in players { player.stop() }
            var scheduled = 0
            var longestHead = 0
            for (i, file) in files.enumerated() {
                guard let file = file, i < players.count else { continue }
                // first pass: from the start position to the end of the song, or to the end of the section when looping
                let loopEndFrame = loop.map { min(file.length, AVAudioFramePosition($0.end * sr)) }
                let firstEnd = loopEndFrame ?? file.length
                let total = firstEnd - startFrame
                guard total > 0 else { continue }
                var cursor = startFrame
                if let buffer = PlayerEngine.readHead(of: file, from: startFrame, frames: min(total, headFrames), sampleRate: sr) {
                    players[i].scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
                    cursor += AVAudioFramePosition(buffer.frameLength)
                    longestHead = max(longestHead, Int(buffer.frameLength))
                }
                let rest = firstEnd - cursor
                if rest > 0 {
                    players[i].scheduleSegment(file,
                                               startingFrame: cursor,
                                               frameCount: AVAudioFrameCount(rest),
                                               at: nil,
                                               completionHandler: nil)
                }
                // then the section over and over: kept in memory and repeated by the player itself, so there is no gap at the wrap
                if let loop = loop, let endFrame = loopEndFrame {
                    let startOfLoop = AVAudioFramePosition(loop.start * sr)
                    let frames = endFrame - startOfLoop
                    if frames > 0 {
                        if Double(frames) / sr <= PlayerEngine.maxLoopMemorySeconds,
                           let region = PlayerEngine.readHead(of: file, from: startOfLoop, frames: frames, sampleRate: sr) {
                            players[i].scheduleBuffer(region, at: nil, options: .loops, completionHandler: nil)
                        } else {
                            // too long for memory (or an unusual format): the same stretch of the file, queued repeatedly
                            for _ in 0..<6 {
                                players[i].scheduleSegment(file, startingFrame: startOfLoop, frameCount: AVAudioFrameCount(frames),
                                                           at: nil, completionHandler: nil)
                            }
                        }
                    }
                }
                players[i].prepare(withFrameCount: 32_768)
                scheduled += 1
            }
            let info = PreloadInfo(startFrame: startFrame,
                                   headSeconds: Double(longestHead) / sr,
                                   decodeMs: Date().timeIntervalSince(began) * 1000)
            DispatchQueue.main.async {
                guard let self = self, gen == self.scheduleGen else { return }
                if scheduled > 0 {
                    self.preparedPos = pos
                    self.preparedLoop = loop
                    self.preloadInfo = longestHead > 0 ? info : nil
                }
                done(scheduled)
            }
        }
    }

    /// Reads `frames` frames of a stem starting at `startFrame` into memory, through a separate file object so the
    /// player's own streaming of `file` is never disturbed. nil when the stem is not plain 44.1 kHz stereo (then the
    /// whole stem is streamed from the file as before).
    private static func readHead(of file: AVAudioFile, from startFrame: AVAudioFramePosition,
                                 frames: AVAudioFramePosition, sampleRate: Double) -> AVAudioPCMBuffer? {
        guard frames > 0 else { return nil }
        let format = file.processingFormat
        guard format.sampleRate == sampleRate, format.channelCount == 2,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else { return nil }
        guard let reader = try? AVAudioFile(forReading: file.url) else { return nil }
        reader.framePosition = startFrame
        let capacity = AVAudioFrameCount(frames)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: capacity) else { return nil }
        do {
            try reader.read(into: buffer, frameCount: capacity)
        } catch {
            return nil
        }
        return buffer.frameLength > 0 ? buffer : nil
    }

    /// Starts the (already scheduled) players on a common host time and sets the timeline clock.
    private func beginPlayers(from pos: Double, lead: Double, prepared: Bool) {
        ensureEngineRunning()
        guard engine.isRunning else { return }
        applyStretchMode()
        let callHost = nowHost()
        let startHost = callHost + lead
        let when = AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: startHost))
        // Every player starts on the same host time, so all of them share ONE sample timeline (frame 0 = the start position).
        // The metronome click and the hit ticks are queued on that timeline below, through the same mixer and stretch unit as the music.
        clickPlayer.stop()
        hitPlayer.stop()
        for player in players {
            player.play(at: when)
        }
        clickPlayer.play(at: when)
        hitPlayer.play(at: when)

        // What is DRAWN follows the clock: the music becomes audible after the stretch latency and the hardware output latency.
        let latency = timePitch.auAudioUnit.latency + AVAudioSession.sharedInstance().outputLatency
        displayDelay = configuredDisplayDelay
        clock = PlaybackClock(anchorHost: startHost + latency + displayDelay, anchorPos: pos, rate: rate)
        preparedPos = nil
        let preload = preloadInfo
        preloadInfo = nil

        isPlaying = true
        position = pos
        mediaStart = pos
        clickScheduledUntil = pos
        hitScheduledUntil = pos
        activeLoop = preparedLoop.map { LoopMap(start: $0.start, end: $0.end, mediaStart: pos) }
        preparedLoop = nil
        startTimer()
        scheduleClicks(initial: true)
        scheduleHitTicks(initial: true)
        beginStartMeasurement(pos: pos, callHost: callHost, startHost: startHost, latency: latency,
                              prepared: prepared, preload: preload)
    }

    private func stopNodes() {
        cancelStartMeasurement()
        for player in players { player.stop() }
        clickPlayer.stop()
        hitPlayer.stop()
    }

    private func finishPlayback() {
        logDriftSummary()
        activeLoop = nil
        scheduleGen += 1
        stopNodes()
        stopTimer()
        isPlaying = false
        pausedPos = 0
        position = 0
        refreshIndicators(at: 0)
        preparePlayback(from: 0)
    }

    func currentPosition() -> Double {
        guard isPlaying else { return pausedPos }
        let p = clock.position(atHost: nowHost())
        if let loop = activeLoop {
            return loop.media(forTimeline: max(0, p - mediaStart))      // the timeline never wraps, the song position does
        }
        return min(max(p, clock.anchorPos), duration)
    }

    private func tick() {
        guard isPlaying else { return }
        let pos = currentPosition()
        if activeLoop == nil && pos >= duration - 0.03 {
            finishPlayback()
            return
        }
        if !isScrubbing {
            position = pos
            refreshIndicators(at: pos)
        }
        if metronomeOn { scheduleClicks() }
        if hitTickOn { scheduleHitTicks() }
        let now = nowHost()
        if now >= nextDriftCheckHost {
            nextDriftCheckHost = now + 0.25
            driftCheck()
        }
    }

    private func startTimer() {
        stopTimer()
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: Start and drift measurement
    //
    // The clock above is a prediction (requested start time + stretch latency + hardware output latency + the playhead delay (display only)).
    // These checks compare it with what the players really did, and everything is written to the playback log:
    //  1. Late start: right after the players start, their own frame counter says when they really began. If that is
    //     25 ms or more later than requested (play(at:) honoured late), the clock and the clicks move to match.
    //  2. Drift: every 250 ms the frame counter is compared with the clock. Slow divergence (host clock vs audio clock,
    //     starvation) of more than 10 ms is corrected; a summary is logged when playback stops.
    // (Audio taps behind the stretch unit were tried to measure the heard start; they read 0.8-1.2 s too late even with
    // the unit bypassed, so that approach was dropped.)

    private struct StartInfo {
        var pressHost: Double
        var callHost: Double
        var startHost: Double
        var latency: Double
        var pos: Double
        var rate: Double
        var prepared: Bool
        var appliedLate = 0.0
    }

    private static let lateStartThreshold = 0.025
    private static let driftCorrectionThreshold = 0.010
    private static let driftIgnoreAbove = 0.5

    private func beginStartMeasurement(pos: Double, callHost: Double, startHost: Double, latency: Double,
                                       prepared: Bool, preload: PreloadInfo?) {
        cancelStartMeasurement()
        let press = pressHost ?? callHost
        pressHost = nil
        startInfo = StartInfo(pressHost: press, callHost: callHost, startHost: startHost, latency: latency,
                              pos: pos, rate: rate, prepared: prepared)
        frameEstimator.reset()
        nodeBaseline = nil
        lastRateChangeHost = callHost
        nextDriftCheckHost = startHost + 1.0
        driftCorrections = 0
        driftMaxAbs = 0
        nodeStartPending = true

        let defaults = UserDefaults.standard
        diag(String(format: "settings in effect: playhead delay %.0f ms, click timing %.0f ms, song metronome shift %+.1f ms, transcription total %+.0f ms, speed %.0f %%",
                    defaults.double(forKey: AppSettings.displayDelayMsKey), defaults.double(forKey: AppSettings.clickOffsetMsKey),
                    metronomeOffsetMs, totalHitOffset * 1000, rate * 100))

        let preloadText = preload.map { String(format: ", %.1f s decoded in %.0f ms", $0.headSeconds, $0.decodeMs) } ?? ", no memory preload"
        diag(String(format: "start at %.1f s (%@, stretch unit %@): press -> play call +%.0f ms, start lead %.0f ms, stretch latency %.0f ms%@",
                    pos, prepared ? "prepared" : "scheduled on demand", timePitch.bypass ? "bypassed" : "in path",
                    (callHost - press) * 1000, (startHost - callHost) * 1000, latency * 1000, preloadText))

        let t = Timer(timeInterval: 0.004, repeats: true) { [weak self] _ in self?.pollFirstSnapshot() }
        RunLoop.main.add(t, forMode: .common)
        startSnapTimer = t
    }

    private func cancelStartMeasurement() {
        stopStartSnapTimer()
        nodeStartPending = false
    }

    private func stopStartSnapTimer() {
        startSnapTimer?.invalidate()
        startSnapTimer = nil
    }

    /// What the first stem player has rendered since it started: (host time of that render cycle, player seconds).
    /// nil while it has not rendered anything yet.
    private func playerSnapshot() -> (host: Double, seconds: Double)? {
        guard let i = files.firstIndex(where: { $0 != nil }), i < players.count else { return nil }
        let player = players[i]
        guard player.isPlaying,
              let node = player.lastRenderTime, node.isHostTimeValid, node.isSampleTimeValid,
              let played = player.playerTime(forNodeTime: node), played.isSampleTimeValid,
              played.sampleTime > 0, played.sampleRate > 0 else { return nil }
        return (AVAudioTime.seconds(forHostTime: node.hostTime), Double(played.sampleTime) / played.sampleRate)
    }

    /// Polled every 4 ms right after a start until the player has rendered its first frames.
    private func pollFirstSnapshot() {
        guard isPlaying, nodeStartPending, let s = startInfo else {
            stopStartSnapTimer()
            return
        }
        if let snap = playerSnapshot() {
            stopStartSnapTimer()
            nodeStartPending = false
            guard abs(rate - s.rate) < 1e-9 else { return }
            // audible position according to the player's own counter, minus what the stretch unit is known to hold back
            let nodeAudible = s.pos + snap.seconds - (s.latency + displayDelay) * s.rate
            let late = (clock.position(atHost: snap.host) - nodeAudible) / s.rate
            if late >= PlayerEngine.lateStartThreshold {
                clock.delayMusic(by: late)
                startInfo?.appliedLate = late
                reanchorClicks()
                diag(String(format: "players started %+.0f ms later than requested: clock moved to match", late * 1000))
            } else if late < 0 {
                diag(String(format: "players' counter is %.0f ms ahead of the request (read-ahead of the stretch unit; not applied)", -late * 1000))
            } else {
                diag(String(format: "players started %+.0f ms vs requested (within tolerance)", late * 1000))
            }
        } else if nowHost() > s.startHost + 1.5 {
            stopStartSnapTimer()
            nodeStartPending = false
            diag("players reported no render time within 1.5 s of the start: late-start and drift checks unavailable")
        }
    }

    private func noteRateChange() {
        lastRateChangeHost = nowHost()
        frameEstimator.reset()
        nodeBaseline = nil
    }

    /// Every 250 ms: compares the clock with the players' own frame counter. The comparison is relative to a baseline
    /// taken 1.5 s after a start or a rate change, so a constant read-ahead of the stretch unit cancels out and only
    /// real divergence is corrected.
    private func driftCheck() {
        guard isPlaying, !nodeStartPending, let s = startInfo, let snap = playerSnapshot() else { return }
        frameEstimator.add(host: snap.host, seconds: snap.seconds)
        guard snap.host - lastRateChangeHost > 1.5, let slope = frameEstimator.slope else { return }
        let domain = FrameDomain.classify(ratio: slope, rate: rate)
        guard domain == .media || domain == .ambiguous else { return }
        let nodeAudible = s.pos + snap.seconds - (s.latency + displayDelay) * rate
        let d = clock.position(atHost: snap.host) - nodeAudible
        guard let base = nodeBaseline else {
            nodeBaseline = d
            return
        }
        let divergence = (d - base) / rate          // host seconds the clock is ahead of the music
        driftMaxAbs = max(driftMaxAbs, abs(divergence))
        if abs(divergence) > PlayerEngine.driftIgnoreAbove {
            diag(String(format: "clock and players differ by %+.0f ms at %.1f s: too large, not corrected (new baseline taken)", divergence * 1000, position))
            nodeBaseline = nil
        } else if abs(divergence) > PlayerEngine.driftCorrectionThreshold {
            clock.delayMusic(by: divergence)
            driftCorrections += 1
            reanchorClicks()
            diag(String(format: "drift %+.1f ms at %.1f s: clock and clicks corrected (%ld so far)", divergence * 1000, position, driftCorrections))
        }
    }

    /// One line when playback stops (or restarts): how the players' clock ran against the host clock.
    private func logDriftSummary() {
        guard isPlaying, startInfo != nil, let slope = frameEstimator.slope, frameEstimator.span >= 3 else { return }
        let domain = FrameDomain.classify(ratio: slope, rate: rate)
        let ppmText: String
        if let ppm = FrameRateEstimator.driftPPM(ratio: slope, rate: rate, domain: domain) {
            ppmText = String(format: "%+.0f ppm", ppm)
        } else {
            ppmText = String(format: "unclear (counter ran %.4fx at rate %.2f)", slope, rate)
        }
        let domainText: String
        switch domain {
        case .media: domainText = "counter follows the music"
        case .output: domainText = "counter runs in real time"
        case .ambiguous: domainText = "rate about 1"
        case .unknown: domainText = "counter behaviour unknown"
        }
        diag(String(format: "drift over %.0f s at rate %.2f: node clock %@ vs host clock (%@); largest click-vs-music divergence %.1f ms, %ld correction(s)",
                    frameEstimator.span, rate, ppmText, domainText, driftMaxAbs * 1000, driftCorrections))
    }

    // MARK: Playback log (Settings > Playback log)

    private static let logTimeFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private func diag(_ text: String) {
        print("[DrumAid] \(text)")
        diagLines.append("\(PlayerEngine.logTimeFormat.string(from: Date()))  \(text)")
        if diagLines.count > 400 { diagLines.removeFirst(diagLines.count - 400) }
    }

    func playbackLogText() -> String {
        diagLines.joined(separator: "\n")
    }

    func clearPlaybackLog() {
        diagLines = []
    }

    private func logRoute(_ why: String) {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ", ")
        diag(String(format: "audio route (%@): %@, hardware %.0f Hz, IO buffer %.1f ms, output latency %.1f ms",
                    why, outputs.isEmpty ? "none" : outputs, session.sampleRate,
                    session.ioBufferDuration * 1000, session.outputLatency * 1000))
    }

    // MARK: Engine plumbing

    /// Runs `work` on the main thread once the audio session is active. Configuring and activating the session can
    /// block, so that happens on a background queue; iOS 27 has an asynchronous activation call, older systems use
    /// setActive off the main thread.
    private func withActiveSession(_ work: @escaping () -> Void) {
        if sessionReady {
            work()
            return
        }
        afterSession.append(work)
        guard !sessionActivating else { return }
        sessionActivating = true

        let finish: (Bool, Error?) -> Void = { [weak self] ok, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.sessionActivating = false
                let waiting = self.afterSession
                self.afterSession = []
                if ok {
                    self.sessionReady = true
                    self.logRoute("session active")
                    waiting.forEach { $0() }
                } else {
                    self.errorMessage = "Audio session could not be activated: \(error?.localizedDescription ?? "unknown error")"
                }
            }
        }

        PlayerEngine.sessionQueue.async {
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(.playback, mode: .default)
            } catch {
                finish(false, error)
                return
            }
            if #available(iOS 27.0, *) {
                session.activate(options: []) { ok, error in finish(ok, error) }
            } else {
                do {
                    try session.setActive(true)
                    finish(true, nil)
                } catch {
                    finish(false, error)
                }
            }
        }
    }

    /// Starts the audio engine (the session must already be active).
    private func ensureEngineRunning() {
        guard !engine.isRunning else { return }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            errorMessage = "Audio engine failed to start: \(error.localizedDescription)"
        }
    }

    /// Headphones plugged/unplugged, sample-rate change, ...: the engine stops itself, so restart it
    /// and resume from the same place.
    private func handleConfigurationChange() {
        let wasPlaying = isPlaying
        let pos = currentPosition()
        logRoute("configuration change")      // a different output route changes the output latency that the drawn playhead uses
        logRoute("configuration change")
        scheduleGen += 1
        stopNodes()
        stopTimer()
        isPlaying = false
        pausedPos = pos
        position = pos
        preparedPos = nil
        preloadInfo = nil
        if wasPlaying {
            startPlayback(from: pos)
        } else {
            ensureEngineRunning()
            preparePlayback(from: pos)
        }
    }

    private func nowHost() -> Double {
        AVAudioTime.seconds(forHostTime: mach_absolute_time())
    }

    /// A very short tick (about 18 ms) for the hit-alignment check.
    private static func makeTick(frequency: Double, format: AVAudioFormat, rate: Double) -> AVAudioPCMBuffer {
        makeBuffer(ClickSynth.samples(frequency: frequency, duration: 0.018, decay: 260, amplitude: 0.8,
                                      sampleRate: format.sampleRate, rate: rate), format: format)
    }

    private static func makeClick(frequency: Double, format: AVAudioFormat, rate: Double) -> AVAudioPCMBuffer {
        makeBuffer(ClickSynth.samples(frequency: frequency, duration: 0.035, decay: 120, amplitude: 0.9,
                                      sampleRate: format.sampleRate, rate: rate), format: format)
    }

    private static func makeBuffer(_ samples: [Float], format: AVAudioFormat) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        let data = buffer.floatChannelData![0]
        for i in 0..<samples.count { data[i] = samples[i] }
        return buffer
    }
}
