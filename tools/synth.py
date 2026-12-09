"""Synthetic drum-track generator with ground truth (beats, downbeats, meter).

Used to verify the beat / meter detector without needing copyrighted audio.
Instruments are simple synthesised kick / snare / hat / crash, with timing jitter and velocity variation.
"""
import numpy as np

SR = 44100


def _kick(rng):
    t = np.arange(int(0.30 * SR)) / SR
    f = 45 + 110 * np.exp(-t * 28)
    ph = 2 * np.pi * np.cumsum(f) / SR
    return np.sin(ph) * np.exp(-t * 14) + 0.25 * rng.standard_normal(len(t)) * np.exp(-t * 200)


def _snare(rng):
    t = np.arange(int(0.22 * SR)) / SR
    noise = rng.standard_normal(len(t))
    noise = noise - np.convolve(noise, np.ones(8) / 8, mode="same")        # crude high-pass
    return 0.7 * noise * np.exp(-t * 22) + 0.5 * np.sin(2 * np.pi * 190 * t) * np.exp(-t * 28)


def _hat(rng):
    t = np.arange(int(0.07 * SR)) / SR
    noise = rng.standard_normal(len(t))
    noise = np.diff(noise, prepend=0)                                      # high-pass
    return 0.35 * noise * np.exp(-t * 90)


def _crash(rng):
    t = np.arange(int(0.9 * SR)) / SR
    noise = rng.standard_normal(len(t))
    noise = np.diff(noise, prepend=0)
    return 0.5 * noise * np.exp(-t * 4)


def render(events, duration, seed=0):
    """events: list of (time_s, name, velocity)."""
    rng = np.random.default_rng(seed)
    samples = {"kick": _kick(rng), "snare": _snare(rng), "hat": _hat(rng), "crash": _crash(rng)}
    out = np.zeros(int(duration * SR) + SR)
    for t, name, vel in events:
        s = samples[name]
        i = int(round(t * SR))
        if i < 0 or i >= len(out):
            continue
        n = min(len(s), len(out) - i)
        out[i:i + n] += s[:n] * vel
    out = out[: int(duration * SR)]
    peak = np.max(np.abs(out)) + 1e-9
    return (0.8 * out / peak).astype(np.float32)


def tempo_map(bpm_fn, beats_total, start=0.5):
    """Beat times for a (possibly changing) tempo: bpm_fn(beat_index) -> bpm."""
    times = [start]
    for i in range(beats_total):
        times.append(times[-1] + 60.0 / bpm_fn(i))
    return np.array(times)


