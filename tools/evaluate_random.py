import sys, time
import numpy as np
import synth_random as sr
import beat_reference as br
from evaluate import fmeasure


def run(seeds, verbose=False, analyze=br.analyze):
    rows = []
    for s in seeds:
        audio, truth = sr.random_song(s)
        res = analyze(audio)
        est, ref = res["times"], truth["beats"]
        f = fmeasure(est, ref)
        db_est = [t for t, b in zip(est, res["beat_in_bar"]) if b == 0]
        fd = fmeasure(db_est, truth["downbeats"])
        meter_ok = (res["beats_per_bar"] == truth["beats_per_bar"] and res["ternary"] == truth["ternary"]) or \
                   (truth["ternary"] and res["ternary"] and truth["beats_per_bar"] in (2, 4) and res["beats_per_bar"] in (2, 4))
        tempo_ratio = res["bpm"] / truth["bpm"]
        rows.append(dict(seed=s, f=f, fd=fd, meter=meter_ok, ratio=tempo_ratio, desc=truth["desc"], res=res))
        if verbose:
            print(f"seed {s:3d} {truth['desc']:34s} beatF {f:5.2f}  downF {fd:5.2f}  "
                  f"meter {'OK ' if meter_ok else 'BAD'}({res['beats_per_bar']}{'t' if res['ternary'] else ''})  tempo x{tempo_ratio:4.2f}")
    return rows


def summary(rows, label=""):
    n = len(rows)
    f = np.mean([r["f"] for r in rows])
    good_beats = np.mean([r["f"] >= 0.9 for r in rows])
    meter = np.mean([r["meter"] for r in rows])
    down = np.mean([r["fd"] >= 0.9 for r in rows])
    print(f"{label} n={n}: mean beatF {f:.3f} | songs beatF>=0.9: {good_beats:.0%} | meter correct: {meter:.0%} | downbeats>=0.9: {down:.0%}")


if __name__ == "__main__":
    a, b = int(sys.argv[1]), int(sys.argv[2])
    rows = run(range(a, b), verbose=len(sys.argv) > 3)
    summary(rows, f"seeds {a}-{b}")
