#!/usr/bin/env python3
"""Reference implementation of DrumAid/Core/PlaybackTiming.swift (same formulas, same constants).

The Swift code cannot be compiled in the assistant's sandbox, so the logic is mirrored here and
checked with synthetic numbers; Tests/PlaybackTimingTests.swift uses the same numbers.
Run:  python3 tools/playback_timing_reference.py
"""
import math


class PlaybackClock:
    def __init__(self, anchor_host=0.0, anchor_pos=0.0, rate=1.0):
        self.anchor_host, self.anchor_pos, self.rate = anchor_host, anchor_pos, rate

    def position(self, host):
        return self.anchor_pos + (host - self.anchor_host) * self.rate

    def host(self, pos):
        return self.anchor_host + (pos - self.anchor_pos) / self.rate

    def set_rate(self, new_rate, host):
        if host < self.anchor_host:          # not audible yet: only the rate changes
            self.rate = new_rate
            return
        self.anchor_pos = self.position(host)
        self.anchor_host = host
        self.rate = new_rate

    def delay_music(self, seconds):
        self.anchor_host += seconds


DEFAULT_THRESHOLD = 0.003


def first_frame(samples, threshold, gain=1.0):
    if not samples or gain <= 0:
        return None
    limit = threshold / gain
    for i, s in enumerate(samples):
        if abs(s) > limit:
            return i
    return None


def classify(ratio, rate):
    if abs(rate - 1) < 0.05:
        return "ambiguous" if abs(ratio - 1) < 0.05 else "unknown"
    if abs(ratio - rate) < 0.03:
        return "media"
    if abs(ratio - 1) < 0.03:
        return "output"
    return "unknown"


def slope(hosts, values):
    n = len(hosts)
    if n < 4 or hosts[-1] - hosts[0] < 1.0:
        return None
    mx, my = sum(hosts) / n, sum(values) / n
    sxy = sum((h - mx) * (v - my) for h, v in zip(hosts, values))
    sxx = sum((h - mx) ** 2 for h in hosts)
    return sxy / sxx if sxx > 0 else None


def drift_ppm(ratio, rate, domain):
    if domain == "media":
        return (ratio / rate - 1) * 1e6
    if domain in ("output", "ambiguous"):
        return (ratio - 1) * 1e6
    return None


def close(a, b, tol=1e-9):
    return abs(a - b) <= tol


