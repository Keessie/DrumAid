"""Preview of the planned Study notation (iPhone portrait): 2 bars per line, counting line, coloured flag labels,
vertical playhead, ALL NOTEHEADS WHITE. Uses the exact synthetic hits (no ADTOF needed) and the engine's quantiser logic
from notation_mock.py. Run: python3 tools/notation_preview.py /tmp/preview
"""
import os, sys
import numpy as np
import notation_mock as nm
import synth

CLS = {"kick": 0, "snare": 1, "tom": 2, "hat": 3, "crash": 4}


def preview(kind, out, title, ts, flags, playhead, first_bar=0, systems=4, bars_n=10, name=None):
    audio, truth = synth.make_track(kind, seed=0, bars=bars_n)
    M, ternary = truth["beats_per_bar"], truth["ternary"]
    beats = [(float(t), i % M) for i, t in enumerate(truth["beats"])]
    hits = [(t + 0.0, CLS[n], min(v, 1.0)) for t, n, v in truth["events"] if n in CLS]
    bars, subs = nm.quantise(hits, beats, M, ternary)
    nm.draw_page(os.path.join(out, name or f"preview_{kind}.png"), bars, M, subs, ternary, title, ts, flags,
                 playhead_bar=playhead, per_system=2, systems=systems, width=780, S=11.5, first_bar=first_bar, mono=True)
    print(kind, "bars", len(bars), "subs", subs)


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "/tmp/preview"
    os.makedirs(out, exist_ok=True)
    preview("rock44", out, "Rock groove 4/4, 120 BPM", (4, 4), {4: ("Section", "yellow"), 7: ("Fill", "red")}, (5, 0.31), first_bar=4)
    preview("hat16_44", out, "16th hi-hat groove 4/4, 90 BPM", (4, 4), {1: ("Section", "yellow")}, (2, 0.62), first_bar=0, systems=3)
    preview("compound68", out, "6/8 groove (felt in two), triplet grid", (6, 8), {2: ("Break", "purple")}, (1, 0.5), first_bar=0, systems=3)
