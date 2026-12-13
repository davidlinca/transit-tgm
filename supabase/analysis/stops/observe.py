# Unde opresc autobuzele de fapt, pe fiecare platformă (stop_platforms), din GPS.
import os
# Intrare: data/static.json, data/shapes.json, data/ep{A,B}.json (staționări), data/pas{A,B}.json (treceri prin stații).
# Ieșire: data/obs.json – pe platformă: abaterea punctului real de oprire față de marcaj (de-a lungul străzii), acoperire,
#         a doua „cocoașă” (de regulă un semafor), aceeași măsurătoare separat pe zile lucrătoare (A) și weekend (B).
import json, math, sys
from collections import defaultdict
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from geo import Line, xy, lonlat, dist
DATA = os.environ.get('STOPS_DATA', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'data')) + '/'

D = DATA
S = json.load(open(D + 'static.json'))[0]['j']
plats = {p['platform_id']: p for p in S['platforms']}
trips = {t['trip_id']: t for t in S['trips']}
ss = {(r['shape_id'], r['stop_sequence']): r for r in S['shape_stops']}
last_seq = defaultdict(int)
for r in S['shape_stops']:
    last_seq[r['shape_id']] = max(last_seq[r['shape_id']], r['stop_sequence'])
shapes = {}
for s in json.load(open(D + 'shapes.json')):
    op = Line(s['coords'])
    road = Line(s['display_coords']) if s['display_coords'] else op
    shapes[s['shape_id']] = (op, road)

WIN_T, WIN_A, MAX_OFF, MAX_JUMP = 150, 150, 25, 20.0   # s, m, m, m/s

# Platforma pe traseul desenat (pe drum): proiecție în jurul fracțiunii din traseul operatorului
pa_cache = {}
def plat_along(shape_id, seq, pid):
    k = (shape_id, seq, pid)
    if k in pa_cache: return pa_cache[k]
    op, road = shapes[shape_id]
    r = ss.get((shape_id, seq))
    p = plats.get(pid)
    if r is None or p is None:
        pa_cache[k] = None; return None
    guess = r['along_m'] / max(1.0, op.length) * road.length
    pr = road.project(xy(p['lon'], p['lat']), guess - 300, guess + 300)
    pa_cache[k] = pr if pr and pr[2] < 60 else None
    return pa_cache[k]

# Teritoriul fiecărei opriri pe traseu: între mijloacele distanțelor până la oprirea anterioară / următoare
# (altfel staționarea de la stația vecină, la 50–150 m, e luată drept „punctul real” al stației).
seqs = defaultdict(list)
for r in S['shape_stops']:
    seqs[r['shape_id']].append(r)
bounds = {}
for sid, rows in seqs.items():
    if sid not in shapes: continue
    rows.sort(key=lambda r: r['stop_sequence'])
    al = [plat_along(sid, r['stop_sequence'], r['platform_id']) for r in rows]
    for i, r in enumerate(rows):
        if al[i] is None: continue
        a = al[i][0]
        prv = next((al[j][0] for j in range(i - 1, -1, -1) if al[j] is not None), None)
        nxt = next((al[j][0] for j in range(i + 1, len(rows)) if al[j] is not None), None)
        lo = max(-WIN_A, (prv - a) / 2) if prv is not None and prv < a else -WIN_A
        hi = min(WIN_A, (nxt - a) / 2) if nxt is not None and nxt > a else WIN_A
        bounds[(sid, r['stop_sequence'])] = (lo, hi)

def load(half):
    ep = {}
    for v in json.load(open(D + f'ep{half}.json')):
        rows = list(zip(map(int, v['t0']), map(int, v['dur']), map(int, v['n']), map(float, v['la']), map(float, v['lo']), map(float, v['jm']), map(float, v['js'])))
        ep[v['vehicle_id']] = rows
    pas = json.load(open(D + f'pas{half}.json'))
    return ep, pas

stops_by_id = {x['stop_id']: x for x in S['stops']}
geo_ref = {}                      # pid → (shape_id, seq, along marcaj, offset marcaj, along punct GTFS)
shape_use = defaultdict(lambda: defaultdict(int))
obs = defaultdict(list)          # pid → [(half, d_along, off_ep, off_plat, dur, vehicle, route, terminal, passage_key)]
npass = defaultdict(lambda: {'A': 0, 'B': 0})
npass_route = defaultdict(lambda: defaultdict(int))
freeze_dropped = 0
for half in 'AB':
    ep, pas = load(half)
    for v in pas:
        rows = ep.get(v['vehicle_id'], [])
        t0s = [r[0] for r in rows]
        import bisect
        for t, pid, trip, seq, k in zip(map(int, v['t']), v['pl'], v['tr'], map(int, v['sq']), v['k']):
            tr = trips.get(trip)
            if not tr or tr['shape_id'] not in shapes or pid not in plats: continue
            sid = tr['shape_id']
            pa = plat_along(sid, seq, pid)
            if pa is None: continue
            npass[pid][half] += 1
            shape_use[pid][(sid, seq)] += 1
            npass_route[pid][tr['route_id']] += 1
            road = shapes[sid][1]
            terminal = seq == 1 or seq == last_seq[sid]
            i = bisect.bisect_left(t0s, t - WIN_T - 600)
            while i < len(rows) and rows[i][0] <= t + WIN_T:
                t0, dur, n, la, lo, jm, js = rows[i]; i += 1
                if t0 + dur < t - WIN_T: continue
                if js and js > 0 and jm / js > MAX_JUMP:
                    freeze_dropped += 1; continue
                pr = road.project(xy(lo, la), pa[0] - WIN_A - 50, pa[0] + WIN_A + 50)
                if not pr or pr[2] > MAX_OFF: continue
                da = pr[0] - pa[0]
                lo, hi = bounds.get((sid, seq), (-WIN_A, WIN_A))
                if da < lo or da > hi: continue
                obs[pid].append((half, round(da, 1), round(pr[1], 1), round(pa[1], 1), dur, v['vehicle_id'], tr['route_id'], terminal, f"{half}{v['vehicle_id']}{t}"))