def main():
    # --- clock -------------------------------------------------------------------------------
    c = PlaybackClock(anchor_host=100.0, anchor_pos=12.0, rate=1.0)
    assert close(c.position(102.5), 14.5)
    assert close(c.host(14.5), 102.5)
    assert close(c.position(99.9), 11.9)               # before the start: below anchor, not clamped
    c.set_rate(0.5, 102.0)                              # position continuous across a rate change
    assert close(c.position(102.0), 14.0) and close(c.rate, 0.5)
    assert close(c.position(104.0), 15.0)
    assert close(c.host(15.0), 104.0)
    c.delay_music(0.040)                                # music audible 40 ms later than thought
    assert close(c.position(104.040), 15.0)
    # rate change during the not-yet-audible lead-in must not move the audible start
    c2 = PlaybackClock(anchor_host=100.12, anchor_pos=5.0, rate=1.0)
    c2.set_rate(0.8, 100.05)                            # 70 ms before the music is audible
    assert close(c2.host(5.0), 100.12) and close(c2.rate, 0.8)
    assert close(c2.position(100.12 + 1.0), 5.0 + 0.8)

    # --- onset finder ------------------------------------------------------------------------
    sig = [0.0] * 1000 + [0.001] * 500 + [0.02] + [0.5] * 10
    assert first_frame(sig, DEFAULT_THRESHOLD) == 1500
    # gain 0.1: limit 0.03, only the 0.5 samples count -> index 1501
    assert first_frame(sig, DEFAULT_THRESHOLD, gain=0.1) == 1501
    assert first_frame([0.0] * 100, DEFAULT_THRESHOLD) is None
    assert first_frame([], DEFAULT_THRESHOLD) is None
    assert first_frame(sig, DEFAULT_THRESHOLD, gain=0.0) is None
    assert first_frame([-0.5], DEFAULT_THRESHOLD) == 0   # negative peaks count

    # --- frame domain + drift ------------------------------------------------------------------
    assert classify(1.0, 1.0) == "ambiguous"
    assert classify(0.5, 0.5) == "media"
    assert classify(1.0, 0.5) == "output"
    assert classify(0.7, 0.5) == "unknown"
    assert classify(0.5, 1.0) == "unknown"
    hosts = [i * 0.25 for i in range(20)]               # 4.75 s of snapshots every 250 ms
    vals = [h * 0.8 * (1 + 50e-6) for h in hosts]       # media domain at rate 0.8, node clock 50 ppm fast
    s = slope(hosts, vals)
    assert close(s, 0.8 * (1 + 50e-6), 1e-9)
    d = classify(s, 0.8)
    assert d == "media"
    assert abs(drift_ppm(s, 0.8, d) - 50.0) < 1e-3
    assert slope(hosts[:3], vals[:3]) is None           # too few samples
    assert slope([0, 0.2, 0.4, 0.6], [0, 0.2, 0.4, 0.6]) is None   # less than 1 s
    vals_out = [h * (1 - 20e-6) for h in hosts]         # output domain, 20 ppm slow
    s2 = slope(hosts, vals_out)
    d2 = classify(s2, 0.5)
    assert d2 == "output" and abs(drift_ppm(s2, 0.5, d2) + 20.0) < 1e-3
    assert drift_ppm(1.0, 1.0, "unknown") is None

    # --- gross-start-check arithmetic (done in the engine, mirrored here) ----------------------
    # requested start T, players really started T+d; first snapshot at host H sees F = H - (T+d) seconds
    # audible-position estimate = pos + F - L*rate; the clock predicts pos + (H - (T+L)) -> drift = d
    T, d_late, L, pos, H = 50.0, 0.085, 0.012, 7.0, 50.2
    clock = PlaybackClock(anchor_host=T + L, anchor_pos=pos, rate=1.0)
    F = H - (T + d_late)
    node_audible = pos + F - L * 1.0
    drift = clock.position(H) - node_audible
    assert close(drift, d_late)
    clock.delay_music(drift / 1.0)
    assert close(clock.position(H), node_audible)

    # --- hit timing: global + whole beats + fine ms
    def hit_total(global_ms, beats, bpm, fine):
        beat_ms = 60000.0 / bpm if bpm > 0 else 0.0
        return global_ms + beats * beat_ms + fine
    assert close(hit_total(7, 2, 120, -12), 995)
    assert close(hit_total(7, -1, 136, 20), 7 - 60000.0 / 136 + 20)
    assert close(hit_total(7, 3, 0, 0), 7)
    assert close(hit_total(0, 1, 60, 0), 1000)

    # --- media-timeline scheduling (MediaSchedule.plan)
    def plan(times, media_start, render, until, initial, sr=44100, ahead=0.4, margin=0.08):
        horizon = (media_start if initial else render) + ahead
        start = max(until, media_start - 0.001 if initial else render + margin)
        events = []
        for i, t in enumerate(times):
            if t < start:
                continue
            if t >= horizon:
                break
            frame = int(round((t - media_start) * sr))
            if frame >= 0:
                events.append((i, frame))
        return events, max(until, horizon)

    ev, until = plan([10.0, 10.5, 11.0, 11.5], 10.0, 10.0, 10.0, True)
    assert ev == [(0, 0)] and close(until, 10.4)
    times = [10.0 + 0.5 * k for k in range(20)]
    seen, frames = [], []
    ev, until = plan(times, 10.0, 10.0, 10.0, True)
    seen += [i for i, _ in ev]; frames += [f for _, f in ev]
    render = 10.0
    while render < 18.0:
        render += 0.05
        ev, until = plan(times, 10.0, render, until, False)
        seen += [i for i, _ in ev]; frames += [f for _, f in ev]
    assert seen == list(range(len(seen))) and len(seen) >= 16
    assert all(f == k * 22050 for k, f in enumerate(frames))
    ev, until = plan([10.0, 10.5, 11.0, 11.5, 12.0], 10.0, 11.2, 10.55, False)
    assert ev == [(3, 66150)] and close(until, 11.6)
    ev, _ = plan([10.0 - 0.04, 10.5 - 0.04], 10.0, 10.0, 10.0, True); assert ev == []
    ev, _ = plan([10.1, 10.3], 10.0, 10.0, 10.0, True); assert ev == [(0, 4410), (1, 13230)]

    # --- section repeat
    def loop_media(start, end, media_start, tau):
        first = end - media_start
        if tau < first:
            return media_start + max(tau, 0)
        return start + (tau - first) % (end - start)

    def loop_pieces(start, end, media_start, a, b):
        out, tau, length, first = [], max(a, 0), end - start, end - media_start
        while tau < b and len(out) < 64:
            if tau < first:
                stop = min(b, first); out.append((media_start + tau, media_start + stop, tau)); tau = stop
            else:
                rel = (tau - first) % length; stop = min(b, tau + (length - rel))
                out.append((start + rel, start + rel + (stop - tau), tau)); tau = stop
        return out

    assert close(loop_media(12, 16, 10, 0), 10) and close(loop_media(12, 16, 10, 5.5), 15.5)
    assert close(loop_media(12, 16, 10, 6.0), 12) and close(loop_media(12, 16, 10, 10.5), 12.5)
    assert close(loop_media(12, 16, 14, 1.9), 15.9) and close(loop_media(12, 16, 14, 2.5), 12.5)
    pcs = loop_pieces(12, 16, 10, 5.0, 11.0)
    assert len(pcs) == 3 and close(pcs[0][0], 15) and close(pcs[1][0], 12) and close(pcs[1][2], 6) and close(pcs[2][1], 13) and close(pcs[2][2], 10)

    def plan_loop(times, start, end, media_start, render, until, initial, sr=44100, ahead=0.4, margin=0.08):
        horizon = (media_start if initial else render) + ahead
        frm = max(until, media_start - 0.001 if initial else render + margin)
        ev = []
        for mf, mt, tl in loop_pieces(start, end, media_start, frm - media_start, horizon - media_start):
            for i, t in enumerate(times):
                if mf <= t < mt:
                    ev.append((i, int(round((tl + (t - mf)) * sr))))
        return ev, max(until, horizon)

    times = [10.0 + 0.5 * k for k in range(24)]
    frames, (ev, until) = [], plan_loop(times, 12.0, 14.0, 11.0, 11.0, 11.0, True)
    frames += [f for _, f in ev]
    render = 11.0
    while render < 20.0:
        render += 0.05
        ev, until = plan_loop(times, 12.0, 14.0, 11.0, render, until, False)
        frames += [f for _, f in ev]
    assert frames[:6] == [0, 22050, 44100, 66150, 88200, 110250] and frames[6] == 3 * 44100
    assert all(b - a == 22050 for a, b in zip(frames, frames[1:]))

    print("playback_timing_reference: all checks passed")


if __name__ == "__main__":
    main()
