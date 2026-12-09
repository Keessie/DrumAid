"""Reference implementation of the DrumAid beat / downbeat / meter detector.

The Swift port (DrumAid/BeatAnalyzer.swift) mirrors this file step by step.
Input: mono float audio at 44.1 kHz (the drum stem). Output: beat times with beat-in-bar labels.
"""
import math
import numpy as np

SR = 44100
HOP = 441                    # 100 frames per second
NFFT = 2048
FPS = SR / HOP
GAMMA = 100.0                # log compression
FLUX_LAG = 2                 # frames
BANDS_HZ = [(30, 150), (150, 1500), (1500, 9000)]      # kick / body / cymbals+snare crack
BAND_WEIGHTS = [1.0, 1.0, 0.6]
BPM_MIN, BPM_MAX = 50.0, 220.0
PRIOR_BPM, PRIOR_SIGMA_OCT = 118.0, 0.6
SLOW_DOUBLE_BPM = 66.0
TERNARY_FOUR_BPM = 105.0
W_SECTION = 1.0
USE_CYMBAL_CUE = True
W_CYMBAL = 1.0
HARMONIC_2 = 0.25
DOUBLE_RATIO = 0.55
TEMPO_WIN = 800              # frames (8 s)
TEMPO_HOP = 200              # frames (2 s)
TEMPO_SWITCH_PENALTY = 6.0
W_FILL = 1.5
W_REENTRY = 2.5
DP_TIGHTNESS = 100.0
ONSET_BIAS_FRAMES = 0.0      # calibrated constant, see calibrate()


# ---------------------------------------------------------------- features

