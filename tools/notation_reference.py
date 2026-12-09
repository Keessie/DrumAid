#!/usr/bin/env python3
"""Reference implementation of DrumAid/Core/DrumNotation.swift (bar quantiser, per-bar grid choice, voices).

Checked against the prototype quantiser in notation_mock.py on the synthetic tracks, and with fixed numbers that
Tests/DrumNotationTests.swift uses too. Run:  python3 tools/notation_reference.py
"""
import bisect

HAND = (1, 2, 3, 4)
GRID_MARGIN = 0.02          # triplets must beat the 16th grid by this much (fraction of a beat, mean residual)
EDGE = 0.125                # hits up to 1/8 beat before a bar line belong to the next bar


def quantize_bar(beat_times, hits, ternary=False, min_strength=0.0):
    """beat_times: M+1 boundaries (M beats + the next downbeat). hits: sorted list of (time, cls, strength).
    -> dict(beats, subs, onsets{cls: sorted slots}, hit_count)"""
    m = len(beat_times) - 1
    if m < 1:
        return dict(beats=1, subs=4, onsets={c: [] for c in range(5)}, hit_count=0)
    lo = beat_times[0] - EDGE * (beat_times[1] - beat_times[0])
    hi = beat_times[m] - EDGE * (beat_times[m] - beat_times[m - 1])
    times = [h[0] for h in hits]
    a, b = bisect.bisect_left(times, lo), bisect.bisect_left(times, hi)
    pos = []
    for t, c, v in hits[a:b]:
        if v < min_strength:
            continue
        j = bisect.bisect_right(beat_times, t) - 1
        j = min(max(j, 0), m - 1)
        frac = (t - beat_times[j]) / (beat_times[j + 1] - beat_times[j])
        pos.append((j + frac, c))

    def residual(subs):
        return sum(abs(p * subs - round(p * subs)) / subs for p, _ in pos)

    if ternary:
        subs = 3
    elif len(pos) >= 3 and residual(3) / len(pos) + GRID_MARGIN < residual(4) / len(pos):
        subs = 3
    else:
        subs = 4
    onsets = {c: set() for c in range(5)}
    for p, c in pos:
        slot = min(max(int(round(p * subs)), 0), m * subs - 1)
        onsets[c].add(slot)
    return dict(beats=m, subs=subs, onsets={c: sorted(s) for c, s in onsets.items()}, hit_count=len(pos))


def beam_level(duration, subs):
    if subs == 4:
        return 2 if duration == 1 else (1 if duration in (2, 3) else 0)
    return 1 if duration == 1 else 0


def is_dotted(duration, subs):
    return duration == 3


def voice(slot_classes, m, subs):
    """slot_classes: list (len m*subs) of class lists. -> per beat dict(notes=[(slot, dur, classes)], rests=[(slot, dur)])"""
    out = []
    for b in range(m):
        base = b * subs
        slots = [s for s in range(base, base + subs) if slot_classes[s]]
        notes = []
        for i, s in enumerate(slots):
            nxt = slots[i + 1] if i + 1 < len(slots) else base + subs
            notes.append((s, nxt - s, list(slot_classes[s])))
        rests = []
        if not slots:
            rests.append((base, subs))
        elif slots[0] > base:
            rests.append((base, slots[0] - base))
        out.append(dict(notes=notes, rests=rests))
    return out


def hand_rests(bar, b):
    """Rests to draw in the hands voice for beat b: only when neither voice plays in that beat; a bass-only beat shows none."""
    hands, feet = notate(bar)
    if not (0 <= b < len(hands)):
        return []
    if not hands[b]["notes"] and feet[b]["notes"]:
        return []
    return hands[b]["rests"]


def notate(bar):
    m, subs, on = bar["beats"], bar["subs"], bar["onsets"]
    n = m * subs
    hands = [[c for c in HAND if s in on[c]] for s in range(n)]
    feet = [[0] if s in on[0] else [] for s in range(n)]
    return voice(hands, m, subs), voice(feet, m, subs)


def close(a, b, tol=1e-9):
    return abs(a - b) <= tol


