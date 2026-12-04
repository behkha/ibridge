"""trace.py dir source.pcm: where the iPhone → caller delay sits, per play of the clip (docs/notes/hyperos-call-helper.md §6).
dir holds inject.log (macplay's lines: when each play left the Mac's speaker), offsets.txt (`host offset <ms>` from
clockoff.py: the host phone's clock minus the Mac's) and host.log (`adb logcat -d -s iBridge` of the phone that hosts
the iPhone, with the helper's `trace` on: AUDIO_TUNE --ei trace <seconds>).
The helper logs each uplink frame's arrival time and four 5 ms levels; the clip's own 5 ms levels are matched against
them, which gives mouth → helper for every frame (measured to the frame's first sample, so one 20 ms frame is inside).
Next to it: what the helper's queue held (upWait, ms each frame waited) and lost (silent, dropped) during that play.
Frames are counted as they reach the helper: one lost before it (the app's `dropped` or `late` above 0 in host.log)
shifts every later frame of that play by 20 ms, so read that play's max, not its min, with care."""
import re, sys, time
import numpy as np

RATE, Q = 16000, 80  # 5 ms
d, srcf = sys.argv[1], sys.argv[2]
host = float(re.search(r"host offset ([-+\d.]+)", open(f"{d}/offsets.txt").read()).group(1))
src = np.fromfile(srcf, "<i2").astype(float) / 32768
n = len(src) // Q
S = 10 * np.log10((src[: n * Q].reshape(n, Q) ** 2).mean(1) + 1e-10)

year = time.localtime().tm_year
def stamp(line):  # logcat's "MM-DD HH:MM:SS.mmm" as Mac-clock ms
    m = re.match(r"(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d)\.(\d{3})", line)
    return time.mktime((year, int(m[1]), int(m[2]), int(m[3]), int(m[4]), int(m[5]), 0, 0, -1)) * 1000 + int(m[6]) - host

arrive, level, stats = [], [], []
for l in open(f"{d}/host.log", errors="replace"):
    m = re.search(r"helper: trace (\d+) (.*)", l)
    if m:
        base = int(m[1])
        for e in m[2].split():
            t, lv = e.split(":")
            arrive.append(base + int(t) - host); level.append([int(v) for v in lv.split(",")])
        continue
    m = re.search(r"helper: relay route .* up=(\d+) silent=(\d+) upDropped=(\d+) upQueue=(\S+) upGap=(\S+) upWait=(\S+) trackMs=(\S+)", l)
    if m: stats.append((stamp(l), int(m[1]), int(m[2]), int(m[3]), m[4], m[5], m[6], m[7]))
arrive = np.array(arrive); E = np.array(level, float).reshape(-1)

def norm(v):
    v = np.clip(v, v.max() - 40, None)
    return (v - v.mean()) / (v.std() + 1e-9)

def avg(field, rows):  # the middle of "min/avg/max"
    v = [float(r[field].split("/")[1]) for r in rows if "/" in r[field]]
    return np.mean(v) if v else float("nan")

Sn = norm(S)
print(f"{'play':5} {'what':34} {'mouth->helper min/med/max':>26} {'corr':>5} {'wait ms':>7} {'queue':>5} {'track':>5} {'silent':>6} {'dropped':>7}")
count = {}
for l in open(f"{d}/inject.log"):
    m = re.search(r"---- phase (\w): (.*)", l)
    if m: letter, what = m[1], m[2]; continue
    m = re.search(r"onset \w wrote [\d.]+ plays ([\d.]+)", l)
    if not m: continue
    plays = float(m[1]); key = f"{letter}{count.get(letter, 0)}"; count[letter] = count.get(letter, 0) + 1
    # frames that arrived from just before the play to 1.2 s after: where the clip's first 5 ms may sit
    j0, j1 = np.searchsorted(arrive, plays - 100), np.searchsorted(arrive, plays + 1200)
    best, at = -2, None
    for q in range(j0 * 4, j1 * 4):
        seg = E[q : q + n]
        if len(seg) < n: break
        r = float(np.dot(norm(seg), Sn)) / n
        if r > best: best, at = r, q
    if at is None: print(f"{key:5} {what[:34]:34} no trace for this play"); continue
    # finer than 5 ms: a parabola through the match and its neighbours
    c = [float(np.dot(norm(E[at + k : at + k + n]), Sn)) / n if at + k >= 0 and len(E[at + k : at + k + n]) == n else best for k in (-1, 0, 1)]
    den = c[0] - 2 * c[1] + c[2]
    qf = at + (0.5 * (c[0] - c[2]) / den if den else 0)
    fr = np.arange((at + 3) // 4, (at + n) // 4)                 # frames wholly inside the clip
    lat = arrive[fr] - (plays + (fr * 4 - qf) * 5)               # arrival minus when the frame's first sample was spoken
    rows = [r for r in stats if plays + 1000 <= r[0] <= plays + n * 5 + 500]
    print(f"{key:5} {what[:34]:34} {lat.min():10.0f} {np.median(lat):7.0f} {lat.max():7.0f} {best:5.2f} {avg(6, rows):7.0f} {avg(4, rows):5.1f} {avg(7, rows):5.0f} "
          f"{sum(r[2] for r in rows):6d} {sum(r[3] for r in rows):7d}")