def onset_strength(x):
    """Returns (O, band_flux[3, T]) at 100 fps. O is normalised to mean 1."""
    n = len(x)
    T = n // HOP + 1
    win = np.hanning(NFFT + 1)[:-1].astype(np.float64)         # periodic Hann
    norm = win.sum() / 2.0
    pad = np.zeros(n + NFFT)
    pad[NFFT // 2: NFFT // 2 + n] = x
    nb = NFFT // 2 + 1
    L = np.zeros((T, nb))
    for t in range(T):
        seg = pad[t * HOP: t * HOP + NFFT] * win
        mag = np.abs(np.fft.rfft(seg)) / norm
        L[t] = np.log1p(GAMMA * mag)
    bin_hz = SR / NFFT
    flux = np.zeros((len(BANDS_HZ), T))
    for t in range(FLUX_LAG, T):
        prev = L[t - FLUX_LAG]
        pm = prev.copy()
        pm[1:] = np.maximum(pm[1:], prev[:-1])
        pm[:-1] = np.maximum(pm[:-1], prev[1:])
        d = np.maximum(L[t] - pm, 0.0)
        for b, (lo, hi) in enumerate(BANDS_HZ):
            k0, k1 = int(math.ceil(lo / bin_hz)), int(math.ceil(hi / bin_hz))
            flux[b, t] = d[k0:k1].mean()
    # per-band scale: 95th percentile of the non-zero part
    for b in range(flux.shape[0]):
        nz = np.sort(flux[b][flux[b] > 1e-6])
        scale = nz[int(0.95 * (len(nz) - 1))] if len(nz) else 1.0
        flux[b] /= max(scale, 1e-6)
    O = sum(w * flux[b] for b, w in enumerate(BAND_WEIGHTS))
    O = O / max(O.mean(), 1e-6)
    return O, flux


# ---------------------------------------------------------------- ADTOF-based onset function

def onset_from_adtof(A, mode="proc"):
    """Replace the FFT-flux onset function with ADTOF class activations A[T, 5] (kick, snare, toms, hihat, cymbals).
    Returns (O, flux[3, T]) with the same meaning as onset_strength: low = kick, mid = snare/toms, high = hats/cymbals."""
    T = len(A)
    X = np.asarray(A, dtype=np.float64)
    if mode == "proc":      # onset-like: activation minus its trailing 100 ms average, rectified
        k = 10
        c = np.concatenate([np.zeros((1, 5)), np.cumsum(np.concatenate([np.repeat(X[:1], k, 0), X]), axis=0)])
        avg = (c[k + 1:] - c[1:-k]) / (k + 1) if False else None
        out = np.zeros_like(X)
        for t in range(T):
            lo = max(0, t - k)
            out[t] = X[t] - X[lo:t + 1].mean(0)
        X = np.maximum(out, 0.0)
    flux = np.zeros((4, T))
    flux[0] = X[:, 0]
    flux[1] = np.maximum(X[:, 1], X[:, 2])
    flux[2] = np.maximum(X[:, 3], X[:, 4])
    flux[3] = X[:, 4]                                  # cymbals only (crash / ride)
    for b in range(4):
        nz = np.sort(flux[b][flux[b] > 1e-6])
        scale = nz[int(0.95 * (len(nz) - 1))] if len(nz) else 1.0
        flux[b] /= max(scale, 1e-6)
    O = sum(w * flux[b] for b, w in enumerate(BAND_WEIGHTS))
    O = O / max(O.mean(), 1e-6)
    return O, flux


# ---------------------------------------------------------------- tempo

def local_tempo(O):
    """Per-frame beat period (in frames) from windowed autocorrelation + Viterbi smoothing."""
    T = len(O)
    lag_min = int(math.floor(60.0 * FPS / BPM_MAX))
    lag_max = int(math.ceil(60.0 * FPS / BPM_MIN))
    lags = np.arange(lag_min, lag_max + 1)
    # high-pass: subtract moving average (1 s)
    k = int(FPS)
    ma = np.convolve(O, np.ones(k) / k, mode="same")
    H = np.maximum(O - ma, 0.0)
    centers, S = [], []
    start = 0
    while True:
        end = min(start + TEMPO_WIN, T)
        if end - start < TEMPO_WIN // 2 and centers:
            break
        w = H[start:end]
        ac = np.zeros(4 * lag_max + 2)
        for l in range(1, min(len(ac), len(w) - 1)):
            ac[l] = np.dot(w[:-l], w[l:]) / (len(w) - l)
        ac0 = max(np.dot(w, w) / len(w), 1e-9)
        ac /= ac0
        row = np.zeros(len(lags))
        for i, l in enumerate(lags):
            e = ac[l]
            if 2 * l < len(ac): e += HARMONIC_2 * ac[2 * l]
            bpm = 60.0 * FPS / l
            prior = math.exp(-0.5 * (math.log2(bpm / PRIOR_BPM) / PRIOR_SIGMA_OCT) ** 2)
            row[i] = e * prior
        S.append(row)
        centers.append((start + end) / 2.0)
        if end >= T:
            break
        start += TEMPO_HOP
    S = np.array(S)
    S = S / max(S.max(), 1e-9)
    W, N = S.shape
    # Viterbi over lag index with penalty on |log2 change|
    logl = np.log2(lags.astype(float))
    pen = TEMPO_SWITCH_PENALTY * np.abs(logl[:, None] - logl[None, :])
    score = S[0].copy()
    back = np.zeros((W, N), dtype=int)
    for w in range(1, W):
        cand = score[None, :] - pen            # [to, from]
        back[w] = np.argmax(cand, axis=1)
        score = S[w] + cand[np.arange(N), back[w]]
    path = np.zeros(W, dtype=int)
    path[-1] = int(np.argmax(score))
    for w in range(W - 1, 0, -1):
        path[w - 1] = back[w][path[w]]
    # parabolic refinement of the chosen lag on the window's own curve
    period = []
    for w in range(W):
        i = path[w]
        p = float(lags[i])
        if 0 < i < N - 1:
            a, b, c = S[w][i - 1], S[w][i], S[w][i + 1]
            den = a - 2 * b + c
            if abs(den) > 1e-12:
                p += 0.5 * (a - c) / den
        period.append(p)
    return np.interp(np.arange(T), centers, period)


# ---------------------------------------------------------------- beat DP

def track_beats(O, period):
    T = len(O)
    Oz = O / max(O.std(), 1e-6)
    C = np.zeros(T)
    back = -np.ones(T, dtype=int)
    for t in range(T):
        p = period[t]
        lo = max(0, t - int(round(2.0 * p)))
        hi = t - int(round(0.5 * p))
        best, arg = 0.0, -1
        if hi >= lo:
            taus = np.arange(lo, hi + 1)
            sc = C[taus] - DP_TIGHTNESS * np.log((t - taus) / p) ** 2
            j = int(np.argmax(sc))
            if sc[j] > best:
                best, arg = sc[j], int(taus[j])
        C[t] = Oz[t] + best
        back[t] = arg
    tail = max(0, T - 1 - int(round(period[-1])))
    t = tail + int(np.argmax(C[tail:]))
    path = []
    while t >= 0:
        path.append(t)
        t = back[t]
    path.reverse()
    return np.array(path, dtype=int)


def refine_and_trim(path, O):
    """Drop leading / trailing beats that sit in silence."""
    if len(path) < 4:
        return path
    strength = np.array([O[max(0, p - 4): p + 5].max() for p in path])
    thr = 0.25 * np.median(strength)
    keep = np.where(strength >= thr)[0]
    if len(keep) == 0:
        return path
    return path[keep[0]: keep[-1] + 1]


# ---------------------------------------------------------------- meter / downbeat

def _peak(arr, centre, half):
    lo = int(round(centre - half))
    hi = int(round(centre + half)) + 1
    lo = max(lo, 0)
    hi = min(hi, len(arr))
    return float(arr[lo:hi].max()) if hi > lo else 0.0


def beat_features(path, period, flux, O):
    """Per beat: [low, mid, high] on the beat + O at 1/2, 1/3, 2/3 of the following interval."""
    F = []
    for i, p in enumerate(path):
        per = period[min(p, len(period) - 1)]
        if i + 1 < len(path):
            per = path[i + 1] - p
        half = 0.10 * per
        on = [_peak(flux[b], p, half) for b in range(3)]
        sub = [_peak(O, p + f * per, 0.05 * per) for f in (1 / 2, 1 / 3, 2 / 3)]
        extra = [_peak(flux[3], p, half)] if flux.shape[0] > 3 else []
        F.append(on + sub + extra)
    return np.array(F)


def half_way_ratio(path, flux):
    """Energy (kick + body bands) half-way between tracked beats relative to on the beat.
    High values mean the tracker skipped every other beat."""
    if len(path) < 8:
        return 0.0
    lm = flux[0] + flux[1]
    on, half = [], []
    for i in range(len(path) - 1):
        per = path[i + 1] - path[i]
        on.append(_peak(lm, path[i], 0.1 * per))
        half.append(_peak(lm, path[i] + 0.5 * per, 0.07 * per))
    return float(np.mean(half) / (np.mean(on) + 1e-9))


def beat_activity(path, O):
    """Summed onset strength inside each beat interval (fills = high, breaks = ~0)."""
    a = []
    for i in range(len(path)):
        end = path[i + 1] if i + 1 < len(path) else path[i] + (path[i] - path[i - 1] if i else 50)
        a.append(float(O[path[i]: max(end, path[i] + 1)].sum()))
    return np.array(a)


def downbeat_cue(F, act, M):
    """Per-beat 'downbeat-ness' from drum evidence only."""
    Z = (F - F.mean(0)) / (F.std(0) + 1e-9)
    d = Z[:, 0] + 0.5 * Z[:, :3].sum(1)
    if F.shape[1] > 6 and USE_CYMBAL_CUE:
        d = d + W_CYMBAL * Z[:, 6]
    med = np.median(act)
    mad = 1.4826 * np.median(np.abs(act - med)) + 1e-9
    az = np.clip((act - med) / mad, 0.0, 4.0) / 4.0
    fill_prev = np.concatenate([[0.0], az[:-1]])
    silent = act < 0.15 * med
    reentry = np.zeros(len(act))
    for i in range(2, len(act)):
        if silent[i - 1] and silent[i - 2] and not silent[i]:
            reentry[i] = 1.0
    # activity level change around the beat: section / pattern changes start on a downbeat
    n = len(act)
    sect = np.zeros(n)
    for i in range(M, n - M):
        sect[i] = abs(act[i:i + M].mean() - act[i - M:i].mean())
    sz = np.clip(sect / (np.median(act) + 1e-9), 0.0, 1.0)
    return d + W_FILL * fill_prev + W_REENTRY * reentry + W_SECTION * sz


def estimate_meter(F, act, bpm):
    """Returns (beats_per_bar, ternary, phase, details)."""
    n = len(F)
    on_mean = F[:, :3].mean() + 1e-9
    A, B, Cc = F[:, 3].mean(), F[:, 4].mean(), F[:, 5].mean()
    sub_t = 0.5 * (B + Cc)
    ternary = bool(sub_t > 1.2 * A and sub_t > 0.15 * on_mean)

    Z = (F - F.mean(0)) / (F.std(0) + 1e-9)

    def sim(lag):
        if n - lag < 4:
            return 0.0
        a, b = Z[:-lag], Z[lag:]
        num = (a * b).sum(1)
        den = np.sqrt((a * a).sum(1) * (b * b).sum(1)) + 1e-9
        return float((num / den).mean())

    if ternary:
        # 6/8 (felt in two) and 12/8 / shuffle (felt in four) look alike in drums: decide by pulse speed,
        # unless a 9/8-like grouping clearly repeats better.
        cands = {2: 1.0, 4: 1.0, 3: 0.75}
        base = 4 if bpm >= TERNARY_FOUR_BPM else 2
        M = base
        if sim(3) > max(sim(2), sim(4)) + 0.2:
            M = 3
        scores = {m: sim(m) for m in cands}
    else:
        cands = {4: 1.0, 3: 0.85, 5: 0.6, 7: 0.55}
        scores = {m: pr * max(sim(m), 0.0) for m, pr in cands.items()}
        M = max(scores, key=scores.get)
    d = downbeat_cue(F, act, M)
    phase_scores = [d[ph::M].mean() if len(d[ph::M]) else -1e9 for ph in range(M)]
    phase = int(np.argmax(phase_scores))
    srt = sorted(scores.values(), reverse=True)
    conf = srt[0] / (srt[1] + 1e-9) if len(srt) > 1 and srt[1] > 0 else 9.9
    return M, ternary, phase, dict(sims={m: sim(m) for m in cands}, scores=scores, sub_t=sub_t, A=A, conf=conf)


# ---------------------------------------------------------------- top level

def analyze(x, verbose=False, adtof=None, adtof_mode="proc"):
    if adtof is None:
        O, flux = onset_strength(x)
    else:
        O, flux = onset_from_adtof(adtof, adtof_mode)
    period = local_tempo(O)
    path = track_beats(O, period)
    path = refine_and_trim(path, O)
    doubled = False
    ratio = half_way_ratio(path, flux)
    F = beat_features(path, period, flux, O)
    bpm_now = 60.0 * FPS / float(np.median(np.diff(path))) if len(path) > 1 else 0.0
    A, B, Cc = F[:, 3].mean(), F[:, 4].mean(), F[:, 5].mean()
    looks_ternary = 0.5 * (B + Cc) > 1.2 * A and 0.5 * (B + Cc) > 0.15 * (F[:, :3].mean() + 1e-9)
    too_slow = bpm_now < SLOW_DOUBLE_BPM and not looks_ternary
    if (ratio > DOUBLE_RATIO or too_slow) and bpm_now * 2 <= BPM_MAX + 25:
        period = period / 2.0
        path = refine_and_trim(track_beats(O, period), O)
        doubled = True
        F = beat_features(path, period, flux, O)
    act = beat_activity(path, O)
    bpm_est = 60.0 * FPS / float(np.median(np.diff(path))) if len(path) > 1 else 0.0
    M, ternary, phase, info = estimate_meter(F, act, bpm_est)
    info["doubled"] = doubled
    info["half_ratio"] = ratio
    times = (path - ONSET_BIAS_FRAMES) / FPS
    beat_in_bar = [((i - phase) % M) for i in range(len(path))]
    bpm = 60.0 / float(np.median(np.diff(times))) if len(times) > 1 else 0.0
    return dict(times=times, beat_in_bar=beat_in_bar, beats_per_bar=M, ternary=ternary,
                bpm=bpm, phase=phase, info=info)
