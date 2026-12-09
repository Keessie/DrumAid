"""Prototype of the drum notation look (run in the conda env; needs matplotlib + Bravura.otf).

Pipeline shown: detected beats (our tracker) + ADTOF hits (+7 ms) -> quantise to a 16th / triplet grid per bar
-> two voices (hands up, kick down) -> durations, rests, beams -> engrave with the Bravura music font.
"""
import sys, io, contextlib, warnings, os, math
warnings.filterwarnings("ignore")
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib import font_manager as fm
from matplotlib.patches import Rectangle, Polygon

import adtof_reference as ar, beat_reference as br, synth

FONT = os.path.join(os.path.dirname(__file__), "fonts", "Bravura.otf")      # run tools/get_bravura.sh first
BG, SURFACE, INK, CHROME, BRONZE = "#161719", "#232428", "#F1EBDC", "#B1B5BE", "#D08C40"
DRUM_COLOR = {0: "#D9A065", 1: "#F1EBDC", 2: "#B8653B", 3: "#B1B5BE", 4: "#F2C230"}
FLAG = {"yellow": "#F2C230", "red": "#D94D45", "purple": "#A675D9", "blue": "#5C99E6"}
# staff position (staff spaces above the bottom line) and notehead per class
POS = {0: 0.5, 1: 2.5, 2: 3.0, 3: 4.5, 4: 5.0}
XHEAD = {3, 4}
GLYPH = dict(black="\uE0A4", x="\uE0A9", clef="\uE069", q="\uE4E5", e="\uE4E6", s="\uE4E7", dot="\uE1E7",
             flag8="\uE240", flag16="\uE242")
TS = {n: chr(0xE080 + n) for n in range(10)}


def hits_and_beats(audio, activations, offset_ms=7.0):
    res = br.analyze(audio)
    hits = [(t + offset_ms / 1000.0, c, v) for t, c, v in ar.pick_all(activations)]
    beats = list(zip(res["times"], res["beat_in_bar"]))
    return hits, beats, res["beats_per_bar"], res["ternary"]


def quantise(hits, beats, M, ternary):
    """-> bars: list of dict(start, slots=M*subs, cls -> set(slot)), using the detected beats."""
    subs = 3 if ternary else 4
    times = np.array([b[0] for b in beats])
    d0 = next(i for i, b in enumerate(beats) if b[1] == 0)
    n_bars = (len(beats) - d0) // M
    bars = []
    for k in range(n_bars):
        b0 = d0 + k * M
        bars.append(dict(first=b0, slots=M * subs, cls={c: set() for c in range(5)}, vel={}))
    for t, c, v in hits:
        j = int(np.searchsorted(times, t, side="right")) - 1
        if j < d0 or j + 1 >= len(times):
            continue
        frac = (t - times[j]) / (times[j + 1] - times[j])
        pos = j - d0 + frac
        slot_f = pos * subs
        slot = int(round(slot_f))
        bar, s = divmod(slot, M * subs)
        if 0 <= bar < n_bars:
            bars[bar]["cls"][c].add(s)
            bars[bar]["vel"][(c, s)] = max(v, bars[bar]["vel"].get((c, s), 0))
    return bars, subs


