"""Golden data for the Swift ADTOF tests (run in the conda env). Writes into Tests/TestData."""
import io, os, json, contextlib, warnings, wave
warnings.filterwarnings("ignore")
import numpy as np, torch
from adtof_pytorch import create_frame_rnn_model, calculate_n_bins, load_pytorch_weights, get_default_weights_path
import adtof_reference as ar, midi_reference as mr

OUT = os.path.join(os.path.dirname(__file__), "..", "Tests", "TestData")
with wave.open(os.path.join(OUT, "rock44.wav"), "rb") as w:
    x = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float32) / 32768.0
with contextlib.redirect_stdout(io.StringIO()):
    model = create_frame_rnn_model(calculate_n_bins()).eval()
    load_pytorch_weights(model, get_default_weights_path(), strict=False)
torch.set_num_threads(1)


def run_window(w):
    with torch.no_grad():
        return model(torch.from_numpy(np.ascontiguousarray(w, dtype=np.float32))[None, :, :, None])[0].numpy()


def rnd(a, n=7):
    return np.round(np.asarray(a, dtype=np.float64), n).tolist()


feat = ar.features(x)
T = feat.shape[0]
CH = 400
act = ar.chunked(run_window, feat, CH)
act = np.round(act.astype(np.float64), 6).astype(np.float32)          # exactly what the JSON carries
hits = ar.pick_all(act)

# fake model for the chunk-merge test (deterministic, cheap)
def fake(w):
    return np.stack([w[:, 7 * c + 3] * 0.5 for c in range(5)], axis=1).astype(np.float32)

fake_out = ar.chunked(fake, feat[:1000], 128)

# Core ML parity: torch outputs for two 400-frame windows (features computed by the Python front-end)
par = np.concatenate([run_window(feat[s:s + CH]) for s in (0, 800)], axis=0).astype(np.float32)
par.tofile(os.path.join(OUT, "adtof_parity_expected.f32"))

golden = dict(
    frames=int(T), bins=int(feat.shape[1]),
    featureRows={str(i): rnd(feat[i]) for i in (0, 1, 500, 1500, T - 1)},
    featureSum=float(feat.astype(np.float64).sum()),
    activations=rnd(act.reshape(-1), 6),
    hits=[dict(t=round(t, 4), c=int(c), v=round(v, 5)) for t, c, v in hits],
    chunkTest=dict(frames=1000, chunk=128, rows={str(i): rnd(fake_out[i]) for i in (0, 63, 64, 500, 937, 999)},
                   sum=float(fake_out.astype(np.float64).sum())),
    parityStarts=[0, 800], parityChunk=CH,
)
json.dump(golden, open(os.path.join(OUT, "adtof_golden.json"), "w"))

# MIDI golden: small deterministic cases (times chosen to avoid rounding ties)
beats = [(0.5 + 0.5 * i, i % 4) for i in range(16)]
mh = [(0.25, 0, 0.9), (0.5, 0, 1.0), (0.5, 3, 0.4), (1.0, 1, 0.8), (1.25, 3, 0.5), (3.0, 4, 0.6), (7.5, 0, 0.7)]
cases = [
    dict(name="binary", beatsPerBar=4, ternary=False, beats=beats, hits=mh),
    dict(name="ternary", beatsPerBar=2, ternary=True, beats=[(0.6 + 0.6 * i, i % 2) for i in range(12)],
         hits=[(0.3, 0, 0.9), (0.6, 0, 1.0), (1.2, 1, 0.8), (2.4, 3, 0.4), (5.0, 4, 0.5)]),
]
mid = dict(cases=[])
for c in cases:
    data = mr.drum_file(c["hits"], c["beats"], c["beatsPerBar"], c["ternary"])
    mid["cases"].append(dict(name=c["name"], beatsPerBar=c["beatsPerBar"], ternary=c["ternary"],
                             beats=[dict(time=t, beatInBar=b) for t, b in c["beats"]],
                             hits=[dict(time=t, cls=k, strength=s) for t, k, s in c["hits"]],
                             hex=data.hex()))
json.dump(mid, open(os.path.join(OUT, "midi_golden.json"), "w"))
print("frames", T, "hits", len(hits), "golden json KB", os.path.getsize(os.path.join(OUT, "adtof_golden.json")) // 1024)
