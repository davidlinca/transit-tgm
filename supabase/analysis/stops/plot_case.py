# Diagnoză vizuală (doar pentru mine): traseele, marcajele, punctele GTFS, nodurile OSM și staționările din jurul unei platforme.
import os
import json, math, sys, bisect
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from geo import Line, xy, lonlat, dist
import matplotlib; matplotlib.use('Agg')
import matplotlib.pyplot as plt
DATA = os.environ.get('STOPS_DATA', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'data')) + '/'
D = DATA
S = json.load(open(D + 'static.json'))[0]['j']
plats = {p['platform_id']: p for p in S['platforms']}
stops = {s['stop_id']: s for s in S['stops']}
trips = {t['trip_id']: t for t in S['trips']}
shp = {s['shape_id']: s for s in json.load(open(D + 'shapes.json'))}
cls = json.load(open(D + 'classes.json'))
# staționările, cu linia (din trecerea cea mai apropiată)
eps = []
for half in 'AB':
    E = {v['vehicle_id']: v for v in json.load(open(D + f'ep{half}.json'))}
    P = {v['vehicle_id']: v for v in json.load(open(D + f'pas{half}.json'))}
    for vid, v in E.items():
        pt = [int(x) for x in P[vid]['t']] if vid in P else []
        for t0, la, lo, du in zip(map(int, v['t0']), map(float, v['la']), map(float, v['lo']), map(int, v['dur'])):
            route = None
            if pt:
                i = bisect.bisect_left(pt, t0)
                js = [j for j in (i - 1, i) if 0 <= j < len(pt)]
                j = min(js, key=lambda j: abs(pt[j] - t0))
                if abs(pt[j] - t0) < 300:
                    tr = trips.get(P[vid]['tr'][j]); route = tr['route_id'] if tr else None
                    shape_id = tr['shape_id'] if tr else None
            eps.append((xy(lo, la), route, du, shape_id if pt and abs(pt[j] - t0) < 300 else None))

LINES = {sid: Line(s['display_coords'] or s['coords']) for sid, s in shp.items()}
def ep_bearing(e):
    if not e[3] or e[3] not in LINES: return None
    L = LINES[e[3]]; pr = L.project(e[0])
    return L.bearing_at(pr[0]) if pr and pr[2] < 25 else None
def angdiff(a, b):
    d = abs(a - b) % 360; return min(d, 360 - d)

def plot(pid, R=170, fn=None):
    p = plats[pid]; c = xy(p['lon'], p['lat']); mine = set(p['route_ids'])
    fig, ax = plt.subplots(figsize=(9, 9), dpi=90)
    for sid, s in shp.items():
        L = Line(s['display_coords'] or s['coords'])
        pts = [q for q in L.p]
        xs = [q[0] - c[0] for q in pts]; ys = [q[1] - c[1] for q in pts]
        ax.plot(xs, ys, '-', lw=3 if s['route_id'] in mine else 1, color='#bbbbbb' if s['route_id'] not in mine else '#7aa6d6', zorder=1)
    pb = p['travel_bearing'] or 0
    ex = []
    for e in eps:
        if dist(e[0], c) > R * 1.4: continue
        b = ep_bearing(e)
        same = b is not None and angdiff(b, pb) < 60
        ex.append((e[0][0] - c[0], e[0][1] - c[1], same))
    ax.scatter([e[0] for e in ex if not e[2]], [e[1] for e in ex if not e[2]], s=4, c='#5aa0e0', alpha=.35, zorder=2, label='staționări – alt sens / necunoscut')
    ax.scatter([e[0] for e in ex if e[2]], [e[1] for e in ex if e[2]], s=6, c='#d02020', alpha=.5, zorder=3, label='staționări – același sens cu platforma')
    for q in plats.values():
        qq = xy(q['lon'], q['lat'])
        if dist(qq, c) > R * 1.4: continue
        b = math.radians(q['travel_bearing'] or 0)
        x, y = qq[0] - c[0], qq[1] - c[1]
        col = '#000000' if q['platform_id'] == pid else '#555555'
        ax.plot([x], [y], 's', ms=9 if q['platform_id'] == pid else 6, color=col, zorder=5)
        ax.arrow(x, y, 12 * math.sin(b), 12 * math.cos(b), head_width=4, color=col, zorder=5)
        ax.annotate(f"{stops[q['stop_id']]['name']} [{q['confidence'][:3]}]", (x, y), xytext=(4, -10), textcoords='offset points', fontsize=7, color=col)
    for s in stops.values():
        qq = xy(s['lon'], s['lat'])
        if dist(qq, c) > R * 1.4: continue
        ax.plot([qq[0] - c[0]], [qq[1] - c[1]], 'x', ms=9, mew=2, color='#7b2fbf', zorder=6)
        ax.annotate('GTFS ' + s['name'], (qq[0] - c[0], qq[1] - c[1]), xytext=(4, 4), textcoords='offset points', fontsize=7, color='#7b2fbf')
    for o in S['osm']:
        qq = xy(o['lon'], o['lat'])
        if dist(qq, c) > R * 1.4: continue
        ax.plot([qq[0] - c[0]], [qq[1] - c[1]], 'o', ms=7, mfc='none', mew=2, color='#1a8f3a', zorder=6)
        ax.annotate('OSM ' + str(o['name']), (qq[0] - c[0], qq[1] - c[1]), xytext=(4, 10), textcoords='offset points', fontsize=7, color='#1a8f3a')
    k = cls.get(pid, {})
    if k.get('peak'):
        q = xy(*k['peak']); ax.plot([q[0] - c[0]], [q[1] - c[1]], '*', ms=16, color='#ff00aa', zorder=7)
    ax.set_xlim(-R, R); ax.set_ylim(-R, R); ax.set_aspect('equal'); ax.grid(alpha=.2)
    ax.set_title(f"{stops[p['stop_id']]['name']} ({pid}) – {k.get('cls')} Δ{k.get('d_along')} – linii {sorted(mine)}", fontsize=9)
    ax.legend(loc='lower right', fontsize=7)
    fig.tight_layout(); fig.savefig(fn or f'{DATA}plots/{pid.replace("/", "_").replace(":", "_")}.png'); plt.close(fig)

for pid in sys.argv[1:]:
    plot(pid)
    print('ok', pid)