class Engraver:
    def __init__(self, width=1500, S=11.0, dpi=100, feet_rests=False):
        self.W, self.S, self.dpi = width, S, dpi
        self.feet_rests = feet_rests
        self.fp = fm.FontProperties(fname=FONT, size=4 * S * 72 / dpi)
        self.small = fm.FontProperties(family="DejaVu Sans", size=S * 0.78 * 72 / dpi)
        self.tiny = fm.FontProperties(family="DejaVu Sans", size=S * 0.62 * 72 / dpi)
        self.items = []

    # staff position -> pixel y, given the staff's bottom line pixel y
    def y(self, yb, sp):
        return yb - sp * self.S

    def glyph(self, ax, x, yb, sp, g, color=INK):
        ax.text(x, self.y(yb, sp), g, fontproperties=self.fp, color=color, ha="left", va="baseline")

    def line(self, ax, x0, y0, x1, y1, color=INK, lw=1.2):
        ax.plot([x0, x1], [y0, y1], color=color, lw=lw, solid_capstyle="butt")

    # ---------------------------------------------------------------- one bar
    def engrave_bar(self, ax, bar, x0, x1, yb, M, subs, ternary, number, flag=None, playhead=None, mono=False):
        S = self.S
        pad = 1.6 * S
        gx0, gx1 = x0 + pad, x1 - 0.8 * S
        slots = M * subs
        def sx(slot):
            return gx0 + (gx1 - gx0) * slot / slots

        # bar background tint for the playhead bar
        if playhead is not None:
            ax.add_patch(Rectangle((x0, self.y(yb, 9.5)), x1 - x0, 14.2 * S, color=BRONZE, alpha=0.10, lw=0))
        # bar number + flag label
        ax.text(x0 + 2, self.y(yb, 7.9), str(number), fontproperties=self.small, color=(FLAG[flag[1]] if flag else CHROME),
                ha="left", va="baseline", fontweight="bold")
        if flag:
            col = FLAG[flag[1]]
            fx = x0 + 2 + 2.6 * S
            ax.add_patch(Polygon([[fx, self.y(yb, 8.0)], [fx, self.y(yb, 9.2)], [fx + 0.9 * S, self.y(yb, 8.6)]], color=col, lw=0))
            ax.text(fx + 1.2 * S, self.y(yb, 7.9), flag[0], fontproperties=self.tiny, color=col, ha="left", va="baseline")
        # barline
        self.line(ax, x1, self.y(yb, 0), x1, self.y(yb, 4), CHROME, 1.3)

        # voices
        hands = {s: [c for c in (1, 2, 3, 4) if s in bar["cls"][c]] for s in range(slots)}
        feet = {s: [0] if s in bar["cls"][0] else [] for s in range(slots)}
        self.voice(ax, hands, sx, yb, subs, M, up=True, mono=mono, bar=bar)
        self.voice(ax, feet, sx, yb, subs, M, up=False, mono=mono, bar=bar)

        # counting line
        names = ["la", "li"] if ternary else ["e", "&", "a"]
        for b in range(M):
            for k in range(subs):
                slot = b * subs + k
                label = str(b + 1) if k == 0 else (names[k - 1] if ternary else names[k - 1])
                ax.text(sx(slot) + 0.5 * S, self.y(yb, -4.6), label, fontproperties=self.tiny,
                        color=(INK if k == 0 else CHROME), ha="center", va="baseline", alpha=1.0 if k == 0 else 0.7)
        if playhead is not None:
            px = sx(playhead * slots)
            self.line(ax, px, self.y(yb, 7.2), px, self.y(yb, -3.0), BRONZE, 2.0)

    # ---------------------------------------------------------------- a voice: durations, rests, beams
    def voice(self, ax, onsets, sx, yb, subs, M, up, mono, bar):
        S = self.S
        per_beat = subs
        for b in range(M):
            base = b * per_beat
            slots = [s for s in range(base, base + per_beat) if onsets[s]]
            notes = []   # (slot, duration_in_slots, classes)
            for i, s in enumerate(slots):
                nxt = slots[i + 1] if i + 1 < len(slots) else base + per_beat
                notes.append((s, nxt - s, onsets[s]))
            # leading rest
            first = slots[0] if slots else None
            show_rests = up or self.feet_rests
            if first is None:
                if show_rests:
                    self.rest(ax, sx(base), yb, per_beat, up, per_beat)
                continue
            if first > base and show_rests:
                self.rest(ax, sx(base), yb, first - base, up, per_beat)
            # stems + heads
            tips = []
            for s, d, cl in notes:
                x = sx(s)
                ys = [POS[c] for c in cl]
                for c in cl:
                    col = INK if mono else DRUM_COLOR[c]
                    if c == 4:   # ledger line
                        self.line(ax, x - 0.35 * S, self.y(yb, 5.0), x + 1.55 * S, self.y(yb, 5.0), CHROME, 1.0)
                    self.glyph(ax, x, yb, POS[c], GLYPH["x"] if c in XHEAD else GLYPH["black"], col)
                    if d == 3 and subs == 4 or (subs == 3 and d == 2 and False):
                        pass
                dotted = (subs == 4 and d == 3) or (subs == 3 and d == 3)
                if dotted:
                    for c in cl[:1]:
                        dy = POS[c] + (0.5 if abs(POS[c] - round(POS[c])) < 1e-9 else 0)
                        self.glyph(ax, x + 1.5 * S, yb, dy, GLYPH["dot"], INK)
                stem_col = INK
                if up:
                    top = max(ys)
                    tip = max(top + 3.1, 7.0 if top >= 4.5 else top + 3.1)
                    xs = x + 1.18 * S
                    self.line(ax, xs, self.y(yb, min(ys) + 0.15), xs, self.y(yb, tip), stem_col, 1.2)
                else:
                    bot = min(ys)
                    tip = bot - 3.0
                    xs = x
                    self.line(ax, xs, self.y(yb, bot - 0.15), xs, self.y(yb, tip), stem_col, 1.2)
                tips.append((xs, tip, d))
            self.beams(ax, tips, yb, up, subs, per_beat)

    def beams(self, ax, tips, yb, up, subs, per_beat):
        S = self.S
        if not tips:
            return
        def level(d):      # number of beams a note of this duration (in slots) needs
            if subs == 4:
                return 2 if d == 1 else (1 if d in (2, 3) else 0)
            return 1 if d == 1 else 0       # ternary: eighths (1 slot) are beamed, longer are quarters
        beamed = [t for t in tips if level(t[2]) >= 1]
        # all beamed notes in a beat share one beam height (stem tips made equal)
        if len(beamed) >= 2:
            tip = max(t[1] for t in beamed) if up else min(t[1] for t in beamed)
            for xs, _, d in beamed:
                pass
            xs0 = beamed[0][0]
            for (xs, t, d) in beamed:
                # extend / shorten stems to the common tip
                self.line(ax, xs, self.y(yb, t), xs, self.y(yb, tip), INK, 1.2)
            x_first, x_last = beamed[0][0], beamed[-1][0]
            th = 0.5 * S
            sign = -1 if up else 1                      # beams hang towards the noteheads
            y1 = self.y(yb, tip)
            self.beam(ax, x_first - 0.6, x_last + 0.6, y1, th, sign)
            # secondary beams for sixteenths
            for i, (xs, t, d) in enumerate(beamed):
                if level(d) < 2:
                    continue
                y2 = y1 - sign * 0 + sign * 0.75 * S * -1 * -1
                y2 = y1 + (0.75 * S) * (1 if up else -1)
                left_ok = i > 0 and level(beamed[i - 1][2]) >= 2
                right_ok = i + 1 < len(beamed) and level(beamed[i + 1][2]) >= 2
                if right_ok:
                    self.beam(ax, xs - 0.6, beamed[i + 1][0] + 0.6, y2, th, sign)
                elif not left_ok:
                    stub = 1.1 * S
                    if i + 1 < len(beamed):
                        self.beam(ax, xs - 0.6, xs + stub, y2, th, sign)
                    else:
                        self.beam(ax, xs - stub, xs + 0.6, y2, th, sign)
        elif len(beamed) == 1:
            xs, t, d = beamed[0]
            g = GLYPH["flag16"] if level(d) == 2 else GLYPH["flag8"]
            if up:
                self.glyph(ax, xs - 0.0, yb, t, g, INK)
            else:
                # mirrored flag for down stems: draw the up-flag glyph flipped is complex -> short beam stub
                self.beam(ax, xs, xs + 1.0 * S, self.y(yb, t), 0.5 * S, 1)

    def beam(self, ax, xa, xb, y, th, sign):
        # polygon of thickness th, hanging from y in direction sign (+1 = down in pixel space, -1 = up)
        y0, y1 = (y, y + th) if sign > 0 else (y, y + th)
        ax.add_patch(Rectangle((xa, y if sign > 0 else y), xb - xa, th, color=INK, lw=0))

    def rest(self, ax, x, yb, dur_slots, up, per_beat):
        S = self.S
        sp = 3.0 if up else 0.6
        if per_beat == 4:
            g = {4: GLYPH["q"], 3: GLYPH["e"], 2: GLYPH["e"], 1: GLYPH["s"]}[dur_slots]
        else:
            g = {3: GLYPH["q"], 2: GLYPH["e"], 1: GLYPH["e"]}[dur_slots]
        col = CHROME
        self.glyph(ax, x + 0.1 * S, yb, sp, g, col)
        if (per_beat == 4 and dur_slots == 3) or (per_beat == 3 and dur_slots == 3):
            self.glyph(ax, x + 1.3 * S, yb, sp + 0.5, GLYPH["dot"], col)


