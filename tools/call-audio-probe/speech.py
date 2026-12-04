"""Analysis for `inject` / `record` / `mic` (docs/notes/hyperos-call-helper.md §5). speech.py dir source.pcm: for every start of the clip the log names (tone phases log one a second: read only their first row), find the clip in the far recording by cross-correlation
and compare it frame by frame (20 ms): latency, lost frames, spectral distance.
usage: speech.py dir source.pcm [recording.pcm clock.txt farKey]  (default downlink.pcm clock.txt far)
dir/inject.log holds the onsets (`inject`'s log, or lines written by whoever played the clip); dir/offsets.txt has
"near offset <ms>" (clock of those onsets minus the Mac's; 0 when the Mac played it) and "<farKey> offset <ms>" for the
recording phone, both from clockoff.py."""
import re, sys
import numpy as np

RATE, F = 16000, 320
d, srcf = sys.argv[1], sys.argv[2]
pcmf, clockf, dev = (sys.argv[3:6] if len(sys.argv) > 5 else ("downlink.pcm", "clock.txt", "far"))
off = dict(re.findall(r"(\S+) offset ([-+\d.]+)", open(f"{d}/offsets.txt").read()))
near, far = float(off.get("near", 0)), float(off[dev])
src = np.fromfile(srcf, "<i2").astype(float) / 32768
x = np.fromfile(f"{d}/{pcmf}", "<i2").astype(float) / 32768
c = np.loadtxt(f"{d}/{clockf}"); k, b = np.polyfit(c[:, 1], c[:, 2], 1)
far_index = lambda mac_ms: int((mac_ms + far - b) / k)
mac_ms = lambda i: i * k + b - far

# every start of the clip is one row: "A0" for a phase's first, "A0.1", "A0.2" for the clip played again in the same phase
names, first, n = {}, {}, {}
for l in open(f"{d}/inject.log"):
    m = re.search(r"---- phase (\w): (.*)", l)
    if m: cur = m.group(1) + str(sum(1 for q in n if q[0] == m.group(1))); n[cur] = 0; what = m.group(2)
    m = re.search(r"onset (\w) wrote ([\d.]+) plays ([-\d.]+)", l)
    if m:
        key = cur if n[cur] == 0 else f"{cur}.{n[cur]}"; n[cur] += 1
        names[key] = what; first[key] = (float(m.group(2)) - near, float(m.group(3)) - near)

def frames(v):
    n = len(v) // F
    return v[: n * F].reshape(n, F)

def band_spec(fr):
    w = np.hanning(F)
    s = np.abs(np.fft.rfft(fr * w, axis=1)) ** 2
    f = np.fft.rfftfreq(F, 1 / RATE)
    return s[:, (f >= 200) & (f <= 3400)]

L = len(src)
print(f"{'phase':5} {'what':50} {'write->ear':>10} {'play->ear':>9} {'corr':>5} {'lost%':>6} {'quiet%':>6} {'LSD dB':>6}")
for ph, what in names.items():
    if ph not in first: continue
    wrote, plays = first[ph]
    i0 = far_index(wrote)  # search 0..2.5 s after the write
    seg = x[i0 : i0 + L + int(2.5 * RATE)]
    if len(seg) < L: print(ph, "recording too short"); continue
    # coarse: envelope correlation at 5 ms; fine: raw correlation around it
    e = lambda v: np.sqrt(np.convolve(v * v, np.ones(80) / 80, "valid")[::80])
    es, eg = e(src), e(seg)
    cc = np.correlate(eg - eg.mean(), es - es.mean(), "valid")
    lag = int(np.argmax(cc)) * 80
    lo, hi = max(0, lag - 160), min(len(seg) - L, lag + 160)
    best, bl = -1, lag
    for t in range(lo, hi + 1, 2):
        r = np.dot(seg[t : t + L], src) / (np.linalg.norm(seg[t : t + L]) * np.linalg.norm(src) + 1e-12)
        if abs(r) > best: best, bl = abs(r), t
    rec = seg[bl : bl + L]
    t_ear = mac_ms(i0 + bl)
    # frame comparison over the frames where the source talks
    fs, fr = frames(src), frames(rec)
    es_db = 10 * np.log10((fs ** 2).mean(1) + 1e-12)
    er_db = 10 * np.log10((fr ** 2).mean(1) + 1e-12)
    active = es_db > es_db.max() - 30
    gain = np.median(er_db[active] - es_db[active])
    diff = er_db[active] - es_db[active] - gain
    lost = np.mean(diff < -15) * 100        # nearly gone
    quiet = np.mean(diff < -6) * 100        # clearly weaker than the rest
    ss, sr = band_spec(fs[active]), band_spec(fr[active])
    lsd = np.mean(np.sqrt(np.mean((10 * np.log10(ss + 1e-10) - 10 * np.log10(sr * 10 ** (-gain / 10) + 1e-10)) ** 2, axis=1)))
    print(f"{ph:5} {what[:50]:50} {t_ear - wrote:10.0f} {t_ear - plays:9.0f} {best:5.2f} {lost:6.1f} {quiet:6.1f} {lsd:6.1f}")
