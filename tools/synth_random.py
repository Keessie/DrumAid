"""Randomised drum-song generator with ground truth, for held-out evaluation.

Varies meter (4/4, 3/4, 5/4, 7/4, 6/8, 9/8, 12/8), tempo, groove, hat pattern, phrase length, fills, crashes,
breaks, count-ins, leading silence, timing jitter, velocity, tempo drift, sudden tempo change, bleed noise.
"""
import numpy as np
import synth

SR = synth.SR


def random_song(seed):
    rng = np.random.default_rng(10_000 + seed)
    r = rng.random()
    if r < 0.60:
        kind = ("bin", 4)
    elif r < 0.72:
        kind = ("bin", 3)
    elif r < 0.78:
        kind = ("bin", 5)
    elif r < 0.82:
        kind = ("bin", 7)
    elif r < 0.92:
        kind = ("tern", 2)
    elif r < 0.96:
        kind = ("tern", 4)
    else:
        kind = ("tern", 3)
    mode, M = kind
    ternary = mode == "tern"
    spb = 3 if ternary else 4                    # steps per beat

    if ternary:
        bpm0 = rng.uniform(55, 105)              # dotted-quarter pulse
    elif M == 4:
        bpm0 = rng.uniform(70, 170)
    else:
        bpm0 = rng.uniform(90, 170)

    n_bars = int(rng.choice([16, 24, 32]))
    sect = int(rng.choice([4, 8]))
    jitter = rng.uniform(2.5, 9.0)
    lead = rng.choice([0.0, 0.0, 0.8, 2.0])
    count_in = bool(rng.random() < 0.3)

    # ---- groove vocabulary (positions in steps within one bar)
    if mode == "bin" and M == 4:
        kick_opts = [[0, 8], [0, 7, 8], [0, 6, 8], [0, 10], [0, 3, 8, 10], [0, 8, 11], [0, 2, 8, 10], [0, 4, 8, 12]]
        snare = {0: [4, 12], 1: [4, 12], 2: [4, 12], 3: [8]}[int(rng.choice([0, 0, 1, 2, 3]))]
    elif mode == "bin" and M == 3:
        kick_opts = [[0], [0, 6]]
        snare = [4, 8]
    elif mode == "bin" and M == 5:
        kick_opts = [[0, 12], [0, 8, 12], [0, 12, 14]]
        snare = [8, 16] if rng.random() < 0.5 else [8, 18]
    elif mode == "bin" and M == 7:
        kick_opts = [[0, 16], [0, 12, 16]]
        snare = [8, 20]
    elif M == 2:
        kick_opts = [[0], [0, 4]]
        snare = [3]
    elif M == 4:
        kick_opts = [[0, 6], [0, 5, 6]]
        snare = [3, 9]
    else:
        kick_opts = [[0], [0, 4]]
        snare = [3, 6]
    hat_mode = rng.choice(["eighth", "sixteenth", "quarter", "offbeat"]) if not ternary else rng.choice(["third", "beat"])
    bar_steps = M * spb

    # ---- tempo map: slow random walk, optional sudden change / final ritard
    total_beats = n_bars * M
    bpm = np.empty(total_beats)
    cur = bpm0
    change_at = int(rng.integers(total_beats // 3, 2 * total_beats // 3)) if rng.random() < 0.2 else None
    change_factor = rng.choice([0.88, 0.92, 1.08, 1.12])
    for i in range(total_beats):
        if change_at is not None and i == change_at:
            cur *= change_factor
        cur *= 1.0 + rng.normal(0, 0.0015)
        bpm[i] = cur
    if rng.random() < 0.2:
        k = min(2 * M, total_beats)
        bpm[-k:] *= np.linspace(1.0, 0.85, k)
    start = lead + 0.3
    beat_t = [start]
    for i in range(total_beats):
        beat_t.append(beat_t[-1] + 60.0 / bpm[i])
    beat_t = np.array(beat_t)

    ev = []
    j = lambda: rng.normal(0, jitter / 1000.0)
    v = lambda base: base * rng.uniform(0.75, 1.1)

    def at(beat_index, frac):
        i = int(beat_index)
        return beat_t[i] + frac * (beat_t[i + 1] - beat_t[i])

    def step_time(bar, step):
        b, s = divmod(step, spb)
        return at(bar * M + b, s / spb)

    crash_p = rng.choice([0.0, 0.5, 0.9])
    fill_p = rng.choice([0.2, 0.6, 0.9])
    break_p = rng.choice([0.0, 0.0, 0.15])
    kick_sel = kick_opts[int(rng.integers(len(kick_opts)))]
    kick_alt = kick_opts[int(rng.integers(len(kick_opts)))]

    for bar in range(n_bars):
        sec_start = bar % sect == 0
        last_of_sect = bar % sect == sect - 1
        is_break = (break_p > 0 and bar % sect == sect - 2 and bar > 0 and rng.random() < break_p)
        do_fill = last_of_sect and rng.random() < fill_p
        if is_break:
            continue
        if sec_start and rng.random() < crash_p:
            ev.append((step_time(bar, 0) + j(), "crash", v(0.9)))
        ks = kick_sel if (bar % 2 == 0) else kick_alt
        fill_from = bar_steps - (2 * spb if rng.random() < 0.6 else spb) if do_fill else bar_steps
        for k in ks:
            if k < fill_from:
                ev.append((step_time(bar, k) + j(), "kick", v(1.0)))
        for s in snare:
            if s < fill_from:
                ev.append((step_time(bar, s) + j(), "snare", v(0.9)))
        if hat_mode == "eighth":
            hs = range(0, bar_steps, 2)
        elif hat_mode == "sixteenth":
            hs = range(0, bar_steps)
        elif hat_mode == "quarter":
            hs = range(0, bar_steps, 4)
        elif hat_mode == "offbeat":
            hs = range(2, bar_steps, 4)
        elif hat_mode == "third":
            hs = range(0, bar_steps)
        else:
            hs = range(0, bar_steps, 3)
        for h in hs:
            if h < fill_from:
                ev.append((step_time(bar, h) + j(), "hat", v(0.75 if h % spb == 0 else 0.45)))
        if do_fill:
            for s in range(fill_from, bar_steps):
                if (s % (1 if not ternary else 1) == 0):
                    ev.append((step_time(bar, s) + j(), "snare" if rng.random() < 0.75 else "kick", v(0.7)))

    truth_beats = beat_t[:-1]
    downbeats = beat_t[0:-1:M]
    if count_in:
        ci = [beat_t[0] - (M - k) * 60.0 / bpm0 for k in range(M)]
        for t in ci:
            ev.append((t + j(), "hat", v(1.0)))
        truth_beats = np.concatenate([ci, truth_beats])
        downbeats = np.concatenate([[ci[0]], downbeats])
        shift = M
    else:
        shift = 0
    # the generator started the music at `start`; make sure count-in is not before t=0
    t_min = min(e[0] for e in ev)
    if t_min < 0.05:
        off = 0.1 - t_min
        ev = [(t + off, n, vv) for t, n, vv in ev]
        truth_beats = truth_beats + off
        downbeats = downbeats + off
    duration = beat_t[-1] + 1.2 + (0 if not count_in else 0.5)
    audio = synth.render(ev, duration + 0.5, seed)
    # bleed / noise bed
    noise_db = rng.choice([-60, -45, -38])
    audio = audio + (10 ** (noise_db / 20)) * rng.standard_normal(len(audio)).astype(np.float32)
    # beats before first audible event are not part of the truth
    return audio.astype(np.float32), dict(events=ev, beats=truth_beats, downbeats=downbeats, beats_per_bar=M, ternary=ternary,
                                          bpm=bpm0, desc=f"{M}{'t' if ternary else ''} {bpm0:.0f}bpm {hat_mode} j{jitter:.0f}ms"
                                                          f"{' count-in' if count_in else ''}{' lead' if lead else ''}")
