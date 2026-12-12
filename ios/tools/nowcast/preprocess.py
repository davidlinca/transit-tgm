import sys; DATA = sys.argv[1] if len(sys.argv) > 1 else "data"
# Proiectează pozițiile GPS din 11 dec pe traseul cursei (aceeași regulă ca în aplicație: plan local, ±400 m în jurul
# poziției anterioare, toleranță 60 m). Ieșire: segmente (vehicul, cursă) cu (t_gps, t_sosire, along, dist).
import json, math, numpy as np, collections
shapes = {s['shape_id']: s for s in json.load(open(DATA + '/shapes.json'))}
geo = {}
for sid, s in shapes.items():
    c = np.array([p[:2] for p in s['c']], float)
    lat0 = c[len(c)//2, 1]
    ky = 111320.0; kx = 111320.0 * math.cos(math.radians(lat0))
    x = c[:, 0] * kx; y = c[:, 1] * ky
    keep = [0]
    for i in range(1, len(x)):
        if math.hypot(x[i]-x[keep[-1]], y[i]-y[keep[-1]]) >= 0.3: keep.append(i)
    x = x[keep]; y = y[keep]
    cum = np.concatenate([[0], np.cumsum(np.hypot(np.diff(x), np.diff(y)))])
    geo[sid] = (x, y, cum, kx, ky)

def proj_matrix(sid, lat, lon):
    x, y, cum, kx, ky = geo[sid]
    px = (lon * kx)[:, None]; py = (lat * ky)[:, None]
    ax, ay, bx, by = x[:-1][None], y[:-1][None], x[1:][None], y[1:][None]
    dx, dy = bx - ax, by - ay; l2 = dx*dx + dy*dy
    u = np.clip(((px-ax)*dx + (py-ay)*dy) / np.where(l2 > 0, l2, 1), 0, 1)
    d = np.hypot(ax + u*dx - px, ay + u*dy - py)
    al = cum[:-1][None] + u * (cum[1:] - cum[:-1])[None]
    return d, al

# stațiile pe traseul afișat
stops = collections.defaultdict(list)
for r in json.load(open(DATA + '/shape_stops.json')):
    if r['shape_id'] not in geo or r['lat'] is None: continue
    d, al = proj_matrix(r['shape_id'], np.array([r['lat']]), np.array([r['lon']]))
    i = int(np.argmin(d[0]))
    stops[r['shape_id']].append((r['stop_sequence'], float(al[0, i]), float(d[0, i]), r['along_m']))
for sid in stops: stops[sid].sort()

pos = collections.defaultdict(dict)
for k in ('pos1', 'pos2', 'pos3', 'pos4'):
    for r in json.load(open(DATA + f'/{k}.json')):
        for t, c, la, lo in zip(r['t'], r['c'], r['la'], r['lo']):
            pos[r['vehicle_id']][float(t)] = (float(c), float(la), float(lo))
trips = collections.defaultdict(list)
for r in json.load(open(DATA + '/trips.json')):
    if r['shape_id'] in geo and r['n'] >= 3: trips[r['vehicle_id']].append(r)

segs = []; stats = collections.Counter()
for vid, P in pos.items():
    ts = np.array(sorted(P)); arr = np.array([P[t] for t in ts])
    for tr in sorted(trips.get(vid, []), key=lambda r: r['t0']):
        m = (ts >= tr['t0'] - 90) & (ts <= tr['t1'] + 30)
        if m.sum() < 10: continue
        t = ts[m]; c = arr[m, 0]; la = arr[m, 1]; lo = arr[m, 2]
        d, al = proj_matrix(tr['shape_id'], la, lo)
        x, y, cum, kx, ky = geo[tr['shape_id']]
        near = None; out = []
        for i in range(len(t)):
            row = d[i]
            if near is not None:
                valid = (cum[1:] >= near - 400) & (cum[:-1] <= near + 400)
                j = int(np.argmin(np.where(valid, row, np.inf)))
                if not valid[j]: j = int(np.argmin(row))
            else:
                j = int(np.argmin(row))
            if row[j] <= 60:
                a = float(al[i, j]); near = a; out.append((t[i], c[i], a, float(row[j]))); stats['on'] += 1
            else:
                out.append((t[i], c[i], None, float(row[j]))); stats['off'] += 1
        segs.append({'v': vid, 'trip': tr['trip_id'], 'shape': tr['shape_id'], 'len': float(cum[-1]), 'pts': out})
print(stats, len(segs))
with open(DATA + '/segs.txt', 'w') as f:
    for s in segs:
        f.write(f"SEG {s['v']} {s['trip']} {s['shape']} {s['len']:.1f} {len(s['pts'])}\n")
        for t, c, a, dd in s['pts']:
            f.write(f"{t:.1f} {c:.1f} {a if a is not None else -1:.1f} {dd:.1f}\n")
with open(DATA + '/stops.txt', 'w') as f:
    for sid, L in stops.items():
        f.write(f"STOPS {sid} {len(L)}\n")
        for seq, a, dd, ag in L: f.write(f"{seq} {a:.1f} {dd:.1f} {ag if ag is not None else -1:.1f}\n")
lat = np.array([q[1] - q[0] for s in segs for q in s["pts"]])
print('latență colectare p50/p80/p95', np.percentile(lat, [50, 80, 95]).round(2))
iv = np.concatenate([np.diff([q[0] for q in s['pts']]) for s in segs])
print('interval GPS p50/p80/p90/p99', np.percentile(iv, [50, 80, 90, 99]).round(1))
off = [abs(a - ag) for L in stops.values() for (_, a, dd, ag) in L if ag is not None and ag >= 0]
print('stații: dist laterală p50/p95', np.percentile([dd for L in stops.values() for (_, a, dd, ag) in L], [50, 95]).round(1))
