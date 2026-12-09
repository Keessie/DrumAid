import XCTest

/// Bar quantiser. The same numbers are checked by tools/notation_reference.py.
final class DrumNotationTests: XCTestCase {

    private func hit(_ t: Double, _ cls: Int, _ v: Double = 0.8) -> DrumHit {
        DrumHit(time: t, cls: cls, strength: v)
    }

    private let bar120: [Double] = [10.0, 10.5, 11.0, 11.5, 12.0]      // 4/4 at 120 BPM

    func testStraightRockBar() {
        let hits = [hit(10.0, 0, 1), hit(10.0, 3), hit(10.25, 3), hit(10.5, 1), hit(10.5, 3), hit(10.75, 3),
                    hit(11.0, 0, 1), hit(11.0, 3), hit(11.25, 3), hit(11.5, 1), hit(11.5, 3), hit(11.75, 3)]
        let bar = DrumNotation.quantizeBar(beatTimes: bar120, hits: hits, compound: false)
        XCTAssertEqual(bar.subs, 4)
        XCTAssertEqual(bar.beats, 4)
        XCTAssertEqual(bar.hitCount, 12)
        // beat 1: hi-hat eighths, each lasting 2 slots
        XCTAssertEqual(bar.hands[0].notes.map { $0.slot }, [0, 2])
        XCTAssertEqual(bar.hands[0].notes.map { $0.duration }, [2, 2])
        XCTAssertEqual(bar.hands[0].notes[0].classes, [3])
        XCTAssertEqual(bar.hands[1].notes[0].classes, [1, 3])             // snare and hi-hat on beat 2 share one note
        XCTAssertTrue(bar.hands[0].rests.isEmpty)
        // feet: kick on 1 and 3, whole-beat rests elsewhere
        XCTAssertEqual(bar.feet[0].notes, [NotatedNote(slot: 0, duration: 4, classes: [0])])
        XCTAssertEqual(bar.feet[1].rests, [NotatedRest(slot: 4, duration: 4)])
        XCTAssertEqual(bar.feet[2].notes.map { $0.slot }, [8])
    }

    func testJitterSnapsToTheSameSlot() {
        let hits = [hit(10.004, 0, 1), hit(10.48, 1), hit(11.03, 3)]
        let bar = DrumNotation.quantizeBar(beatTimes: bar120, hits: hits, compound: false)
        XCTAssertEqual(bar.feet[0].notes.map { $0.slot }, [0])
        XCTAssertEqual(bar.hands[1].notes.map { $0.slot }, [4])           // snare 20 ms early still lands on beat 2
        XCTAssertEqual(bar.hands[2].notes.map { $0.slot }, [8])
    }

    func testTripletBarIsChosenFromTheHits() {
        var hits: [DrumHit] = []
        for b in 0..<4 { for k in 0..<3 { hits.append(hit(10.0 + 0.5 * Double(b) + 0.5 * Double(k) / 3, 3, 0.7)) } }
        let bar = DrumNotation.quantizeBar(beatTimes: bar120, hits: hits, compound: false)
        XCTAssertEqual(bar.subs, 3)
        XCTAssertEqual(bar.hands.flatMap { $0.notes }.map { $0.slot }, Array(0..<12))
        XCTAssertEqual(DrumNotation.beamLevel(duration: 1, subs: 3), 1)
    }

    func testStraightEighthsKeepTheSixteenthGrid() {
        let hits = (0..<8).map { hit(10.0 + 0.25 * Double($0), 3, 0.7) }
        let bar = DrumNotation.quantizeBar(beatTimes: bar120, hits: hits, compound: false)
        XCTAssertEqual(bar.subs, 4)
        XCTAssertEqual(bar.hands.flatMap { $0.notes }.map { $0.slot }, [0, 2, 4, 6, 8, 10, 12, 14])
        // too few hits to guess a triplet
        XCTAssertEqual(DrumNotation.quantizeBar(beatTimes: bar120, hits: [hit(10.0 + 1.0 / 6, 3, 0.7)], compound: false).subs, 4)
    }