def make_track(kind, seed=0, jitter_ms=4.0, bars=16):
    """Returns (audio, truth) where truth = dict(beats, downbeat_idx, beats_per_bar, ternary)."""
    rng = np.random.default_rng(seed + 1)
    ev = []
    j = lambda: rng.normal(0, jitter_ms / 1000.0)
    v = lambda base: base * rng.uniform(0.8, 1.1)

    if kind in ("rock44", "ritard44", "break44", "halftime44", "hat16_44"):
        M = 4
        if kind == "ritard44":
            bpm_fn = lambda i: 130 - 30 * i / (bars * M)
        elif kind == "hat16_44":
            bpm_fn = lambda i: 90
        else:
            bpm_fn = lambda i: 120
        beats = tempo_map(bpm_fn, bars * M)
        for bar in range(bars):
            for b in range(M):
                i = bar * M + b
                t0, t1 = beats[i], beats[i + 1]
                at = lambda f: t0 + f * (t1 - t0)
                if kind == "break44" and bar == 6:
                    continue
                fill = (bar % 8 == 7 and b >= 2)
                if b == 0 and bar % 8 == 0:
                    ev.append((at(0) + j(), "crash", v(0.9)))
                if kind == "halftime44":
                    if b == 0: ev.append((at(0) + j(), "kick", v(1.0)))
                    if b == 2: ev.append((at(0) + j(), "snare", v(0.9)))
                else:
                    if b in (0, 2): ev.append((at(0) + j(), "kick", v(1.0)))
                    if b in (1, 3) and not fill: ev.append((at(0) + j(), "snare", v(0.9)))
                if b == 2 and bar % 2 == 1:
                    ev.append((at(0.5) + j(), "kick", v(0.8)))
                if fill:
                    for f in (0, 0.25, 0.5, 0.75):
                        ev.append((at(f) + j(), "snare", v(0.7)))
                if kind == "hat16_44":
                    for f in (0, 0.25, 0.5, 0.75):
                        ev.append((at(f) + j(), "hat", v(0.8 if f == 0 else 0.5)))
                elif not fill:
                    for f in (0, 0.5):
                        ev.append((at(f) + j(), "hat", v(0.8 if f == 0 else 0.55)))
        truth_beats = beats[:-1]
        dur = beats[-1] + 1.0
        return render(ev, dur, seed), dict(events=ev, beats=truth_beats, downbeat_idx=0, beats_per_bar=4, ternary=False)

    if kind == "waltz34":
        M = 3
        beats = tempo_map(lambda i: 140, bars * M)
        for bar in range(bars):
            for b in range(M):
                i = bar * M + b
                t0, t1 = beats[i], beats[i + 1]
                at = lambda f: t0 + f * (t1 - t0)
                if b == 0:
                    ev.append((at(0) + j(), "kick", v(1.0)))
                    if bar % 8 == 0: ev.append((at(0) + j(), "crash", v(0.9)))
                else:
                    ev.append((at(0) + j(), "snare", v(0.8)))
                for f in (0, 0.5):
                    ev.append((at(f) + j(), "hat", v(0.7 if f == 0 else 0.45)))
        return render(ev, beats[-1] + 1.0, seed), dict(events=ev, beats=beats[:-1], downbeat_idx=0, beats_per_bar=3, ternary=False)

    if kind == "compound68":
        # felt in two: 2 dotted-quarter beats per bar, ternary subdivision, kick on 1, snare on 2
        M = 2
        beats = tempo_map(lambda i: 100, bars * M)
        for bar in range(bars):
            for b in range(M):
                i = bar * M + b
                t0, t1 = beats[i], beats[i + 1]
                at = lambda f: t0 + f * (t1 - t0)
                if b == 0:
                    ev.append((at(0) + j(), "kick", v(1.0)))
                    if bar % 8 == 0: ev.append((at(0) + j(), "crash", v(0.9)))
                else:
                    ev.append((at(0) + j(), "snare", v(0.9)))
                for f in (0, 1 / 3, 2 / 3):
                    ev.append((at(f) + j(), "hat", v(0.75 if f == 0 else 0.5)))
        return render(ev, beats[-1] + 1.0, seed), dict(events=ev, beats=beats[:-1], downbeat_idx=0, beats_per_bar=2, ternary=True)

    if kind == "odd54":
        M = 5
        beats = tempo_map(lambda i: 150, bars * M)
        for bar in range(bars):
            for b in range(M):
                i = bar * M + b
                t0, t1 = beats[i], beats[i + 1]
                at = lambda f: t0 + f * (t1 - t0)
                if b == 0:
                    ev.append((at(0) + j(), "kick", v(1.0)))
                    ev.append((at(0) + j(), "crash", v(0.8)))      # accent on the one
                if b == 3: ev.append((at(0) + j(), "kick", v(0.9)))
                if b in (2, 4): ev.append((at(0) + j(), "snare", v(0.9)))
                for f in (0, 0.5):
                    ev.append((at(f) + j(), "hat", v(0.7 if f == 0 else 0.45)))
        return render(ev, beats[-1] + 1.0, seed), dict(events=ev, beats=beats[:-1], downbeat_idx=0, beats_per_bar=5, ternary=False)

    raise ValueError(kind)


KINDS = ["rock44", "halftime44", "hat16_44", "ritard44", "break44", "waltz34", "compound68", "odd54"]
