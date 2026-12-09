import XCTest

/// Phase 1 timing logic. The same numbers are checked by tools/playback_timing_reference.py (the Python mirror).
final class PlaybackTimingTests: XCTestCase {

    // MARK: Clock

    func testClockMapsHostAndPosition() {
        let c = PlaybackClock(anchorHost: 100, anchorPos: 12, rate: 1)
        XCTAssertEqual(c.position(atHost: 102.5), 14.5, accuracy: 1e-9)
        XCTAssertEqual(c.host(forPosition: 14.5), 102.5, accuracy: 1e-9)
        XCTAssertEqual(c.position(atHost: 99.9), 11.9, accuracy: 1e-9)      // not clamped before the start
    }

    func testRateChangeKeepsPositionContinuous() {
        var c = PlaybackClock(anchorHost: 100, anchorPos: 12, rate: 1)
        c.setRate(0.5, atHost: 102)
        XCTAssertEqual(c.position(atHost: 102), 14, accuracy: 1e-9)
        XCTAssertEqual(c.position(atHost: 104), 15, accuracy: 1e-9)
        XCTAssertEqual(c.host(forPosition: 15), 104, accuracy: 1e-9)
    }

    func testRateChangeBeforeTheMusicIsAudibleDoesNotMoveTheStart() {
        var c = PlaybackClock(anchorHost: 100.12, anchorPos: 5, rate: 1)
        c.setRate(0.8, atHost: 100.05)
        XCTAssertEqual(c.host(forPosition: 5), 100.12, accuracy: 1e-9)
        XCTAssertEqual(c.rate, 0.8, accuracy: 1e-12)
        XCTAssertEqual(c.position(atHost: 101.12), 5.8, accuracy: 1e-9)
    }

    func testDelayMusicShiftsTheAudibleTime() {
        var c = PlaybackClock(anchorHost: 104, anchorPos: 15, rate: 0.5)
        c.delayMusic(by: 0.040)
        XCTAssertEqual(c.position(atHost: 104.040), 15, accuracy: 1e-9)
    }

    // MARK: Onset finder

    func testOnsetFinder() {
        var signal = [Float](repeating: 0, count: 1000)
        signal += [Float](repeating: 0.001, count: 500)
        signal += [0.02]
        signal += [Float](repeating: 0.5, count: 10)
        XCTAssertEqual(OnsetFinder.firstFrame(signal, threshold: OnsetFinder.defaultThreshold), 1500)
        XCTAssertEqual(OnsetFinder.firstFrame(signal, threshold: OnsetFinder.defaultThreshold, gain: 0.1), 1501)
        XCTAssertNil(OnsetFinder.firstFrame([Float](repeating: 0, count: 100), threshold: OnsetFinder.defaultThreshold))
        XCTAssertNil(OnsetFinder.firstFrame([], threshold: OnsetFinder.defaultThreshold))
        XCTAssertNil(OnsetFinder.firstFrame(signal, threshold: OnsetFinder.defaultThreshold, gain: 0))
        XCTAssertEqual(OnsetFinder.firstFrame([-0.5], threshold: OnsetFinder.defaultThreshold), 0)
    }

    // MARK: Frame domain and drift

    func testFrameDomainClassification() {
        XCTAssertEqual(FrameDomain.classify(ratio: 1.0, rate: 1.0), .ambiguous)
        XCTAssertEqual(FrameDomain.classify(ratio: 0.5, rate: 0.5), .media)
        XCTAssertEqual(FrameDomain.classify(ratio: 1.0, rate: 0.5), .output)
        XCTAssertEqual(FrameDomain.classify(ratio: 0.7, rate: 0.5), .unknown)
        XCTAssertEqual(FrameDomain.classify(ratio: 0.5, rate: 1.0), .unknown)
    }

