"""Python mirror of DrumAid/NotationView.swift (NotationLayout + NotationPainter): same constants, same drawing order, same
Bravura outlines, in points (1 unit = 1 pt) at iPhone width. Used to check the geometry of the Swift painter without a compiler.
Run: python3 tools/notation_swift_mirror.py /tmp/swiftmirror
"""
import os, sys
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.textpath import TextPath
from matplotlib.font_manager import FontProperties
from matplotlib.patches import PathPatch, Polygon, Rectangle
from matplotlib.path import Path as MPath
import notation_reference as nr
import synth

FONT = FontProperties(fname=os.path.join(os.path.dirname(__file__), "fonts", "Bravura.otf"))
INK, CHROME, ACCENT = "#f1ebdc", "#b0b5be", "#d18b40"
POS = [0.5, 2.5, 3.0, 4.5, 5.0]
CODE = dict(black=0xE0A4, x=0xE0A9, clef=0xE069, q=0xE4E5, e=0xE4E6, s=0xE4E7, dot=0xE1E7, f8=0xE240, f16=0xE242)


class Painter:
    def __init__(self, ax, S, width, per_system, time_digits):
        self.ax, self.S, self.W, self.per = ax, S, width, per_system
        self.margin = 2.2 * S
        self.staff_left = self.margin + 3.2 * S
        self.staff_right = width - self.margin
        base = self.margin + 6.2 * S
        self.bars_left = base + 1.3 * S + time_digits * 1.8 * S if time_digits else base + 0.6 * S
        self.bw = (width - self.margin - self.bars_left) / per_system
        self.V = S * 1.3                        # the staff is stretched vertically
        self.yb = 9.3 * self.V
        self.lw = max(0.8, S * 0.12)
        self.stem = max(1.0, S * 0.17)

    def y(self, sp): return self.yb - sp * self.V

    def glyph(self, code, x, sp, color):
        tp = TextPath((0, 0), chr(code), size=4 * self.S, prop=FONT)
        v = tp.vertices.copy()
        v[:, 0] += x
        v[:, 1] = self.y(sp) - v[:, 1]
        self.ax.add_patch(PathPatch(MPath(v, tp.codes), fc=color, ec="none"))

    def line(self, x0, y0, x1, y1, color, w):
        self.ax.plot([x0, x1], [y0, y1], color=color, lw=w, solid_capstyle="butt")

    def label(self, text, x, base, size, color, bold=False, anchor="left"):
        self.ax.text(x, base, text, fontsize=size * 216 / 216, color=color, ha="center" if anchor == "bottom" else "left",
                     va="baseline", fontweight="bold" if bold else "normal")

    def draw_system(self, bars, top=None, bottom=None):
        S = self.S
        for k in range(5):
            self.line(self.staff_left, self.y(k), self.staff_right, self.y(k), CHROME, self.lw)
        self.glyph(CODE["clef"], self.margin + 3.4 * S, 2.0, INK)
        self.line(self.staff_left, self.y(0), self.staff_left, self.y(4), CHROME, self.lw * 1.3)
        if top is not None:
            for n, sp in ((top, 3.0), (bottom, 1.0)):
                cur = self.margin + 6.2 * S
                for ch in str(n):
                    self.glyph(0xE080 + int(ch), cur, sp, INK)
                    cur += 1.8 * S
        for k, item in enumerate(bars):
            x0 = self.bars_left + k * self.bw
            self.draw_bar(item, x0, x0 + self.bw)

    def draw_bar(self, item, x0, x1):
        S = self.S
        bar = item["bar"]
        beats, subs = bar["beats"], bar["subs"]
        slots = max(beats * subs, 1)
        gx0, gx1 = x0 + 1.6 * S, x1 - 0.8 * S
        sx = lambda slot: gx0 + (gx1 - gx0) * slot / slots
        if item.get("playhead") is not None:
            self.ax.add_patch(Rectangle((x0, 1), x1 - x0, 12.6 * self.V - 2, fc=ACCENT, alpha=0.10, ec="none"))
        nsz = max(9, S * 1.5)
        tag = item.get("flag_color") or CHROME
        self.label(str(item["number"]), x0 + 2, self.y(8.0), nsz, tag, bold=True)
        if item.get("flag_text"):
            fx = x0 + 2 + len(str(item["number"])) * 0.9 * nsz * 0.62 + 0.8 * S
            self.ax.add_patch(Polygon([(fx, self.y(8.1)), (fx, self.y(9.1)), (fx + S, self.y(8.6))], fc=tag, ec="none"))
            self.label(item["flag_text"], fx + 1.4 * S, self.y(8.0), max(8, S * 1.15), tag)
        if not item.get("flag_text"):
            r = 7.5
            cx, cy = x1 - r - 4, max(r + 2, self.y(8.4))
            from matplotlib.patches import Circle
            self.ax.add_patch(Circle((cx, cy), r, fc="none", ec=CHROME, lw=1.2, alpha=0.8))
            self.line(cx - r * .5, cy, cx + r * .5, cy, CHROME, 1.2)
            self.line(cx, cy - r * .5, cx, cy + r * .5, CHROME, 1.2)
        self.line(x1, self.y(0), x1, self.y(4), CHROME, self.lw * 1.3)
        hands, feet = nr.notate(bar)
        self.voice(hands, subs, sx, True, bar)
        self.voice(feet, subs, sx, False, bar)
        if item.get("playhead") is not None:
            px = sx(item["playhead"] * slots)
            self.line(px, self.y(7.4), px, self.y(-2.9), ACCENT, max(1.5, S * 0.22))

    def voice(self, beats, subs, sx, up, bar):
        S = self.S
        for b, beat in enumerate(beats):
            if up:
                for slot, dur in nr.hand_rests(bar, b):
                    code = (CODE["q"] if dur == 4 else (CODE["e"] if dur in (3, 2) else CODE["s"])) if subs == 4 else (CODE["q"] if dur >= 3 else CODE["e"])
                    self.glyph(code, sx(slot) + 0.1 * S, 3.0, CHROME)
                    if dur == 3:
                        self.glyph(CODE["dot"], sx(slot) + 1.3 * S, 3.5, CHROME)
            tips = []
            for slot, dur, classes in beat["notes"]:
                x = sx(slot)
                sps = [POS[c] for c in classes]
                for c in classes:
                    if c == 4:
                        self.line(x - 0.35 * S, self.y(5.0), x + 1.55 * S, self.y(5.0), CHROME, self.lw)
                    self.glyph(CODE["x"] if c in (3, 4) else CODE["black"], x, POS[c], INK)
                if dur == 3:
                    sp = POS[classes[0]]
                    self.glyph(CODE["dot"], x + 1.5 * S, sp + 0.5 if abs(sp - round(sp)) < 1e-6 else sp, INK)
                low, high = min(sps), max(sps)
                if up:
                    tip = max(high + 2.8, 7.0 if high >= 4.5 else high + 2.8)
                    xs = x + 1.18 * S
                    self.line(xs, self.y(low + 0.15), xs, self.y(tip), INK, self.stem)
                    tips.append((xs, tip, dur))
                else:
                    tip = low - 2.8
                    self.line(x, self.y(low - 0.15), x, self.y(tip), INK, self.stem)
                    tips.append((x, tip, dur))
            self.beams(tips, subs, up)

    def beams(self, tips, subs, up):
        S = self.S
        beamed = [t for t in tips if nr.beam_level(t[2], subs) >= 1]
        if not beamed:
            return
        th = max(1.4, 0.5 * S)

        def beam(xa, xb, yy):
            top = yy if up else yy - th
            self.ax.add_patch(Rectangle((xa, top), xb - xa, th, fc=INK, ec="none"))

        if len(beamed) >= 2:
            common = max(t[1] for t in beamed) if up else min(t[1] for t in beamed)
            for x, tip, _ in beamed:
                self.line(x, self.y(tip), x, self.y(common), INK, self.stem)
            y1 = self.y(common)
            beam(beamed[0][0] - 0.6, beamed[-1][0] + 0.6, y1)
            for i, (x, tip, d) in enumerate(beamed):
                if nr.beam_level(d, subs) >= 2:
                    y2 = y1 + 0.75 * S * (1 if up else -1)
                    left = i > 0 and nr.beam_level(beamed[i - 1][2], subs) >= 2
                    right = i + 1 < len(beamed) and nr.beam_level(beamed[i + 1][2], subs) >= 2
                    if right:
                        beam(x - 0.6, beamed[i + 1][0] + 0.6, y2)
                    elif not left:
                        beam(x - 0.6, x + 1.1 * S, y2) if i + 1 < len(beamed) else beam(x - 1.1 * S, x + 0.6, y2)
        else:
            x, tip, d = beamed[0]
            if up:
                self.glyph(CODE["f16"] if nr.beam_level(d, subs) >= 2 else CODE["f8"], x, tip, INK)
            else:
                beam(x, x + S, self.y(tip))