    func testCompoundMeterUsesTriplets() {
        let times = [20.0, 20.9, 21.8]                                    // 6/8 felt in two
        let hits = [hit(20.0, 0, 1), hit(20.0, 3, 0.7), hit(20.3, 3, 0.6), hit(20.6, 3, 0.6),
                    hit(20.9, 1, 0.9), hit(20.9, 3, 0.7), hit(21.2, 3, 0.6), hit(21.5, 3, 0.6)]
        let bar = DrumNotation.quantizeBar(beatTimes: times, hits: hits, compound: true)
        XCTAssertEqual(bar.subs, 3)
        XCTAssertEqual(bar.beats, 2)
        XCTAssertTrue(bar.compound)
        XCTAssertEqual(bar.hands.flatMap { $0.notes }.map { $0.slot }, [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(bar.feet[0].notes.map { $0.slot }, [0])
        XCTAssertEqual(bar.hands[1].notes[0].classes, [1, 3])             // snare on beat 2
        XCTAssertTrue(DrumNotation.isDotted(duration: 3))
    }

    func testBassOnlyBeatsShowNoHandRests() {
        // sync test song: one bass drum note on every beat, nothing for the hands
        let hits = (0..<4).map { hit(10.0 + 0.5 * Double($0), 0, 1) }
        let bar = DrumNotation.quantizeBar(beatTimes: bar120, hits: hits, compound: false)
        for b in 0..<4 { XCTAssertTrue(bar.handRests(beat: b).isEmpty) }
        // a beat with nothing from either voice does get a rest; a beat where the hands start late keeps the lead-in rest
        let mixed = DrumNotation.quantizeBar(beatTimes: bar120, hits: [hit(10.0, 0, 1), hit(10.5 + 0.375, 3, 0.7)], compound: false)
        XCTAssertTrue(mixed.handRests(beat: 0).isEmpty)                                   // kick only
        XCTAssertEqual(mixed.handRests(beat: 1), [NotatedRest(slot: 4, duration: 3)])    // hat on the "&": lead-in rest
        XCTAssertEqual(mixed.handRests(beat: 2), [NotatedRest(slot: 8, duration: 4)])    // empty beat
        XCTAssertTrue(mixed.handRests(beat: 9).isEmpty)
    }

    func testSilentBarHasWholeBeatRests() {
        let bar = DrumNotation.quantizeBar(beatTimes: bar120, hits: [], compound: false)
        XCTAssertTrue(bar.isSilent)
        for (i, beat) in bar.hands.enumerated() {
            XCTAssertEqual(beat.rests, [NotatedRest(slot: i * 4, duration: 4)])
            XCTAssertTrue(beat.notes.isEmpty)
        }
    }

    func testBarEdges() {
        // up to 1/8 beat before a bar line belongs to that bar's slot 0
        XCTAssertEqual(DrumNotation.quantizeBar(beatTimes: bar120, hits: [hit(9.97, 0, 1)], compound: false).feet[0].notes.map { $0.slot }, [0])
        // 10 ms before the NEXT bar line belongs to the next bar
        XCTAssertEqual(DrumNotation.quantizeBar(beatTimes: bar120, hits: [hit(11.99, 0, 1)], compound: false).hitCount, 0)
        // the last slot of this bar
        XCTAssertEqual(DrumNotation.quantizeBar(beatTimes: bar120, hits: [hit(11.90, 0, 1)], compound: false).feet[3].notes.map { $0.slot }, [15])
        // weak hits are dropped
        let weak = DrumNotation.quantizeBar(beatTimes: bar120, hits: [hit(10.0, 3, 0.05), hit(10.5, 1, 0.9)], compound: false, minStrength: 0.1)
        XCTAssertEqual(weak.hitCount, 1)
    }

    func testBeamLevels() {
        XCTAssertEqual(DrumNotation.beamLevel(duration: 1, subs: 4), 2)
        XCTAssertEqual(DrumNotation.beamLevel(duration: 2, subs: 4), 1)
        XCTAssertEqual(DrumNotation.beamLevel(duration: 3, subs: 4), 1)
        XCTAssertEqual(DrumNotation.beamLevel(duration: 4, subs: 4), 0)
        XCTAssertEqual(DrumNotation.beamLevel(duration: 3, subs: 3), 0)
    }

    func testDegenerateBeatTimes() {
        let bar = DrumNotation.quantizeBar(beatTimes: [1.0], hits: [hit(1.0, 0)], compound: false)
        XCTAssertTrue(bar.isSilent)
        XCTAssertEqual(bar.beats, 1)
    }
}