    func testFrameRateEstimatorFindsRateAndDrift() throws {
        var e = FrameRateEstimator()
        for i in 0..<20 {
            let host = Double(i) * 0.25
            e.add(host: host, seconds: host * 0.8 * (1 + 50e-6))
        }
        let slope = try XCTUnwrap(e.slope)
        XCTAssertEqual(slope, 0.8 * (1 + 50e-6), accuracy: 1e-9)
        let domain = FrameDomain.classify(ratio: slope, rate: 0.8)
        XCTAssertEqual(domain, .media)
        let ppm = try XCTUnwrap(FrameRateEstimator.driftPPM(ratio: slope, rate: 0.8, domain: domain))
        XCTAssertEqual(ppm, 50, accuracy: 0.001)
    }

    func testFrameRateEstimatorNeedsEnoughData() {
        var e = FrameRateEstimator()
        for i in 0..<3 { e.add(host: Double(i), seconds: Double(i)) }
        XCTAssertNil(e.slope)                       // fewer than 4 samples
        e.reset()
        for i in 0..<4 { e.add(host: Double(i) * 0.2, seconds: Double(i) * 0.2) }
        XCTAssertNil(e.slope)                       // less than 1 s of data
        XCTAssertNil(FrameRateEstimator.driftPPM(ratio: 1, rate: 1, domain: .unknown))
    }

    func testOutputDomainDrift() throws {
        var e = FrameRateEstimator()
        for i in 0..<20 {
            let host = Double(i) * 0.25
            e.add(host: host, seconds: host * (1 - 20e-6))
        }
        let slope = try XCTUnwrap(e.slope)
        let domain = FrameDomain.classify(ratio: slope, rate: 0.5)
        XCTAssertEqual(domain, .output)
        let ppm = try XCTUnwrap(FrameRateEstimator.driftPPM(ratio: slope, rate: 0.5, domain: domain))
        XCTAssertEqual(ppm, -20, accuracy: 0.001)
    }

    // MARK: Media-timeline scheduling (clicks and ticks)

    private func plan(_ times: [Double], mediaStart: Double, render: Double, until: Double, initial: Bool) -> MediaSchedule.Plan {
        MediaSchedule.plan(count: times.count, time: { times[$0] }, mediaStart: mediaStart, render: render,
                           scheduledUntil: until, initial: initial, sampleRate: 44_100)
    }

    func testFirstCallQueuesTheEventsAtTheStart() {
        let times = [10.0, 10.5, 11.0, 11.5]
        let p = plan(times, mediaStart: 10.0, render: 10.0, until: 10.0, initial: true)
        XCTAssertEqual(p.events.map { $0.index }, [0])
        XCTAssertEqual(p.events.map { $0.frame }, [0])                 // frame 0 = the start position
        XCTAssertEqual(p.scheduledUntil, 10.4, accuracy: 1e-12)
    }

    func testSuccessiveTicksHandOutEveryEventOnce() {
        let times = (0..<20).map { 10.0 + 0.5 * Double($0) }
        var until = 10.0
        var seen: [Int] = []
        var frames: [Int64] = []
        var p = plan(times, mediaStart: 10.0, render: 10.0, until: until, initial: true)
        seen += p.events.map { $0.index }; frames += p.events.map { $0.frame }; until = p.scheduledUntil
        var render = 10.0
        while render < 18.0 {                                          // a tick every 50 ms of media time
            render += 0.05
            p = plan(times, mediaStart: 10.0, render: render, until: until, initial: false)
            seen += p.events.map { $0.index }; frames += p.events.map { $0.frame }; until = p.scheduledUntil
        }
        XCTAssertEqual(seen, Array(0..<seen.count))                    // no gap, no duplicate, in order
        XCTAssertGreaterThanOrEqual(seen.count, 16)                    // everything up to ~18.4 s was queued
        for (k, frame) in frames.enumerated() { XCTAssertEqual(frame, Int64(k * 22_050)) }   // 0.5 s apart on the sample timeline
    }

