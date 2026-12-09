"""Generates Tests/TestData (wav + expected.json) for the Swift unit tests.

Each track has the synthetic ground truth AND the output of the Python reference detector, so the
Swift port can be checked both against the truth and against the reference implementation.
"""
import json, os, wave, sys
import numpy as np
import synth, beat_reference as br
from evaluate import fmeasure

OUT = os.path.join(os.path.dirname(__file__), "..", "Tests", "TestData")
TRACKS = [("rock44", 10), ("waltz34", 10), ("compound68", 10), ("odd54", 8), ("ritard44", 10), ("break44", 10)]


def write_wav(path, x):
    pcm = np.clip(x * 32767.0, -32768, 32767).astype("<i2")
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(synth.SR)
        w.writeframes(pcm.tobytes())


def read_wav(path):
    with wave.open(path, "rb") as w:
        raw = w.readframes(w.getnframes())
    return (np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768.0)


os.makedirs(OUT, exist_ok=True)
expected = {"tracks": []}
for kind, bars in TRACKS:
    audio, truth = synth.make_track(kind, seed=0, bars=bars)
    path = os.path.join(OUT, f"{kind}.wav")
    write_wav(path, audio)
    x = read_wav(path)                       # analyse exactly what the Swift test will read
    res = br.analyze(x)
    M = truth["beats_per_bar"]
    est, ref = res["times"], truth["beats"]
    db_est = [t for t, b in zip(est, res["beat_in_bar"]) if b == 0]
    f = fmeasure(est, ref)
    fd = fmeasure(db_est, ref[truth["downbeat_idx"]::M])
    ok = res["beats_per_bar"] == M and res["ternary"] == truth["ternary"]
    print(f"{kind:12s} beatF {f:.3f} downbeatF {fd:.3f} meter {'OK' if ok else 'BAD'} bpm {res['bpm']:.1f}  "
          f"{os.path.getsize(path)/1e6:.1f} MB")
    assert f >= 0.95 and fd >= 0.9 and ok, f"reference fails on {kind}"
    expected["tracks"].append(dict(
        name=kind, file=f"{kind}.wav", beatsPerBar=M, ternary=bool(truth["ternary"]),
        truthBeats=[round(float(t), 4) for t in ref],
        truthDownbeats=[round(float(t), 4) for t in ref[truth["downbeat_idx"]::M]],
        refBeats=[round(float(t), 4) for t in est],
        refBeatInBar=[int(b) for b in res["beat_in_bar"]],
        refBeatsPerBar=int(res["beats_per_bar"]), refTernary=bool(res["ternary"])))
json.dump(expected, open(os.path.join(OUT, "expected.json"), "w"))
print("wrote", OUT)
