# SQL-ul corecturilor aprobate de David (13 dec 2026, 21:08): 34 de mutări + 9 „de verificat” mutate + 6 dubluri.
import os
import json
DATA = os.environ.get('STOPS_DATA', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'data')) + '/'
D = DATA
S = json.load(open(D + 'static.json'))[0]['j']
plats = {p['platform_id']: p for p in S['platforms']}
dec = json.load(open(D + 'decisions.json'))['platforms']
items = json.load(open(DATA + 'review.json'))['items']
APPROVED = 'David, 13 dec 2026 21:08 (pagina „Stațiile Transit TGM, verificate cu GPS”: toate cele 34 + 6 dubluri + cele 9 de verificat)'
NAMES = {'530:node/536818365': 'Corina', '10604:est0': 'Vălureni', '210001:est1': 'Vălureni',
         '258:est0': 'City MOL / Panduru', '575:node/554962505': 'Izvorul Rece / Budai Nagy Antal', '260:est0': 'Izvorul Rece / Budai Nagy Antal'}
q = lambda s: 'null' if s is None else "'" + str(s).replace("'", "''") + "'"
num = lambda v: 'null' if v is None else repr(float(v))
rows = []
for it in items:
    pid = it['pid']; p = plats[pid]
    if it['kind'] == 'dublura':
        keep = it['keep']; k = plats[keep]
        ev = {'category': 'dublura', 'd_now_m': it['d_now'], 'move_m': it['move'], 'days': '2026-12-10..13'}
        rows.append(f"({q(pid)}, {q(p['stop_id'])}, {num(p['travel_bearing'])}, 'merge', null, null, {q(keep)}, {q(k['stop_id'])}, "
                    f"{num(k['travel_bearing'])}, {q(NAMES[keep])}, {q('gps' if it['d_now'] > 25 else 'aproape')}, {q(json.dumps(ev, ensure_ascii=False))}::jsonb, "
                    f"{num(p['lat'])}, {num(p['lon'])}, {q(APPROVED)})")
    else:
        r = dec[pid]; lon, lat = r['new']
        ev = {'category': it['kind'], 'along_m': it['along'], 'move_m': it['move'], 'cover': it['cover'], 'cover0': it['cover0'],
              'passages': it['passages'], 'days': '2026-12-10..13'}
        rows.append(f"({q(pid)}, {q(p['stop_id'])}, {num(p['travel_bearing'])}, 'move', {num(lat)}, {num(lon)}, null, null, null, null, "
                    f"{q(r['why'])}, {q(json.dumps(ev, ensure_ascii=False))}::jsonb, {num(p['lat'])}, {num(p['lon'])}, {q(APPROVED)})")
sql = ("-- Corecturile aprobate (13 dec 2026, 21:08): 43 de poziții mutate la locul unde opresc autobuzele + 6 dubluri unite.\n"
       "-- Generat din verificarea cu GPS (claude/transit-tgm-statii-gps.md; scripturile în supabase/analysis/stops/).\n"
       "insert into public.stop_platform_fixes (platform_id, stop_id, travel_bearing, kind, lat, lon, merge_into, keep_stop_id, keep_bearing,\n"
       "  display_name, source, evidence, old_lat, old_lon, approved_by)\nvalues\n  " + ",\n  ".join(rows) +
       "\non conflict (platform_id) do update set kind = excluded.kind, lat = excluded.lat, lon = excluded.lon, merge_into = excluded.merge_into,\n"
       "  keep_stop_id = excluded.keep_stop_id, keep_bearing = excluded.keep_bearing, display_name = excluded.display_name, source = excluded.source,\n"
       "  evidence = excluded.evidence, approved_by = excluded.approved_by;\n\nselect public.apply_platform_fixes();\n")
open(DATA + 'stop_platform_fixes_data.sql', 'w').write(sql)
from collections import Counter
print(len(rows), Counter(i['kind'] for i in items), len(sql), 'caractere')
print(sql[:900])
