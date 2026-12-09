"""Reference for DrumAid/Core/MIDIWriter.swift: drum hits + beat map -> Standard MIDI File (format 0) with a tempo map
that follows the detected beats, so the notes line up on the DAW's bar grid. Verified with mido."""
import math, struct

PPQ = 480
GM = [35, 38, 47, 42, 49]          # kick, snare, toms, hihat, cymbals


def _vlq(n):
    out = [n & 0x7F]
    n >>= 7
    while n:
        out.append((n & 0x7F) | 0x80)
        n >>= 7
    return bytes(reversed(out))


def _rnd(x):
    return int(math.floor(x + 0.5))


def drum_file(hits, beats, beats_per_bar, ternary, fallback_bpm=120.0):
    """hits: [(time, cls, strength)], beats: [(time, beat_in_bar)]."""
    M = max(1, beats_per_bar)
    beat_ticks = PPQ * 3 // 2 if ternary else PPQ
    max_t = max([h[0] for h in hits], default=0.0)
    if len(beats) < 2:
        iv = 60.0 / fallback_bpm
        n = int(math.ceil(max_t / iv)) + 2
        beats = [(k * iv, k % M) for k in range(n + 1)]
    times = [b[0] for b in beats]
    d0 = next((i for i, b in enumerate(beats) if b[1] == 0), 0)
    iv0 = times[1] - times[0]
    t_min = min([h[0] for h in hits], default=times[0])
    needed = int(math.ceil(max(0.0, times[0] - t_min) / iv0))
    lead = needed
    while (d0 + lead) % M != 0:
        lead += 1

    def to_tick(t):
        if t <= times[0]:
            k, frac = 0, (t - times[0]) / iv0
            return (lead + frac) * beat_ticks
        if t >= times[-1]:
            ivn = times[-1] - times[-2]
            return (lead + len(times) - 1 + (t - times[-1]) / ivn) * beat_ticks
        lo, hi = 0, len(times) - 1
        while hi - lo > 1:
            mid = (lo + hi) // 2
            if times[mid] <= t:
                lo = mid
            else:
                hi = mid
        frac = (t - times[lo]) / (times[lo + 1] - times[lo])
        return (lead + lo + frac) * beat_ticks

    events = []   # (tick, priority, order, bytes)
    order = 0

    def add(tick, prio, data):
        nonlocal order
        events.append((tick, prio, order, data))
        order += 1

    nn, dd = (M * 3, 3) if ternary else (M, 2)
    add(0, 0, bytes([0xFF, 0x58, 0x04, nn, dd, 24, 8]))

    def tempo_bytes(interval):
        us = _rnd(interval / (beat_ticks / PPQ) * 1e6)
        us = min(max(us, 200000), 3000000)
        return bytes([0xFF, 0x51, 0x03, (us >> 16) & 0xFF, (us >> 8) & 0xFF, us & 0xFF])

    if lead > 0:
        add(0, 1, tempo_bytes(iv0))
    for i in range(len(times)):
        interval = (times[i + 1] - times[i]) if i + 1 < len(times) else (times[i] - times[i - 1])
        add((lead + i) * beat_ticks, 1, tempo_bytes(interval))

    for t, cls, strength in hits:
        tick = max(0, _rnd(to_tick(t)))
        vel = min(127, max(1, _rnd(40 + 87 * min(max(strength, 0.0), 1.0))))
        note = GM[cls]
        add(tick, 3, bytes([0x99, note, vel]))
        add(tick + PPQ // 8, 2, bytes([0x89, note, 0]))

    events.sort(key=lambda e: (e[0], e[1], e[2]))
    track = bytearray()
    last = 0
    for tick, _, _, data in events:
        track += _vlq(tick - last) + data
        last = tick
    track += _vlq(0) + bytes([0xFF, 0x2F, 0x00])
    return b"MThd" + struct.pack(">IHHH", 6, 0, 1, PPQ) + b"MTrk" + struct.pack(">I", len(track)) + bytes(track)