for pid, uses in shape_use.items():
    (sid, seq), _ = max(uses.items(), key=lambda kv: kv[1])
    pa = plat_along(sid, seq, pid)
    op, road = shapes[sid]
    st = stops_by_id.get(plats[pid]['stop_id'])
    g = road.project(xy(st['lon'], st['lat']), pa[0] - 250, pa[0] + 250) if st else None
    geo_ref[pid] = (sid, seq, pa[0], pa[1], g[0] if g and g[2] < 60 else None)

def kde_modes(vals, sigma=6.0, lo=-WIN_A, hi=WIN_A):
    grid = list(range(lo, hi + 1))
    dens = [sum(math.exp(-0.5 * ((g - x) / sigma) ** 2) for x in vals) for g in grid]
    peaks = [(dens[i], grid[i]) for i in range(1, len(grid) - 1) if dens[i] >= dens[i - 1] and dens[i] > dens[i + 1]]
    peaks.sort(reverse=True)
    return peaks

def wmedian(xs):
    xs = sorted(xs); n = len(xs)
    return xs[n // 2] if n % 2 else 0.5 * (xs[n // 2 - 1] + xs[n // 2])

def summarize(rows, total_pass):
    """Vârfurile densității staționărilor de-a lungul străzii (candidații pentru punctul real de oprire)."""
    if len(rows) < 5: return None
    vals = [r[1] for r in rows]
    peaks = kde_modes(vals)
    if not peaks: return None
    top = peaks[0][0]
    cands = []
    for d, g in peaks:
        if d < 0.2 * top: break
        if any(abs(g - c['along']) < 15 for c in cands): continue
        near = [r for r in rows if abs(r[1] - g) <= 12]
        if len(near) < 3: continue
        ring = [r for r in rows if 12 < abs(r[1] - g) <= 40]
        cands.append({
            'along': round(wmedian([r[1] for r in near]), 1),
            'off_bus': round(wmedian([r[2] for r in near]), 1),
            'n': len(near),
            'cover': round(len({r[8] for r in near}) / max(1, total_pass), 3),
            'cover_A': round(len({r[8] for r in near if r[0] == 'A'}) / max(1, npass_cur['A']), 3),
            'cover_B': round(len({r[8] for r in near if r[0] == 'B'}) / max(1, npass_cur['B']), 3),
            'mad': round(wmedian([abs(r[1] - g) for r in near]), 1),
            'queue': round(len(ring) / max(1, len(near)), 2),   # mult în jur, puțin în vârf → coadă la semafor
            'dens': round(d / top, 2),
        })
    cover0 = len({r[8] for r in rows if abs(r[1]) <= 12}) / max(1, total_pass)
    return {'cands': cands, 'cover0': round(cover0, 3)}

out = {}
for pid, p in plats.items():
    rows = obs.get(pid, [])
    tot = npass[pid]['A'] + npass[pid]['B']
    npass_cur = npass[pid]
    allv = summarize(rows, tot)
    A = B = None
    term = sum(1 for r in rows if r[7]) > 0.5 * max(1, len(rows))
    out[pid] = {'passages': tot, 'pass_A': npass[pid]['A'], 'pass_B': npass[pid]['B'], 'episodes': len(rows), 'terminal': term,
                'all': allv, 'A': A, 'B': B, 'off_plat': (rows[0][3] if rows else None),
                'routes': sorted({r[6] for r in rows}),
                'ref': geo_ref.get(pid)}
json.dump(out, open(D + 'obs.json', 'w'), ensure_ascii=False)
# Rândurile brute (pentru harta de verificare): punctele de oprire ale fiecărei platforme
json.dump({pid: [[r[1], r[2], r[0], r[6], r[8]] for r in rows] for pid, rows in obs.items()}, open(D + 'obs_rows.json', 'w'))
json.dump({pid: dict(v) for pid, v in npass_route.items()}, open(D + 'npass_route.json', 'w'))
print('platforme', len(plats), 'cu observații', sum(1 for o in out.values() if o['all']), 'staționări înghețate eliminate', freeze_dropped)
