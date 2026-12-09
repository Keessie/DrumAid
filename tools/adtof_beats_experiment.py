"""Q: does ADTOF (class-aware onsets) improve beat / meter / downbeat detection compared to the FFT-flux front-end?
Runs the SAME tracker + meter + downbeat logic with two different onset sources on held-out random songs."""
import sys, os, io, contextlib, warnings
warnings.filterwarnings("ignore")
import numpy as np, torch
from adtof_pytorch import create_frame_rnn_model, calculate_n_bins, load_pytorch_weights, get_default_weights_path
import adtof_reference as ar, beat_reference as br, synth_random as sr
from evaluate import fmeasure

with contextlib.redirect_stdout(io.StringIO()):
    model = create_frame_rnn_model(calculate_n_bins()).eval()
    load_pytorch_weights(model, get_default_weights_path(), strict=False)
torch.set_num_threads(1)
CHUNK = 400


def run_window(w):
    with torch.no_grad():
        return model(torch.from_numpy(w)[None, :, :, None])[0].numpy()


def activations(seed, audio):
    path = f"/tmp/act_{seed}_{CHUNK}.npy"
    if os.path.exists(path):
        return np.load(path)
    a = ar.chunked(run_window, ar.features(audio), CHUNK)
    np.save(path, a)
    return a


def score(res, truth):
    est, ref = res["times"], truth["beats"]
    f = fmeasure(est, ref)
    db = [t for t, b in zip(est, res["beat_in_bar"]) if b == 0]
    fd = fmeasure(db, truth["downbeats"])
    meter = (res["beats_per_bar"] == truth["beats_per_bar"] and res["ternary"] == truth["ternary"]) or \
            (truth["ternary"] and res["ternary"] and truth["beats_per_bar"] in (2, 4) and res["beats_per_bar"] in (2, 4))
    return f, fd, meter


a, b = int(sys.argv[1]), int(sys.argv[2])
rows = {"flux": [], "adtof_proc": [], "adtof_proc+cymbal": []}
for seed in range(a, b):
    audio, truth = sr.random_song(seed)
    A = activations(seed, audio)
    rows["flux"].append(score(br.analyze(audio), truth))
    br.USE_CYMBAL_CUE = False
    rows["adtof_proc"].append(score(br.analyze(audio, adtof=A, adtof_mode="proc"), truth))
    br.USE_CYMBAL_CUE = True
    rows["adtof_proc+cymbal"].append(score(br.analyze(audio, adtof=A, adtof_mode="proc"), truth))
    print(f"seed {seed} " + "  ".join(f"{k}: F{v[-1][0]:.2f} D{v[-1][1]:.2f} {'M' if v[-1][2] else 'm'}" for k, v in rows.items()), flush=True)

print(f"\nseeds {a}-{b}  (n={b-a})")
print("front-end     beats F>=0.9   meter ok   downbeats F>=0.9   mean beatF")
for k, v in rows.items():
    v = np.array(v, dtype=float)
    print(f"{k:12s}  {np.mean(v[:,0] >= 0.9):6.0%}        {np.mean(v[:,2]):5.0%}      {np.mean(v[:,1] >= 0.9):6.0%}            {v[:,0].mean():.3f}")