def draw_page(path, bars, M, subs, ternary, title, ts, flags, playhead_bar=None, per_system=4, systems=2, mono=False,
              first_bar=0, width=1500, S=11.0, feet_rests=False):
    E = Engraver(width=width, S=S, feet_rests=feet_rests)
    S = E.S
    W = E.W
    sys_h = 17 * S
    H = int(systems * sys_h + 3 * S)
    fig = plt.figure(figsize=(W / E.dpi, H / E.dpi), dpi=E.dpi, facecolor=BG)
    ax = fig.add_axes([0, 0, 1, 1])
    ax.set_xlim(0, W); ax.set_ylim(H, 0); ax.axis("off"); ax.set_facecolor(BG)
    ax.text(14, 1.7 * S, title, fontproperties=E.small, color=CHROME, ha="left", va="baseline")
    margin = 2.2 * S
    for s in range(systems):
        yb = 3.0 * S + s * sys_h + 9.5 * S              # bottom staff line (pixel y)
        # staff lines
        for k in range(5):
            E.line(ax, margin + 3.2 * S, E.y(yb, k), W - margin, E.y(yb, k), CHROME, 1.0)
        # clef + time signature (first system only)
        E.glyph(ax, margin + 3.4 * S, yb, 2.0, GLYPH["clef"], INK)
        xstart = margin + 6.2 * S
        if s == 0:
            top, bot = ts
            E.glyph(ax, xstart, yb, 3.0, TS[top] if top < 10 else TS[top // 10] + TS[top % 10], INK)
            E.glyph(ax, xstart, yb, 1.0, TS[bot], INK)
            xstart += 3.0 * S
        else:
            xstart += 0.6 * S
        E.line(ax, margin + 3.2 * S, E.y(yb, 0), margin + 3.2 * S, E.y(yb, 4), CHROME, 1.3)
        bw = (W - margin - xstart) / per_system
        for k in range(per_system):
            idx = first_bar + s * per_system + k
            if idx >= len(bars):
                break
            x0 = xstart + k * bw
            fl = flags.get(idx)
            ph = None
            if playhead_bar is not None and idx == playhead_bar[0]:
                ph = playhead_bar[1]
            E.engrave_bar(ax, bars[idx], x0, x0 + bw, yb, M, subs, ternary, idx + 1, fl, ph, mono)
    fig.savefig(path, facecolor=BG)
    plt.close(fig)


def compare_figure(path, bars, hits, beats, M, subs, ternary, bar_indices, ts, width=1500, S=12.0):
    """Top: the Study grid (real hit timing).  Bottom: the quantised notation of the same bars.
    Small ticks on the grid mark the slot each hit was snapped to, so the quantisation residual is visible."""
    E = Engraver(width=width, S=S)
    times = np.array([b[0] for b in beats])
    d0 = next(i for i, b in enumerate(beats) if b[1] == 0)
    W = width
    H = int(34 * S)
    fig = plt.figure(figsize=(W / E.dpi, H / E.dpi), dpi=E.dpi, facecolor=BG)
    ax = fig.add_axes([0, 0, 1, 1]); ax.set_xlim(0, W); ax.set_ylim(H, 0); ax.axis("off")
    margin = 2.2 * S
    xstart = margin + 9.4 * S
    bw = (W - margin - xstart) / len(bar_indices)
    # ---- grid (top)
    lane_h = 1.9 * S
    gy0 = 3.2 * S
    ax.text(14, 1.7 * S, "Study grid (real timing)  vs  quantised notation   -   ticks mark the slot each hit snapped to",
            fontproperties=E.small, color=CHROME, ha="left", va="baseline")
    for row, cls in enumerate([4, 3, 2, 1, 0]):
        y = gy0 + row * lane_h
        ax.text(margin + 3.4 * S, y + lane_h * 0.7, ["KD", "SD", "TT", "HH", "CY"][cls],
                fontproperties=E.tiny, color=CHROME, ha="center", va="baseline")
        ax.plot([margin + 5.2 * S, W - margin], [y + lane_h, y + lane_h], color=CHROME, lw=0.5, alpha=0.2)
    for k, bi in enumerate(bar_indices):
        b0 = bars[bi]["first"]
        x0 = xstart + k * bw
        pad, gx1 = 1.6 * S, x0 + bw - 0.8 * S
        gx0 = x0 + pad
        def xb(t):
            j = int(np.searchsorted(times, t, side="right")) - 1
            j = min(max(j, b0 - 0), b0 + M - 1)
            frac = (t - times[j]) / (times[j + 1] - times[j])
            return gx0 + (gx1 - gx0) * ((j - b0) + frac) / M
        for b in range(M + 1):
            ax.plot([gx0 + (gx1 - gx0) * b / M] * 2, [gy0, gy0 + 5 * lane_h], color=CHROME, lw=1.2 if b in (0, M) else 0.9, alpha=0.6)
            if b < M:
                for q in range(1, subs):
                    xx = gx0 + (gx1 - gx0) * (b + q / subs) / M
                    ax.plot([xx, xx], [gy0, gy0 + 5 * lane_h], color=CHROME, lw=0.5, alpha=0.18)
        t_lo, t_hi = times[b0] - 0.02, times[b0 + M] - 0.02
        for t, c, v in hits:
            if t_lo <= t < t_hi:
                row = [4, 3, 2, 1, 0].index(c)
                x = xb(t)
                ax.add_patch(Rectangle((x - 2.5, gy0 + row * lane_h + lane_h * 0.18), 5, lane_h * 0.64, color=DRUM_COLOR[c], alpha=0.5 + 0.5 * min(v, 1), lw=0))
                # slot tick
                j = int(np.searchsorted(times, t, side="right")) - 1
                frac = (t - times[j]) / (times[j + 1] - times[j])
                slot = round(((j - b0) + frac) * subs)
                xs = gx0 + (gx1 - gx0) * slot / (M * subs)
                ax.plot([xs, xs], [gy0 + row * lane_h + lane_h * 0.12, gy0 + row * lane_h + lane_h * 0.88], color="white", lw=0.8, alpha=0.55)
    # ---- notation (bottom)
    yb = gy0 + 5 * lane_h + 14.5 * S
    for k in range(5):
        E.line(ax, margin + 3.2 * S, E.y(yb, k), W - margin, E.y(yb, k), CHROME, 1.0)
    E.glyph(ax, margin + 3.4 * S, yb, 2.0, GLYPH["clef"], INK)
    top, bot = ts
    E.glyph(ax, margin + 6.2 * S, yb, 3.0, TS[top], INK); E.glyph(ax, margin + 6.2 * S, yb, 1.0, TS[bot], INK)
    E.line(ax, margin + 3.2 * S, E.y(yb, 0), margin + 3.2 * S, E.y(yb, 4), CHROME, 1.3)
    for k, bi in enumerate(bar_indices):
        x0 = xstart + k * bw
        E.engrave_bar(ax, bars[bi], x0, x0 + bw, yb, M, subs, ternary, bi + 1)
    fig.savefig(path, facecolor=BG)
    plt.close(fig)


def load(kind, bars_n=10):
    audio, truth = synth.make_track(kind, seed=0, bars=bars_n)
    path = f"/tmp/act_mock_{kind}.npy"
    if os.path.exists(path):
        A = np.load(path)
    else:
        import torch
        from adtof_pytorch import create_frame_rnn_model, calculate_n_bins, load_pytorch_weights, get_default_weights_path
        with contextlib.redirect_stdout(io.StringIO()):
            model = create_frame_rnn_model(calculate_n_bins()).eval()
            load_pytorch_weights(model, get_default_weights_path(), strict=False)
        def run(w):
            with torch.no_grad():
                return model(torch.from_numpy(w)[None, :, :, None])[0].numpy()
        A = ar.chunked(run, ar.features(audio), 400)
        np.save(path, A)
    return audio, A


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "/tmp/notation"
    os.makedirs(out, exist_ok=True)
    # 1. 4/4 rock with a fill (bar 8) and a crash
    audio, A = load("rock44")
    hits, beats, M, ternary = hits_and_beats(audio, A)
    bars, subs = quantise(hits, beats, M, ternary)
    print("rock44: beats/bar", M, "ternary", ternary, "bars", len(bars), "hits", len(hits))
    flags = {4: ("Section", "yellow"), 7: ("Fill", "red")}
    draw_page(f"{out}/notation_44_colour.png", bars, M, subs, ternary, "Rock groove, 4/4, 120 BPM  -  detected beats + ADTOF hits", (4, 4), flags,
              playhead_bar=(5, 0.31), per_system=4, systems=2)
    draw_page(f"{out}/notation_44_mono.png", bars, M, subs, ternary, "Same bars, classic black-and-white ink", (4, 4), flags,
              playhead_bar=(5, 0.31), per_system=4, systems=2, mono=True)
    # iPhone portrait: 2 bars per line
    draw_page(f"{out}/notation_44_phone.png", bars, M, subs, ternary, "iPhone portrait: 2 bars per line", (4, 4), flags,
              playhead_bar=(5, 0.31), per_system=2, systems=4, width=780, S=11.5, first_bar=4)
    compare_figure(f"{out}/notation_44_compare.png", bars, hits, beats, M, subs, ternary, [5, 6], (4, 4))
    # 2. 6/8
    audio, A = load("compound68")
    hits, beats, M, ternary = hits_and_beats(audio, A)
    bars, subs = quantise(hits, beats, M, ternary)
    print("compound68: beats/bar", M, "ternary", ternary, "bars", len(bars), "hits", len(hits))
    draw_page(f"{out}/notation_68.png", bars, M, subs, ternary, "6/8 groove (felt in two)  -  triplet grid", (6, 8), {2: ("Break", "purple")},
              per_system=4, systems=2)
    draw_page(f"{out}/notation_68_phone.png", bars, M, subs, ternary, "6/8 on iPhone portrait: 2 bars per line", (6, 8), {2: ("Break", "purple")},
              per_system=2, systems=3, width=780, S=11.5)