    func testEventsBehindTheRenderPositionAreNotQueuedLate() {
        let times = [10.0, 10.5, 11.0, 11.5, 12.0]
        // the app stalled: the players are already at 11.2 s while we had queued up to 10.55
        let p = plan(times, mediaStart: 10.0, render: 11.2, until: 10.55, initial: false)
        XCTAssertEqual(p.events.map { $0.index }, [3])                 // 10.5 and 11.0 are behind; 11.5 is still ahead
        XCTAssertEqual(p.events.map { $0.frame }, [66_150])
        XCTAssertEqual(p.scheduledUntil, 11.6, accuracy: 1e-12)
    }

    func testClickOffsetShiftsTheFrames() {
        let times = [10.0, 10.5].map { $0 - 0.040 }                    // clicks 40 ms earlier
        let p = plan(times, mediaStart: 10.0, render: 10.0, until: 10.0, initial: true)
        XCTAssertEqual(p.events.count, 0)                              // the first click would be before the start: skipped
        let q = plan([10.0 + 0.1, 10.0 + 0.3], mediaStart: 10.0, render: 10.0, until: 10.0, initial: true)
        XCTAssertEqual(q.events.map { $0.frame }, [4_410, 13_230])
    }

    // MARK: Section repeat (LoopMap)

    func testLoopMapTimelineToSongPosition() {
        // playback starts at 10.0 s, section is 12.0 ... 16.0 s
        let map = LoopMap(start: 12.0, end: 16.0, mediaStart: 10.0)
        XCTAssertEqual(map.firstLength, 6.0, accuracy: 1e-12)
        XCTAssertEqual(map.media(forTimeline: 0), 10.0, accuracy: 1e-9)
        XCTAssertEqual(map.media(forTimeline: 5.5), 15.5, accuracy: 1e-9)       // first pass runs on past the section start
        XCTAssertEqual(map.media(forTimeline: 6.0), 12.0, accuracy: 1e-9)       // wrap to the section start
        XCTAssertEqual(map.media(forTimeline: 9.9), 15.9, accuracy: 1e-9)
        XCTAssertEqual(map.media(forTimeline: 10.5), 12.5, accuracy: 1e-9)      // second repeat
        XCTAssertEqual(map.media(forTimeline: 100.0), 12.0 + (94.0).truncatingRemainder(dividingBy: 4.0), accuracy: 1e-9)
        // starting inside the section
        let inside = LoopMap(start: 12.0, end: 16.0, mediaStart: 14.0)
        XCTAssertEqual(inside.media(forTimeline: 1.9), 15.9, accuracy: 1e-9)
        XCTAssertEqual(inside.media(forTimeline: 2.5), 12.5, accuracy: 1e-9)
    }

    func testLoopMapPiecesCoverTheTimelineWithoutGaps() {
        let map = LoopMap(start: 12.0, end: 16.0, mediaStart: 10.0)
        let pieces = map.pieces(timelineFrom: 5.0, to: 11.0)
        XCTAssertEqual(pieces.count, 3)
        XCTAssertEqual(pieces[0].mediaFrom, 15.0, accuracy: 1e-9)
        XCTAssertEqual(pieces[0].mediaTo, 16.0, accuracy: 1e-9)
        XCTAssertEqual(pieces[0].timeline, 5.0, accuracy: 1e-9)
        XCTAssertEqual(pieces[1].mediaFrom, 12.0, accuracy: 1e-9)              // wrapped
        XCTAssertEqual(pieces[1].mediaTo, 16.0, accuracy: 1e-9)
        XCTAssertEqual(pieces[1].timeline, 6.0, accuracy: 1e-9)
        XCTAssertEqual(pieces[2].mediaFrom, 12.0, accuracy: 1e-9)
        XCTAssertEqual(pieces[2].mediaTo, 13.0, accuracy: 1e-9)
        XCTAssertEqual(pieces[2].timeline, 10.0, accuracy: 1e-9)
    }

