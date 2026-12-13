# Decizia pe fiecare platformă, din candidații GPS + sprijinul independent (punctul GTFS al operatorului, nodul OSM cu același nume).
import os
import json, math, sys, re, unicodedata
from collections import Counter, defaultdict
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from geo import Line, xy, lonlat, dist
DATA = os.environ.get('STOPS_DATA', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'data')) + '/'
D = DATA
S = json.load(open(D + 'static.json'))[0]['j']
plats = {p['platform_id']: p for p in S['platforms']}
stops = {s['stop_id']: s for s in S['stops']}
shapes = {s['shape_id']: Line(s['display_coords'] or s['coords']) for s in json.load(open(D + 'shapes.json'))}
obs = json.load(open(D + 'obs.json'))

def norm(n):
    n = unicodedata.normalize('NFKD', (n or '').lower())
    n = ''.join(ch for ch in n if not unicodedata.combining(ch))
    n = re.sub(r'\bnr\.?\s*', '', n)
    n = re.sub(r'[^a-z0-9 ]+', ' ', n)
    n = re.sub(r'\s+', ' ', n).strip()
    n = re.sub(r'^(.+?) [12]$', r'\1', n)          # sufixul de sens („Corina 2” → „corina”), nu „Generală 11”
    return n
def same_name(a, b):
    a, b = norm(a), norm(b)
    if not a or not b: return False
    if a == b or a in b or b in a: return True
    ta, tb = set(a.split()), set(b.split())
    return len(ta & tb) / len(ta | tb) >= 0.5
def angdiff(a, b):
    d = abs(a - b) % 360; return min(d, 360 - d)

osm_pts = [(xy(o['lon'], o['lat']), o) for o in S['osm']]
res = {}
for pid, p in plats.items():
    o = obs.get(pid)
    st = stops[p['stop_id']]
    r = {'pid': pid, 'stop_id': p['stop_id'], 'name': st['name'], 'source': p['confidence'], 'routes': p['route_ids'],
         'lat': p['lat'], 'lon': p['lon'], 'bearing': p['travel_bearing'], 'passages': o['passages'] if o else 0}
    res[pid] = r
    if not o or not o['all'] or not o['ref']:
        r['cls'] = 'putine_date'; continue
    if o['terminal']:
        r['cls'] = 'capat'; continue
    sid, seq, a_p, off_p, a_g = o['ref']
    road = shapes[sid]
    gd = (a_g - a_p) if a_g is not None else None
    r['gtfs_d'] = round(gd, 1) if gd is not None else None
    r['cover0'] = o['all']['cover0']
    cands = []
    for c in o['all']['cands']:
        c = dict(c)
        q = road.point_at(a_p + c['along'], off_p)
        c['pt'] = [round(v, 6) for v in lonlat(*q)]
        c['near_marker'] = abs(c['along']) <= 20
        c['gtfs'] = gd is not None and abs(gd - c['along']) <= 20
        c['osm'] = None
        for oq, oo in osm_pts:
            if dist(oq, q) > 60 or not same_name(st['name'], oo['name']): continue
            pr = road.project(oq, a_p + c['along'] - 25, a_p + c['along'] + 25)
            if pr and pr[2] <= 30 and pr[1] > -4 and abs(pr[0] - (a_p + c['along'])) <= 20:
                c['osm'] = {'ref': oo['osm_ref'], 'name': oo['name'], 'lat': oo['lat'], 'lon': oo['lon']}
                break
        c['queue_like'] = c['queue'] >= 0.4
        cands.append(c)
    r['cands'] = cands
    # La marcaj, „coada” e de obicei șirul de autobuze din stațiile aglomerate → contează doar acoperirea.
    # Departe de marcaj, un vârf întins pe zeci de metri e coada de la semafor → nu mutăm stația acolo.
    keep = [c for c in cands if c['near_marker'] and c['cover'] >= 0.08]
    good = [c for c in cands if not c['queue_like'] and c['cover'] >= 0.08]
    sup = [c for c in good if (c['gtfs'] or c['osm']) and not c['near_marker']]
    if keep:
        r['cls'] = 'ok'; r['chosen'] = max(keep, key=lambda c: c['cover'])
    elif sup:
        r['cls'] = 'muta_sigur'; r['chosen'] = max(sup, key=lambda c: c['cover'])
    else:
        gps = [c for c in good if c['cover'] >= 0.12 and (o['pass_A'] < 10 or c['cover_A'] >= 0.05) and (o['pass_B'] < 10 or c['cover_B'] >= 0.05)]
        if gps:
            # Marcaj din OSM (stâlp cartografiat de oameni) contrazis doar de GPS → îl lăsăm, dar îl arătăm lui David.
            r['cls'] = 'verifica' if p['confidence'] == 'ridicata' else 'muta_gps'
            r['chosen'] = max(gps, key=lambda c: c['cover'])
        elif cands:
            r['cls'] = 'neclar'
        else:
            r['cls'] = 'putine_date'
    ch = r.get('chosen')
    if ch and r['cls'] != 'ok':
        # poziția nouă: nodul OSM (stâlpul cartografiat) dacă îl avem; altfel locul unde opresc autobuzele,
        # la bordura din dreapta (8 m de axa drumului, aceeași regulă ca la pozițiile estimate de azi)
        r['new'] = [ch['osm']['lon'], ch['osm']['lat']] if ch['osm'] else [round(v, 6) for v in lonlat(*road.point_at(a_p + ch['along'], 8.0))]
        r['road'] = {'shape': sid, 'a_p': round(a_p, 1)}
        r['move_m'] = round(dist(xy(*r['new']), xy(p['lon'], p['lat'])), 1)
        r['why'] = 'osm' if ch['osm'] else 'gtfs' if ch['gtfs'] else 'gps'