def render(kind, out, bars_n=8, first=0, flags=None, current=None, width=402, rows=4):
    flags = flags or {}
    audio, truth = synth.make_track(kind, seed=0, bars=bars_n)
    M, ternary = truth["beats_per_bar"], truth["ternary"]
    CLS = {"kick": 0, "snare": 1, "tom": 2, "hat": 3, "crash": 4}
    beats = [float(t) for t in truth["beats"]]
    interval = beats[1] - beats[0]
    beats.append(beats[-1] + interval)
    hits = sorted((t, CLS[n], min(v, 1.0)) for t, n, v in truth["events"] if n in CLS)
    W = width
    nper = 2 if W < 600 else (3 if W < 900 else 4)
    S = min(max(W / (25 * nper + 9), 5), 11)
    H = 12.6 * S * 1.3 * rows
    fig = plt.figure(figsize=(W / 72, H / 72), dpi=216)
    fig.patch.set_facecolor("#161719")
    ax = fig.add_axes([0, 0, 1, 1])
    ax.set_xlim(0, W); ax.set_ylim(H, 0); ax.axis("off")
    n_bars = (len(beats) - 1) // M
    for row in range(rows):
        items = []
        for k in range(nper):
            idx = first + row * nper + k
            if idx >= n_bars:
                break
            bt = beats[idx * M: (idx + 1) * M + 1]
            bar = nr.quantize_bar(bt, hits, ternary=ternary)
            bar["compound"] = ternary
            item = dict(number=idx + 1, bar=bar)
            if idx in flags:
                item["flag_text"], item["flag_color"] = flags[idx]
            if current and current[0] == idx:
                item["playhead"] = current[1]
            items.append(item)
        digits = len(str(M * 3 if ternary else M)) if row == 0 else 0
        painter = Painter(ax, S, W, nper, digits)
        # shift the system down by its row offset
        sub = fig.add_axes([0, 1 - (row + 1) / rows, 1, 1 / rows])
        sub.set_xlim(0, W); sub.set_ylim(12.6 * S * 1.3, 0); sub.axis("off")
        painter.ax = sub
        painter.draw_system(items, *(((M * 3, 8) if ternary else (M, 4)) if row == 0 else (None, None)))
    os.makedirs(out, exist_ok=True)
    path = os.path.join(out, f"swift_mirror_{kind}.png")
    fig.savefig(path, facecolor=fig.get_facecolor())
    print(path, "S =", round(S, 2), "pt; page", round(W), "x", round(H), "pt")


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "/tmp/swiftmirror"
    render("rock44", out, flags={1: ("Section", "#f2c230"), 3: ("Fill", "#d94d45")}, current=(2, 0.4), bars_n=12, rows=4)
    render("hat16_44", out, rows=2)
    render("compound68", out, rows=2)
    # iPad portrait (820 pt) and landscape (1180 pt): 3 and 4 bars per line
    import shutil
    for w, name in ((820, "ipad_portrait"), (1180, "ipad_landscape")):
        render("rock44", out, flags={1: ("Section", "#f2c230")}, current=(2, 0.4), bars_n=16, rows=3, width=w)
        shutil.move(os.path.join(out, "swift_mirror_rock44.png"), os.path.join(out, f"swift_mirror_{name}.png"))
    render("rock44", out, flags={1: ("Section", "#f2c230"), 3: ("Fill", "#d94d45")}, current=(2, 0.4), bars_n=12, rows=4)


