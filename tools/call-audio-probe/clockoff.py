"""clockoff.py serial...: each phone's wall clock minus the Mac's, in ms (for speech.py's offsets.txt)."""
import subprocess, sys, time
# Device wall clock minus Mac wall clock (ms): the device prints its clock every 100 ms over one adb shell; the smallest
# (arrival - device time) is the offset plus the shortest one-way delay (a few ms over USB).
for serial in sys.argv[1:]:
    p = subprocess.Popen(["adb", "-s", serial, "shell", "for i in $(seq 40); do date +%s.%N; sleep 0.1; done"], stdout=subprocess.PIPE, text=True, bufsize=1)
    d = []
    for line in p.stdout:
        t = time.time() * 1000
        try: d.append(t - float(line) * 1000)
        except ValueError: pass
    d.sort()
    print(f"{serial} offset {-d[0]:+.1f} ms (device minus Mac; spread of best 5: {d[4]-d[0]:.1f} ms)")
