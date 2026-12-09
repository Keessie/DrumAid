#!/usr/bin/env python3
"""Reference implementation of BeatTools.covering and BeatTools.barLayout (DrumAid/Core/BeatTools.swift)."""

def median_interval(ts):
    if len(ts) < 2: return 0.0
    d = sorted(b - a for a, b in zip(ts, ts[1:])); m = len(d) // 2
    return d[m] if len(d) % 2 else 0.5 * (d[m - 1] + d[m])

def covering(beats, M, duration):
    if len(beats) < 2 or duration <= 0: return beats, 0
    head = median_interval([b[0] for b in beats[:9]]); tail = median_interval([b[0] for b in beats[-9:]])
    if head <= 0.05 or tail <= 0.05: return beats, 0
    front = []; t, bib = beats[0]
    while t - head >= -0.0005 and len(front) < 4000:
        t -= head; bib = (bib - 1 + M) % M; front.append((max(t, 0), bib))
    back = []; t, bib = beats[-1]
    while t < duration and len(back) < 20000:
        t += tail; bib = (bib + 1) % M; back.append((t, bib))
    return front[::-1] + beats + back, len(front)

def bar_layout(beats):
    if not beats: return [], []
    down = [i for i, b in enumerate(beats) if b[1] == 0]
    origin = min(0, beats[0][0])
    if not down: return [origin], [0]
    if down[0] == 0:
        starts = [beats[i][0] for i in down]; starts[0] = origin
        return starts, down
    return [origin] + [beats[i][0] for i in down], [0] + down

def mk(start, iv, n, first, per): return [(start + i * iv, (first + i) % per) for i in range(n)]
close = lambda a, b: abs(a - b) < 1e-9

def main():
    r, p = covering(mk(2.3, .5, 8, 0, 4), 4, 6.3)
    assert p == 4 and close(r[0][0], 0.3) and r[0][1] == 0 and close(r[p][0], 2.3) and r[p][1] == 0 and r[p - 1][1] == 3
    assert all(b[0] >= 0 for b in r)
    r, p = covering(mk(0, .5, 8, 0, 4), 4, 3.5); assert p == 0 and len(r) == 8
    r, p = covering(mk(.2, .5, 6, 1, 4), 4, 3.2); assert p == 0 and close(r[0][0], .2)
    r, p = covering(mk(0, .5, 4, 0, 4), 4, 5.0); assert close(r[-1][0], 5.0) and len(r) == 11 and r[4][1] == 0 and r[7][1] == 3
    d = mk(4.0, .6, 5, 0, 4) + mk(4.0 + 5 * .6, .4, 12, 1, 4)
    r, p = covering(d, 4, 14.0); assert close(r[p - 1][0], 3.4) and close(r[p + len(d)][0], d[-1][0] + .4)
    assert covering([], 4, 10)[0] == [] and len(covering([(1, 0)], 4, 10)[0]) == 1 and covering(mk(1, .01, 5, 0, 4), 4, 10)[1] == 0
    # bar layout: pick-up bar
    s, i = bar_layout(mk(.2, .5, 10, 1, 4)); assert i == [0, 3, 7] and close(s[0], 0) and close(s[1], 1.7) and close(s[2], 3.7)
    r, p = covering(mk(2.3, .5, 8, 0, 4), 4, 6.3)
    s, i = bar_layout(r); assert i == [0, 4, 8, 12] and close(s[0], 0) and close(s[1], 2.3)
    assert bar_layout([]) == ([], []) and bar_layout([(1.0, 1), (1.5, 2)]) == ([0], [0])
    print("covering / bar layout mirror ok")

if __name__ == "__main__":
    main()