    func testClicksInsideASectionRepeatLandOnTheTimeline() {
        // beats every 0.5 s from 10.0; section 12.0 ... 14.0 (2 s); playback starts at 11.0
        let times = (0..<24).map { 10.0 + 0.5 * Double($0) }
        let map = LoopMap(start: 12.0, end: 14.0, mediaStart: 11.0)
        var frames: [Int64] = []
        var until = 11.0
        var p = MediaSchedule.plan(count: times.count, time: { times[$0] }, mediaStart: 11.0, render: 11.0,
                                   scheduledUntil: until, initial: true, sampleRate: 44_100, loop: map)
        frames += p.events.map { $0.frame }; until = p.scheduledUntil
        var render = 11.0
        while render < 20.0 {
            render += 0.05
            p = MediaSchedule.plan(count: times.count, time: { times[$0] }, mediaStart: 11.0, render: render,
                                   scheduledUntil: until, initial: false, sampleRate: 44_100, loop: map)
            frames += p.events.map { $0.frame }; until = p.scheduledUntil
        }
        // first pass: beats 11.0 ... 13.5 (6 of them), then the section 12.0 ... 13.5 again and again, 0.5 s apart without a gap
        XCTAssertEqual(Array(frames.prefix(6)), [0, 22_050, 44_100, 66_150, 88_200, 110_250])
        XCTAssertEqual(frames[6], 3 * 44_100)                                  // timeline 3.0 s = song 12.0 s again
        for k in 1..<frames.count { XCTAssertEqual(frames[k] - frames[k - 1], 22_050) }
        XCTAssertTrue(zip(frames, frames.dropFirst()).allSatisfy { $0 < $1 })
    }

    // MARK: Click sounds through the stretch unit

    func testClickIsPreCompressedForTheSpeed() {
        let normal = ClickSynth.samples(frequency: 1_000, duration: 0.035, decay: 120, amplitude: 0.9, sampleRate: 44_100, rate: 1)
        let slow = ClickSynth.samples(frequency: 1_000, duration: 0.035, decay: 120, amplitude: 0.9, sampleRate: 44_100, rate: 0.5)
        let fast = ClickSynth.samples(frequency: 1_000, duration: 0.035, decay: 120, amplitude: 0.9, sampleRate: 44_100, rate: 2)
        XCTAssertEqual(normal.count, 1_544)                                  // 35 ms
        XCTAssertEqual(slow.count, 772)                                      // half as long: the unit makes it 35 ms again
        XCTAssertEqual(fast.count, 3_087)
        XCTAssertEqual(ClickSynth.decay(120, rate: 0.5), 240, accuracy: 1e-9)   // decays twice as fast in the source
        XCTAssertEqual(ClickSynth.decay(120, rate: 2), 60, accuracy: 1e-9)
        XCTAssertLessThan(abs(slow[slow.count - 1]), 0.02)                   // fully decayed at its (shorter) end, like the normal one
    }

    // MARK: Hit timing (global + whole beats + fine ms)

    func testHitTimingTotal() {
        XCTAssertEqual(HitTiming.beatMs(bpm: 120), 500, accuracy: 1e-9)
        XCTAssertEqual(HitTiming.totalMs(global: 7, beatShift: 2, bpm: 120, fineMs: -12), 995, accuracy: 1e-9)
        XCTAssertEqual(HitTiming.totalMs(global: 7, beatShift: -1, bpm: 136, fineMs: 20), 7 - 60_000.0 / 136 + 20, accuracy: 1e-9)
        XCTAssertEqual(HitTiming.totalMs(global: 7, beatShift: 3, bpm: 0, fineMs: 0), 7, accuracy: 1e-9)   // no tempo: beats count as 0
        // a whole beat follows the tempo: halving the tempo doubles what one beat means
        XCTAssertEqual(HitTiming.totalMs(global: 0, beatShift: 1, bpm: 60, fineMs: 0), 1000, accuracy: 1e-9)
    }

    // MARK: Full timeline (beat list extended over the whole song)

