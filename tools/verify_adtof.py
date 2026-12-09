"""Verifies adtof_reference.py against the installed ADTOF-PyTorch package (run in the conda env)."""
import sys, wave
import numpy as np, torch
import adtof_pytorch as ap
from adtof_pytorch.audio import create_adtof_processor
from adtof_pytorch import PeakPicker, FRAME_RNN_THRESHOLDS, create_frame_rnn_model, calculate_n_bins, load_pytorch_weights, get_default_weights_path
import adtof_reference as ar


def read_wav(path):
    with wave.open(path, "rb") as w:
        n, ch, sw = w.getnframes(), w.getnchannels(), w.getsampwidth()
        raw = w.readframes(n)
    x = np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768.0
    return x.reshape(-1, ch).mean(axis=1) if ch > 1 else x


path = sys.argv[1]
x = read_wav(path)
print(f"audio {len(x)/ar.SR:.1f} s")

# 1. filterbank + features vs package
proc = create_adtof_processor()
fb_diff = np.abs(proc.filterbank - ar.make_filterbank()).max()
print(f"filterbank shape {proc.filterbank.shape}, max |diff| {fb_diff:.2e}")
ref = proc.apply_filterbank(proc.compute_stft(x)).T                    # [T, 84]
mine = ar.features(x)
print(f"features: package {ref.shape}, mine {mine.shape}, max |diff| {np.abs(ref - mine).max():.2e}, mean |diff| {np.abs(ref - mine).mean():.2e}")

# 2. model, full sequence
model = create_frame_rnn_model(calculate_n_bins()).eval()
load_pytorch_weights(model, get_default_weights_path(), strict=False)
with torch.no_grad():
    full = model(torch.from_numpy(mine)[None, :, :, None])[0].numpy()
print("activations", full.shape, "max per class", np.round(full.max(0), 2))

# 3. peak picking vs package
pk = PeakPicker(FRAME_RNN_THRESHOLDS, fps=100).pick(full[None], labels=ar.LABELS)[0]
n_ok, n_all = 0, 0
for c, lab in enumerate(ar.LABELS):
    idx, _, _ = ar.pick(full[:, c], ar.THRESHOLDS[c])
    mine_t = [round(i / 100.0, 6) for i in idx]
    ref_t = [round(t, 6) for t in pk[lab]]
    same = mine_t == ref_t
    n_ok += same
    print(f"  {ar.NAMES[c]:8s} package {len(ref_t):4d} hits, mine {len(mine_t):4d}  identical: {same}")
print("peak picking identical for", n_ok, "of 5 classes")
np.save("/tmp/full_act.npy", full)
