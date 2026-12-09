import sys, time
import numpy as np
import synth, beat_reference as br


def fmeasure(est, ref, tol=0.07):
    est, ref = np.asarray(est), np.asarray(ref)
    used = np.zeros(len(ref), bool)
    tp = 0
    for e in est:
        d = np.abs(ref - e)
        j = int(np.argmin(d))
        if d[j] <= tol and not used[j]:
            used[j] = True
            tp += 1
    p = tp / max(len(est), 1)
    r = tp / max(len(ref), 1)
    return 2 * p * r / max(p + r, 1e-9)


def evaluate(kinds=None, seeds=(0,), verbose=True):
    rows = []
    for kind in kinds or synth.KINDS:
        for seed in seeds:
            audio, truth = synth.make_track(kind, seed=seed)
            t0 = time.time()
            res = br.analyze(audio)
            dt = time.time() - t0
            ref = truth["beats"]
            est = res["times"]
            f = fmeasure(est, ref)
            # timing error of matched beats
            errs = []
            for e in est:
                j = int(np.argmin(np.abs(ref - e)))
                if abs(ref[j] - e) <= 0.07:
                    errs.append(e - ref[j])
            bias = 1000 * float(np.mean(errs)) if errs else float("nan")
            mad = 1000 * float(np.median(np.abs(errs))) if errs else float("nan")
            db_est = [t for t, b in zip(est, res["beat_in_bar"]) if b == 0]
            M = truth["beats_per_bar"]
            db_ref = ref[truth["downbeat_idx"]::M]
            fd = fmeasure(db_est, db_ref)
            meter_ok = res["beats_per_bar"] == M and res["ternary"] == truth["ternary"]
            rows.append((kind, seed, f, bias, mad, fd, meter_ok, res["bpm"], res["beats_per_bar"], res["ternary"], dt, res))
            if verbose:
                print(f"{kind:12s} s{seed}  beatF {f:5.3f}  bias {bias:6.1f}ms  |err| {mad:5.1f}ms  "
                      f"downbeatF {fd:5.3f}  meter {'OK ' if meter_ok else 'BAD'} ({res['beats_per_bar']}{'t' if res['ternary'] else ''}) "
                      f"bpm {res['bpm']:6.1f}  {dt:4.1f}s")
    return rows


if __name__ == "__main__":
    evaluate(seeds=tuple(range(int(sys.argv[1]) if len(sys.argv) > 1 else 1)))
