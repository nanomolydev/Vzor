#!/usr/bin/env python3
"""How far apart the two self-check windows (tools/room-test.sh) show the film, from the picture.

Screenshots of both windows at once for SECS seconds (one every ~0.09 s); the brightness of each
video (a 4x4 grid) is followed and its changes (cuts, movement) are matched to the other's. Prints the lag:
positive means the guest (lower window) shows a scene that much later than the host.
The positions the apps report can agree while the screens differ (a measure by two dubs' sound
was 1.5 s off, 9.12): this is what a person sees.
Usage: tools/picture-gap.py [SECS]"""
import bisect, os, subprocess, sys, tempfile, time

secs = float(sys.argv[1]) if len(sys.argv) > 1 else 25
here = os.path.dirname(os.path.abspath(__file__))
tool = os.path.join(tempfile.gettempdir(), 'vzor-picture-lum')
src = os.path.join(here, 'picture-lum.swift')
if not os.path.exists(tool) or os.path.getmtime(tool) < os.path.getmtime(src):
    subprocess.run(['swiftc', '-O', src, '-o', tool], check=True)
d = tempfile.mkdtemp(prefix='vzor-gap-')
t0 = time.time(); shots = []
while time.time() - t0 < secs:
    f = os.path.join(d, 'f%05d.png' % len(shots))
    t = time.time() - t0
    subprocess.run(['screencapture', '-x', '-R', '1150,25,300,380', f])
    shots.append((f, t))
out = subprocess.run([tool] + [f for f, _ in shots], capture_output=True, text=True).stdout.split('\n')
cells = {l.split()[0]: [float(x) for x in l.split()[1:]] for l in out if len(l.split()) == 33}
rows = [(t, cells[f]) for f, t in shots if f in cells]
T = [r[0] for r in rows]


def at(t):
    j = bisect.bisect_left(T, t)
    if j <= 0: return rows[0][1]
    if j >= len(T): return rows[-1][1]
    w = (t - T[j - 1]) / (T[j] - T[j - 1])
    return [x * (1 - w) + y * w for x, y in zip(rows[j - 1][1], rows[j][1])]


# Every 0.05 s, the change of each of the 16 cells of each window, scaled to its own spread (the
# two players' pictures differ in brightness and contrast): cuts and movement, not the look.
g = [at(i * 0.05) for i in range(int(T[-1] / 0.05))]
def changes(k0):
    d = [[g[i + 1][k] - g[i][k] for k in range(k0, k0 + 16)] for i in range(len(g) - 1)]
    for k in range(16):
        sd = (sum(r[k] ** 2 for r in d) / len(d)) ** 0.5 or 1
        for r in d: r[k] /= sd
    return [sum(r) / 4 for r in d], d
sa, da = changes(0)
sb, db = changes(16)
res = []
for lag in range(-160, 161):
    s = n = 0.0
    for i in range(len(da)):
        j = i + lag
        if 0 <= j < len(db):
            ra, rb = da[i], db[j]
            s += sum(x * y for x, y in zip(ra, rb)); n += 1
    if n > len(da) / 2: res.append((s / n / 16, lag * 0.05))
res.sort(reverse=True)
best = res[0]; nxt = next(r for r in res if abs(r[1] - best[1]) > 0.3)
sure = 'sure' if best[0] > 0.15 and best[0] > nxt[0] * 1.6 else 'NOT SURE'
print('guest later by %.2f s, %s (match %.2f, next %.2f at %.2f s; %d shots)' % (best[1], sure, best[0], nxt[0], nxt[1], len(rows)))
for f, _ in shots: os.remove(f)
os.rmdir(d)
