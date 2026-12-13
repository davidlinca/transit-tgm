# Datele pentru pagina de verificare: rețeaua de trasee (schematic), platformele, propunerile cu dovezile GPS.
import json, math, sys, random
from collections import Counter
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from geo import Line, xy, lonlat, dist
DATA = os.environ.get('STOPS_DATA', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'data')) + '/'
D = DATA
S = json.load(open(D + 'static.json'))[0]['j']
routes = {r['route_id']: r['short_name'] for r in S['routes']}
stops = {s['stop_id']: s for s in S['stops']}
plats = {p['platform_id']: p for p in S['platforms']}
shp = {s['shape_id']: s for s in json.load(open(D + 'shapes.json'))}
lines = {sid: Line(s['display_coords'] or s['coords']) for sid, s in shp.items()}
dec = json.load(open(D + 'decisions.json'))
P, dups = dec['platforms'], dec['dups']
obs = json.load(open(D + 'obs.json'))
rows = json.load(open(D + 'obs_rows.json'))
site = json.load(open(D + 'site_compare.json'))
random.seed(7)

def rdp(pts, eps):
    if len(pts) < 3: return pts
    a, b = pts[0], pts[-1]
    dx, dy = b[0] - a[0], b[1] - a[1]; L = math.hypot(dx, dy) or 1e-9
    i, dm = 0, -1
    for k in range(1, len(pts) - 1):
        d = abs(dy * (pts[k][0] - a[0]) - dx * (pts[k][1] - a[1])) / L
        if d > dm: i, dm = k, d
    if dm <= eps: return [a, b]
    return rdp(pts[:i + 1], eps)[:-1] + rdp(pts[i:], eps)
R = lambda v: int(round(v))
net = []
seen = set()
for sid, L in lines.items():
    pts = rdp(L.p, 3.0)
    flat = []
    for q in pts: flat += [R(q[0]), R(q[1])]
    key = tuple(flat)
    if key in seen: continue
    seen.add(key); net.append(flat)

def names_of(pid):
    return stops[plats[pid]['stop_id']]['name']
def lines_of(pid):
    return sorted({routes.get(r, r) for r in plats[pid]['route_ids']}, key=lambda x: (len(x), x))
def evidence(pid, limit=320):
    o = obs.get(pid)
    if not o or not o.get('ref'): return []
    sid, seq, a_p, off_p, a_g = o['ref']
    L = lines[sid]
    pts = [L.point_at(a_p + r[0], r[1]) for r in rows.get(pid, [])]
    random.shuffle(pts)
    out = []
    for q in pts[:limit]: out += [R(q[0]), R(q[1])]
    return out
def direction(pid):
    b = plats[pid]['travel_bearing'] or 0
    names = ['nord', 'nord-est', 'est', 'sud-est', 'sud', 'sud-vest', 'vest', 'nord-vest']
    return names[int(((b + 22.5) % 360) // 45)]
def ll(v): return [round(v[0], 6), round(v[1], 6)]

items = []
def add_item(kind, pid, extra=None):
    r = P[pid]; p = plats[pid]
    cur = xy(p['lon'], p['lat'])
    it = {'kind': kind, 'pid': pid, 'name': r['name'], 'lines': lines_of(pid), 'dir': direction(pid), 'bearing': p['travel_bearing'] or 0,
          'source': {'ridicata': 'stâlp din OpenStreetMap', 'medie': 'potrivire OpenStreetMap nesigură', 'estimata': 'estimată (punctul operatorului mutat la bordură)'}.get(p['confidence'], p['confidence']),
          'cur': [R(cur[0]), R(cur[1])], 'cur_ll': ll([p['lon'], p['lat']]), 'pts': evidence(pid), 'passages': r.get('passages', 0)}
    st = stops[p['stop_id']]; g = xy(st['lon'], st['lat']); it['gtfs'] = [R(g[0]), R(g[1])]
    ch = r.get('chosen')
    if r.get('new'):
        n = xy(*r['new']); it['new'] = [R(n[0]), R(n[1])]; it['new_ll'] = ll(r['new']); it['move'] = r['move_m']
        it['along'] = ch['along']; it['cover'] = ch['cover']; it['cover0'] = r.get('cover0'); it['why'] = r.get('why')
        if ch.get('osm'):
            q = xy(ch['osm']['lon'], ch['osm']['lat']); it['osm'] = [R(q[0]), R(q[1])]; it['osm_name'] = ch['osm']['name']
    if extra: it.update(extra)
    items.append(it)

order = {'muta_sigur': 0, 'muta_gps': 1, 'verifica': 2}
rank = {'ridicata': 3, 'medie': 2, 'estimata': 1}
def keep_drop(d):
    a, b = d['a'], d['b']
    return (a, b) if rank.get(plats[a]['confidence'], 0) >= rank.get(plats[b]['confidence'], 0) else (b, a)
dropped = {keep_drop(d)[1] for d in dups}
for pid in sorted((pid for pid, r in P.items() if r['cls'] in order and pid not in dropped), key=lambda pid: (order[P[pid]['cls']], -P[pid]['move_m'])):
    add_item(P[pid]['cls'], pid)
# dubluri: o intrare pe pereche; păstrăm marcajul cu sursa mai bună (sau poziția GPS, dacă una dintre ele se mută)
for d in dups:
    keep, drop = keep_drop(d)
    kp = P[keep].get('new') or [plats[keep]['lon'], plats[keep]['lat']]
    q = xy(*kp); other = xy(plats[drop]['lon'], plats[drop]['lat'])
    names = [names_of(keep), names_of(drop)]
    add_item('dublura', drop, {'keep': keep, 'keep_name': names[0], 'drop_name': names[1], 'new': [R(q[0]), R(q[1])], 'new_ll': ll(kp),
                                'move': round(dist(q, other), 1), 'lines_keep': lines_of(keep), 'pts': evidence(drop) + evidence(keep, 200),
                                'd_now': d['d_now']})
for i, it in enumerate(items, 1): it['n'] = i

# toate platformele, pentru vederea de ansamblu
cls_of = {pid: r['cls'] for pid, r in P.items()}
for it in items:
    if it['kind'] == 'dublura': cls_of[it['pid']] = 'dublura'
allp = []
for pid, p in plats.items():
    q = xy(p['lon'], p['lat']); allp.append([R(q[0]), R(q[1]), cls_of[pid], names_of(pid)])

# validare: aceleași calcule, separat pe zile lucrătoare / weekend
import statistics as st
# rezumatul comparației cu site-ul
site_rows = [{'line': r['line'], 'only_site': r['doar_pe_site'], 'only_gtfs': r['doar_in_gtfs'], 'renamed': r['scriere_diferita']} for r in site]
cnt = Counter(cls_of.values())
summary = {'platforms': len(plats), 'ok': cnt['ok'], 'sure': cnt['muta_sigur'], 'gps': cnt['muta_gps'], 'verify': cnt['verifica'], 'dups': len(dups),
           'term': cnt['capat'], 'few': cnt['putine_date'] + cnt['fara_date'], 'unclear': cnt['neclar'],
           'episodes': 79583, 'passages': 77523, 'days': '10–13 dec'}
json.dump({'summary': summary, 'net': net, 'plats': allp, 'items': items, 'site': site_rows}, open(DATA + 'review.json', 'w'), ensure_ascii=False, separators=(',', ':'))
import os
print(summary, 'items', len(items), 'net', len(net), 'kb', os.path.getsize(DATA + 'review.json') // 1024)