def render_sync(out, rows=3):
    """The sync test song the way the player now lays it out: beats from t = 0 (pick-up bar 1), thump on every beat from 1.0 s."""
    import covering_reference as cv
    detected = [(1.0 + 0.5 * i, i % 4) for i in range(64)]
    full, prefix = cv.covering(detected, 4, 34.0)
    starts, idx = cv.bar_layout(full)
    times = [b[0] for b in full]
    hits = [(t, 0, 1.0 if bib == 0 else 0.7) for t, bib in detected]
    W = 402
    S = min(max(W / (25 * 2 + 9), 5), 11)
    H = 12.6 * S * 1.3 * rows
    fig = plt.figure(figsize=(W / 72, H / 72), dpi=216)
    fig.patch.set_facecolor("#161719")
    for row in range(rows):
        items = []
        for k in range(2):
            bi = row * 2 + k
            if bi >= len(idx):
                break
            end = idx[bi + 1] if bi + 1 < len(idx) else len(full) - 1
            bt = times[idx[bi]: end + 1]
            bar = nr.quantize_bar(bt, hits)
            bar["compound"] = False
            item = dict(number=bi + 1, bar=bar)
            if bi == 0:
                item["playhead"] = 0.0
            items.append(item)
        sub = fig.add_axes([0, 1 - (row + 1) / rows, 1, 1 / rows])
        sub.set_xlim(0, W); sub.set_ylim(12.6 * S * 1.3, 0); sub.axis("off")
        painter = Painter(sub, S, W, 2, 1 if row == 0 else 0)
        painter.draw_system(items, *((4, 4) if row == 0 else (None, None)))
    path = os.path.join(out, "swift_mirror_sync.png")
    fig.savefig(path, facecolor=fig.get_facecolor())
    print(path, [(round(s, 2), i) for s, i in zip(starts[:4], idx[:4])])


if __name__ == "__main__" and len(sys.argv) > 2 and sys.argv[2] == "sync":
    render_sync(sys.argv[1])