    private func beats(from start: Double, interval: Double, count: Int, firstInBar: Int, perBar: Int) -> [Beat] {
        (0..<count).map { Beat(time: start + Double($0) * interval, beatInBar: (firstInBar + $0) % perBar) }
    }

    func testCoveringExtendsBackToZero() {
        // first detected beat is a downbeat at 2.3 s, 0.5 s per beat, 4/4: beats back to 0.3 s (the next one would be < 0)
        let detected = beats(from: 2.3, interval: 0.5, count: 8, firstInBar: 0, perBar: 4)
        let r = BeatTools.covering(detected, beatsPerBar: 4, duration: 6.3)
        XCTAssertEqual(r.prefix, 4)
        XCTAssertEqual(r.beats[0].time, 0.3, accuracy: 1e-9)
        XCTAssertEqual(r.beats[0].beatInBar, 0)
        XCTAssertEqual(r.beats[r.prefix].time, 2.3, accuracy: 1e-9)   // detected beats are untouched
        XCTAssertEqual(r.beats[r.prefix].beatInBar, 0)
        XCTAssertEqual(r.beats[r.prefix - 1].beatInBar, 3)
        XCTAssertTrue(r.beats.allSatisfy { $0.time >= 0 })
    }

    func testCoveringKeepsAListThatAlreadyStartsAtZero() {
        let detected = beats(from: 0, interval: 0.5, count: 8, firstInBar: 0, perBar: 4)
        let r = BeatTools.covering(detected, beatsPerBar: 4, duration: 3.5)
        XCTAssertEqual(r.prefix, 0)
        XCTAssertEqual(r.beats.count, 8)
    }

    func testCoveringMidBarStartHasNoBeatsBeforeZero() {
        // first beat is beat 2 of a bar at 0.2 s: one beat back would be at -0.3 s, so nothing is added
        let detected = beats(from: 0.2, interval: 0.5, count: 6, firstInBar: 1, perBar: 4)
        let r = BeatTools.covering(detected, beatsPerBar: 4, duration: 3.2)
        XCTAssertEqual(r.prefix, 0)
        XCTAssertEqual(r.beats[0].time, 0.2, accuracy: 1e-9)
    }

    // MARK: Bar layout (bar 1 starts at t = 0)

    func testBarLayoutStartsAtZeroWithAPickUpBar() {
        // beats 0.2 (beat 2), 0.7 (beat 3), 1.2 (beat 4), then downbeats at 1.7, 3.7
        let detected = beats(from: 0.2, interval: 0.5, count: 10, firstInBar: 1, perBar: 4)
        let layout = BeatTools.barLayout(detected)
        XCTAssertEqual(layout.beatIndex, [0, 3, 7])
        XCTAssertEqual(layout.starts[0], 0, accuracy: 1e-9)           // bar 1 = the pick-up bar, starts at the song start
        XCTAssertEqual(layout.starts[1], 1.7, accuracy: 1e-9)
        XCTAssertEqual(layout.starts[2], 3.7, accuracy: 1e-9)
    }

    func testBarLayoutFirstBarStartsAtZeroEvenIfTheFirstDownbeatIsLater() {
        let r = BeatTools.covering(beats(from: 2.3, interval: 0.5, count: 8, firstInBar: 0, perBar: 4), beatsPerBar: 4, duration: 6.3)
        let layout = BeatTools.barLayout(r.beats)
        XCTAssertEqual(layout.beatIndex, [0, 4, 8, 12])
        XCTAssertEqual(layout.starts[0], 0, accuracy: 1e-9)
        XCTAssertEqual(layout.starts[1], 2.3, accuracy: 1e-9)
    }

    func testBarLayoutDegenerate() {
        XCTAssertTrue(BeatTools.barLayout([]).starts.isEmpty)
        let none = [Beat(time: 1.0, beatInBar: 1), Beat(time: 1.5, beatInBar: 2)]
        XCTAssertEqual(BeatTools.barLayout(none).beatIndex, [0])
    }