def main():
    # -------- straight 4/4 bar at 120 BPM (beats 0.5 s apart), bar starts at 10.0
    bt = [10.0 + 0.5 * i for i in range(5)]
    hits = [(10.0, 0, 1.0), (10.0, 3, 0.8), (10.25, 3, 0.6), (10.5, 1, 0.9), (10.5, 3, 0.8), (10.75, 3, 0.6),
            (11.0, 0, 1.0), (11.0, 3, 0.8), (11.25, 3, 0.6), (11.5, 1, 0.9), (11.5, 3, 0.8), (11.75, 3, 0.6)]
    bar = quantize_bar(bt, hits)
    assert bar["subs"] == 4 and bar["beats"] == 4 and bar["hit_count"] == 12
    assert bar["onsets"][0] == [0, 8] and bar["onsets"][1] == [4, 12]
    assert bar["onsets"][3] == [0, 2, 4, 6, 8, 10, 12, 14]
    hands, feet = notate(bar)
    # beat 1: hat on 8ths, notes with durations 2 (an eighth each); snare+hat on beat 2 share one slot
    assert [(s, d) for s, d, _ in hands[0]["notes"]] == [(0, 2), (2, 2)]
    assert hands[0]["notes"][0][2] == [3] and hands[1]["notes"][0][2] == [1, 3]
    assert hands[0]["rests"] == [] and feet[1]["rests"] == [(4, 4)]            # kick: whole-beat rest in beat 2
    assert [(s, d) for s, d, _ in feet[0]["notes"]] == [(0, 4)]
    assert beam_level(2, 4) == 1 and beam_level(1, 4) == 2 and beam_level(4, 4) == 0 and beam_level(3, 3) == 0 and beam_level(1, 3) == 1

    # -------- timing jitter within half a slot (62 ms at 120 BPM) snaps to the same slot
    jit = [(10.0 + 0.004, 0, 1.0), (10.5 - 0.020, 1, 0.9), (11.0 + 0.030, 3, 0.8)]
    b2 = quantize_bar(bt, jit)
    assert b2["onsets"][0] == [0] and b2["onsets"][1] == [4] and b2["onsets"][3] == [8]

    # -------- a triplet bar: 8th-note triplets on every beat -> triplet grid is chosen
    trip = [(10.0 + 0.5 * b + 0.5 * k / 3, 3, 0.7) for b in range(4) for k in range(3)]
    b3 = quantize_bar(bt, trip)
    assert b3["subs"] == 3 and b3["onsets"][3] == list(range(12))
    # straight eighths keep the 16th grid
    b4 = quantize_bar(bt, [(10.0 + 0.25 * i, 3, 0.7) for i in range(8)])
    assert b4["subs"] == 4 and b4["onsets"][3] == [0, 2, 4, 6, 8, 10, 12, 14]
    # fewer than 3 hits: no triplet guess
    assert quantize_bar(bt, [(10.0 + 1 / 6, 3, 0.7)])["subs"] == 4

    # -------- compound meter (6/8 felt in two): ternary forced, 2 beats, 3 slots per beat
    bt68 = [20.0, 20.9, 21.8]
    h68 = [(20.0, 0, 1.0), (20.0, 3, 0.7), (20.3, 3, 0.6), (20.6, 3, 0.6), (20.9, 1, 0.9), (20.9, 3, 0.7), (21.2, 3, 0.6), (21.5, 3, 0.6)]
    b5 = quantize_bar(bt68, h68, ternary=True)
    assert b5["subs"] == 3 and b5["beats"] == 2 and b5["onsets"][3] == [0, 1, 2, 3, 4, 5]
    assert b5["onsets"][0] == [0] and b5["onsets"][1] == [3]

    # -------- hand rests: a beat with only bass drum notes shows none (sync test song)
    bass = quantize_bar(bt, [(10.0 + 0.5 * i, 0, 1.0) for i in range(4)])
    assert all(hand_rests(bass, b) == [] for b in range(4))
    mixed = quantize_bar(bt, [(10.0, 0, 1.0), (10.5 + 0.375, 3, 0.7)])
    assert hand_rests(mixed, 0) == [] and hand_rests(mixed, 1) == [(4, 3)] and hand_rests(mixed, 2) == [(8, 4)] and hand_rests(mixed, 9) == []

    # -------- a silent bar and an edge hit
    b6 = quantize_bar(bt, [])
    assert b6["hit_count"] == 0 and all(not v for v in b6["onsets"].values())
    hands, _ = notate(b6)
    assert all(h["rests"] == [(i * 4, 4)] for i, h in enumerate(hands))
    # a hit up to 1/8 beat (62.5 ms here) before a bar line belongs to that bar (slot 0), not to the previous one
    assert quantize_bar(bt, [(9.97, 0, 1.0)])["onsets"][0] == [0]
    assert quantize_bar(bt, [(11.99, 0, 1.0)])["hit_count"] == 0                # 10 ms before the next bar line: next bar
    assert quantize_bar(bt, [(11.90, 0, 1.0)])["onsets"][0] == [15]             # last slot of this bar
    # weak hits are dropped
    assert quantize_bar(bt, [(10.0, 3, 0.05), (10.5, 1, 0.9)], min_strength=0.1)["hit_count"] == 1

    # -------- agree with the prototype quantiser (notation_mock.quantise) on synthetic tracks
    import numpy as np, notation_mock as nm, synth
    CLS = {"kick": 0, "snare": 1, "hat": 3, "crash": 4}
    for kind in ("rock44", "hat16_44", "halftime44"):
        audio, truth = synth.make_track(kind, seed=0, bars=8)
        M = truth["beats_per_bar"]
        beats = [(float(t), i % M) for i, t in enumerate(truth["beats"])]
        mh = [(t, CLS[n], min(v, 1.0)) for t, n, v in truth["events"] if n in CLS]
        mh.sort()
        proto, subs = nm.quantise(mh, beats, M, False)
        times = [b[0] for b in beats] + [beats[-1][0] + 0.5]
        agree = total = 0
        for k, pb in enumerate(proto[:-1]):       # the prototype drops the hits of the very last beat (no next beat); this does not
            bar = quantize_bar(times[k * M:(k + 1) * M + 1], mh)
            for c in range(5):
                total += 1
                agree += (set(bar["onsets"][c]) == pb["cls"][c]) if bar["subs"] == subs else 0
        assert agree == total, (kind, agree, total)
        print(f"  {kind}: {total} bar/class slot sets identical to notation_mock")
    print("notation_reference: all checks passed")


if __name__ == "__main__":
    main()