# Dubluri: două platforme pe același sens la ≤ 25 m (azi pe hartă) sau ajunse la ≤ 20 m după mutare
def final_pos(r):
    return xy(*r['new']) if r.get('new') else xy(r['lon'], r['lat'])
dups = []
ids = list(res)
for i in range(len(ids)):
    for j in range(i + 1, len(ids)):
        a, b = res[ids[i]], res[ids[j]]
        if a['bearing'] is None or b['bearing'] is None or angdiff(a['bearing'], b['bearing']) > 45: continue
        d_now = dist(xy(a['lon'], a['lat']), xy(b['lon'], b['lat']))
        d_new = dist(final_pos(a), final_pos(b))
        if (d_now <= 25 or d_new <= 20) and a['cls'] != 'verifica' and b['cls'] != 'verifica':
            dups.append({'a': a['pid'], 'b': b['pid'], 'a_name': a['name'], 'b_name': b['name'], 'd_now': round(d_now, 1), 'd_new': round(d_new, 1),
                         'same_stop': a['stop_id'] == b['stop_id']})
json.dump({'platforms': res, 'dups': dups}, open(D + 'decisions.json', 'w'), ensure_ascii=False)
print(Counter(r['cls'] for r in res.values()))
for cls in ('muta_sigur', 'muta_gps', 'verifica'):
    print('\n==', cls)
    for r in sorted((r for r in res.values() if r['cls'] == cls), key=lambda r: -(r.get('move_m') or 0)):
        ch = r.get('chosen') or {}
        print(f"{r['name'][:30]:30s} {r['source'][:4]} mută {r.get('move_m')} m ({r.get('why')}) Δ{ch.get('along')} cov{ch.get('cover')} cov0{r.get('cover0')} gtfsΔ{r.get('gtfs_d')} cands={[(c['along'], c['cover'], c['queue']) for c in r.get('cands', [])]}")
print('\n== dubluri', len(dups))
for d in dups: print(d)
