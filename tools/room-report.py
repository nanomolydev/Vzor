#!/usr/bin/env python3
"""Reads the two logs of tools/room-test.sh and says how far apart the copies were.

For each guest sample: the host's place at that moment (its sample moved on by the wall time
between them when playing), mapped to the guest's player by the guest's fit when the players
differ, minus where the guest was. Prints a line every 10 s plus the steps and align events."""
import json, os, re, sys

D = '/Users/' + __import__('pwd').getpwuid(os.getuid()).pw_name + '/Library/Containers/com.nanomolydev.vzor/Data/Library/Application Support/com.nanomolydev.vzor'

def load(role):
    out = []
    try:
        for line in open(f'{D}/events-{role}.jsonl'):
            try: out.append(json.loads(line))
            except Exception: pass
    except FileNotFoundError: pass
    return out

H, G = load('host'), load('guest')
hp = [e for e in H if e.get('c') == 'autotest' and e.get('m') == 'pos']
gp = [e for e in G if e.get('c') == 'autotest' and e.get('m') == 'pos']

def fmap(fit, at):
    m = re.match(r'x (-?[\d.]+) -> (-?[\d.]+) x([\d.]+)', fit or '')
    if not m: return None
    x, y, s = map(float, m.groups())
    return y + (at - x) * s

events = []
for role, L in (('H', H), ('G', G)):
    for e in L:
        c, m = e.get('c'), e.get('m')
        if (c == 'autotest' and m != 'pos') or c == 'align' and m in ('result', 'fit-got', 'accepted', 'unsure', 'refused', 'fp-refuse', 'stale-episode', 'failed') \
           or (c == 'player' and m in ('open', 'playing', 'fallback')):
            events.append((e['t'][11:19], role, f'{c} {m}', {k: str(v)[:80] for k, v in e.items() if k not in ('t', 'c', 'm', 'url', 'a', 'b', 'lines')}))

rows, last, fits = [], -99, {}
start = None
for g in gp:
    w = int(g['wall'])
    if not g.get('started') or g.get('pos') is None: continue
    h = min(hp, key=lambda e: abs(int(e['wall']) - w), default=None)
    if h is None or abs(int(h['wall']) - w) > 3000: continue
    hpos = float(h['pos']) + ((w - int(h['wall'])) / 1000 if h.get('playing') else 0)
    same = h.get('prov') == g.get('prov')
    if g.get('fit') and g.get('ep') == h.get('ep'): fits[g.get('ep')] = g['fit']
    want = hpos if same else fmap(fits.get(g.get('ep')), hpos)
    gap = None if want is None or h.get('ep') != g.get('ep') else float(g['pos']) - want
    start = start or w
    rows.append((w, gap))
    if (w - start) / 1000 - last >= 10:
        last = (w - start) / 1000
        print(f"{g and __import__('time').strftime('%H:%M:%S', __import__('time').gmtime(w/1000))} host {h.get('prov')} {h.get('ep')} {hpos:7.1f} | guest {g.get('prov')} {g.get('ep')} {float(g['pos']):7.1f} fit {g.get('fit') or '-':24} gap {'-' if gap is None else f'{gap:+.1f}'}")
print('\nevents:')
for e in sorted(events, key=lambda e: e[:3]): print(*e[:3], e[3])
ok = [abs(x) for _, x in rows if x is not None]
print(f"\nsamples {len(rows)}, with a gap {len(ok)}, within 1 s {sum(a <= 1 for a in ok)}, within 3 s {sum(a <= 3 for a in ok)}, worst {max(ok) if ok else '-'}")
