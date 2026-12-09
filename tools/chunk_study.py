"""How much accuracy does a fixed chunk length cost? Compares ADTOF hits from chunked inference against
full-sequence inference and against the synthetic ground truth. Run in the conda env."""
import sys, time, warnings
warnings.filterwarnings("ignore")
import numpy as np, torch
from adtof_pytorch import create_frame_rnn_model, calculate_n_bins, load_pytorch_weights, get_default_weights_path
import adtof_reference as ar
import synth, synth_random
from evaluate import fmeasure

import io, contextlib
with contextlib.redirect_stdout(io.StringIO()):
    model = create_frame_rnn_model(calculate_n_bins()).eval()
    load_pytorch_weights(model, get_default_weights_path(), strict=False)
torch.set_num_threads(1)


def run_window(w):
    with torch.no_grad():
        return model(torch.from_numpy(w)[None, :, :, None])[0].numpy()


NAME2CLASS = {"kick": 0, "snare": 1, "hat": 3, "crash": 4}


def class_times(hits, c):
    return [t for t, k, _ in hits if k == c]


def truth_times(events, c):
    return sorted(t for t, n, _ in events if NAME2CLASS.get(n) == c)


songs = []
for kind in ["rock44", "waltz34", "compound68", "ritard44"]:
    a, t = synth.make_track(kind, seed=0, bars=10)
    songs.append((kind, a, t["events"]))
for s in (3, 5, 11, 12):
    a, t = synth_random.random_song(s)
    songs.append((f"rand{s}", a, t["events"]))

chunks = [100, 200, 400, 800]
rows = {c: [] for c in ["full"] + chunks}
for name, audio, events in songs:
    feat = ar.features(audio)
    t0 = time.time()
    full = run_window(feat)
    acts = {"full": full}
    for ch in chunks:
        acts[ch] = ar.chunked(run_window, feat, ch)
    hits = {k: ar.pick_all(v) for k, v in acts.items()}
    for k in rows:
        # F-measure per class (kick, snare, hihat, cymbals) vs truth, tolerance 30 ms; macro over classes that exist
        fs = []
        for c in (0, 1, 3, 4):
            ref = truth_times(events, c)
            if len(ref) < 2:
                continue
            fs.append(fmeasure(class_times(hits[k], c), ref, tol=0.03))
        agree = np.mean([fmeasure(class_times(hits[k], c), class_times(hits["full"], c), tol=0.03)
                         for c in (0, 1, 3) if len(class_times(hits["full"], c)) > 2])
        mae = float(np.abs(acts[k] - full).mean())
        rows[k].append((np.mean(fs), agree, mae))
    print(f"{name:10s} {len(audio)/44100:5.1f}s  done in {time.time()-t0:4.1f}s", flush=True)

print("\nchunk   F vs truth (kick/snare/hat/cym)   F vs full-sequence hits   mean |activation diff|")
for k in rows:
    r = np.array(rows[k])
    label = "full " if k == "full" else f"{k:5d}"
    print(f"{label}   {r[:,0].mean():.3f}                              {r[:,1].mean():.3f}                     {r[:,2].mean():.4f}")
