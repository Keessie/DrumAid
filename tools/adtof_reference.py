"""Reference implementation of the ADTOF pipeline pieces that the app re-implements in Swift:

  1. front-end   : mono 44.1 kHz -> STFT (2048, hop 441, symmetric Hann, centred) -> 84-band log filterbank -> log10(1 + x)
  2. chunking    : fixed-length windows (the Core ML model has a fixed number of frames) merged with overlap-add
  3. peak picking: port of the madmom-style NotePeakPickingProcessor used by ADTOF-PyTorch

No librosa / madmom needed. Verified against the installed adtof_pytorch package (see verify_adtof.py).
"""
import numpy as np

SR = 44100
FPS = 100
HOP = 441
NFFT = 2048
LABELS = [35, 38, 47, 42, 49]                       # kick, snare, toms, hihat, cymbals
NAMES = ["kick", "snare", "toms", "hihat", "cymbals"]
THRESHOLDS = [0.22, 0.24, 0.32, 0.22, 0.30]


# ------------------------------------------------------------------ front-end

def make_filterbank():
    """Port of AudioProcessor._setup_filterbank (12 bands/octave, 20 Hz .. 20 kHz, unique bins, unit-sum rows)."""
    freqs = []
    f = 20.0
    factor = 2.0 ** (1.0 / 12)
    while f <= 20000.0 * (1.0 + 1e-12):
        freqs.append(f)
        f *= factor
    n_bins_fft = NFFT // 2
    fft_freqs = np.arange(n_bins_fft) * (SR / NFFT)          # == np.fft.fftfreq(...)[:1024] for the positive half
    bins = []
    last = -1
    for fr in freqs:
        b = int(np.argmin(np.abs(fft_freqs - fr)))
        if b > last:
            bins.append(b)
            last = b
    bins = np.array(bins)
    n_filters = len(bins) - 2
    fb = np.zeros((n_filters, n_bins_fft), dtype=np.float32)
    for i in range(n_filters):
        left, centre, right = int(bins[i]), int(bins[i + 1]), int(bins[i + 2])
        if right - left < 2:
            fb[i, left] = 1.0
            continue
        for b in range(left, centre):
            fb[i, b] = (b - left) / float(centre - left)
        fb[i, centre] = 1.0
        for b in range(centre + 1, min(right, n_bins_fft)):
            fb[i, b] = (right - b) / float(right - centre)
    sums = fb.sum(axis=1, keepdims=True)
    sums[sums == 0] = 1
    return (fb / sums).astype(np.float32)


_FB = None


def features(x):
    """x: mono float32 at 44.1 kHz. Returns [T, 84] float32 (log10(1 + filterbank @ |STFT|))."""
    global _FB
    if _FB is None:
        _FB = make_filterbank()
    x = np.asarray(x, dtype=np.float32)
    n = len(x)
    frames = 1 + n // HOP
    win = np.hanning(NFFT).astype(np.float32)                # symmetric Hann, like the package
    pad = np.zeros(n + NFFT, dtype=np.float32)
    pad[NFFT // 2: NFFT // 2 + n] = x
    out = np.zeros((frames, _FB.shape[0]), dtype=np.float32)
    for t in range(frames):
        seg = pad[t * HOP: t * HOP + NFFT] * win
        mag = np.abs(np.fft.rfft(seg))[: NFFT // 2].astype(np.float32)
        out[t] = np.log10(1.0 + _FB @ mag)
    return out


# ------------------------------------------------------------------ chunking

def chunked(run_chunk, feat, chunk, hop=None):
    """run_chunk(window[chunk, 84]) -> [chunk, 5]. Windows overlap by 50 % and are merged with a triangular weight."""
    hop = hop or chunk // 2
    T = feat.shape[0]
    acc = np.zeros((T, 5), dtype=np.float64)
    wsum = np.zeros(T, dtype=np.float64)
    j = np.arange(chunk)
    w = 1.0 - np.abs((j + 0.5) / chunk * 2.0 - 1.0)
    w = np.maximum(w, 0.02)
    start = 0
    while True:
        seg = np.zeros((chunk, feat.shape[1]), dtype=np.float32)
        n = min(chunk, T - start)
        seg[:n] = feat[start:start + n]
        y = run_chunk(seg)
        acc[start:start + n] += y[:n] * w[:n, None]
        wsum[start:start + n] += w[:n]
        if start + chunk >= T:
            break
        start += hop
    return (acc / wsum[:, None]).astype(np.float32)


# ------------------------------------------------------------------ peak picking

def _moving_average_edge(x, left, right):
    k = left + 1 + right
    padded = np.concatenate([np.full(left, x[0], x.dtype), x, np.full(right, x[-1], x.dtype)])
    c = np.concatenate([[0.0], np.cumsum(padded, dtype=np.float64)])
    return ((c[k:] - c[:-k]) / k).astype(np.float32)


def pick(activation, threshold, fps=FPS, pre_avg=0.1, post_avg=0.01, pre_max=0.02, post_max=0.01, combine=0.02):
    """Returns (frame_indices, values) of picked onsets. Mirrors NotePeakPickingProcessor.process."""
    act = np.asarray(activation, dtype=np.float32).reshape(-1)
    pa, qa = int(round(pre_avg * fps)), int(round(post_avg * fps))
    avg = _moving_average_edge(act, pa, qa)
    proc = np.maximum(0.0, act - avg)
    pm, qm = int(round(pre_max * fps)), int(round(post_max * fps))
    padded = np.concatenate([np.full(pm, proc[0], proc.dtype), proc, np.full(qm, proc[-1], proc.dtype)])
    wmax = np.max(np.stack([padded[k:k + len(proc)] for k in range(pm + 1 + qm)]), axis=0)
    is_peak = (proc >= wmax) & (proc >= threshold)
    idx = np.where(is_peak)[0]
    if idx.size == 0:
        return np.array([], dtype=int), np.array([], dtype=np.float32), proc
    comb = max(1, int(round(combine * fps)))
    kept = []
    group = [int(idx[0])]
    for i in idx[1:]:
        if i - group[-1] <= comb:
            group.append(int(i))
        else:
            kept.append(max(group, key=lambda g: proc[g]))
            group = [int(i)]
    kept.append(max(group, key=lambda g: proc[g]))
    kept = np.array(kept, dtype=int)
    return kept, proc[kept], proc


def pick_all(activations, thresholds=THRESHOLDS):
    """activations [T, 5] -> list of (time_s, class_index, peak_value)."""
    hits = []
    for c in range(activations.shape[1]):
        idx, vals, _ = pick(activations[:, c], thresholds[c])
        for i, v in zip(idx, vals):
            hits.append((float(i) / FPS, c, float(v)))
    hits.sort()
    return hits