    func testCoveringExtendsForwardToTheEnd() {
        let detected = beats(from: 0, interval: 0.5, count: 4, firstInBar: 0, perBar: 4)
        let r = BeatTools.covering(detected, beatsPerBar: 4, duration: 5.0)
        XCTAssertEqual(r.beats.last!.time, 5.0, accuracy: 1e-9)       // first beat at or after the end
        XCTAssertEqual(r.beats.count, 11)
        XCTAssertEqual(r.beats[4].beatInBar, 0)                       // labels keep cycling
        XCTAssertEqual(r.beats[7].beatInBar, 3)
    }

    func testCoveringUsesTheLocalTempoAtEachEnd() {
        var detected = beats(from: 4.0, interval: 0.6, count: 5, firstInBar: 0, perBar: 4)
        detected += beats(from: 4.0 + 5 * 0.6, interval: 0.4, count: 12, firstInBar: 1, perBar: 4)
        let r = BeatTools.covering(detected, beatsPerBar: 4, duration: 14.0)
        XCTAssertEqual(r.beats[r.prefix - 1].time, 4.0 - 0.6, accuracy: 1e-9)   // back at the opening tempo
        let last = detected.last!.time
        XCTAssertEqual(r.beats[r.prefix + detected.count].time, last + 0.4, accuracy: 1e-9)   // forward at the closing tempo
    }

    func testCoveringLeavesDegenerateInputAlone() {
        XCTAssertEqual(BeatTools.covering([], beatsPerBar: 4, duration: 10).beats.count, 0)
        XCTAssertEqual(BeatTools.covering([Beat(time: 1, beatInBar: 0)], beatsPerBar: 4, duration: 10).beats.count, 1)
        XCTAssertEqual(BeatTools.covering(beats(from: 1, interval: 0.01, count: 5, firstInBar: 0, perBar: 4), beatsPerBar: 4, duration: 10).prefix, 0)
    }

    // MARK: Sync test signal

    func testSyncTestSignalHasExactBeats() {
        let beats = SyncTestSignal.beats()
        XCTAssertEqual(beats.count, 64)
        XCTAssertEqual(beats[0].time, 1.0, accuracy: 1e-12)
        XCTAssertEqual(beats[0].beatInBar, 0)
        XCTAssertEqual(beats[5].time, 3.5, accuracy: 1e-12)
        XCTAssertEqual(beats[5].beatInBar, 1)
        let samples = SyncTestSignal.render(beats: beats, duration: SyncTestSignal.duration, sampleRate: 44_100)
        XCTAssertEqual(samples.count, Int(SyncTestSignal.duration * 44_100))
        // silent lead-in, first sample of the first thump is at full accent amplitude
        XCTAssertNil(OnsetFinder.firstFrame(Array(samples[0..<44_100]), threshold: 0.0001))
        XCTAssertEqual(OnsetFinder.firstFrame(samples, threshold: OnsetFinder.defaultThreshold), 44_100)
        XCTAssertEqual(samples[44_100], 0.9, accuracy: 1e-6)
        XCTAssertEqual(samples[44_100 + 22_050], 0.6, accuracy: 1e-6)
        XCTAssertEqual(SyncTestSignal.hits(beats: beats).count, 64)
    }

    func testLateStartDetectionArithmetic() {
        // requested start T, players really started T + 85 ms; first snapshot at host H sees F = H - (T + d)
        let T = 50.0, late = 0.085, L = 0.012, pos = 7.0, H = 50.2
        var clock = PlaybackClock(anchorHost: T + L, anchorPos: pos, rate: 1)
        let framesSeconds = H - (T + late)
        let nodeAudible = pos + framesSeconds - L * 1.0
        let drift = clock.position(atHost: H) - nodeAudible
        XCTAssertEqual(drift, late, accuracy: 1e-9)
        clock.delayMusic(by: drift / 1.0)
        XCTAssertEqual(clock.position(atHost: H), nodeAudible, accuracy: 1e-9)
    }
}
