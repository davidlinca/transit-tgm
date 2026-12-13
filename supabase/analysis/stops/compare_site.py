# Lista de stații de pe transportlocal.ro (pe linie) față de GTFS-ul operatorului (pe care îl folosește aplicația).
import os
import json, re, unicodedata, difflib
DATA = os.environ.get('STOPS_DATA', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'data')) + '/'
D = DATA
# listele de stații de pe transportlocal.ro (13 dec 2026), salvate lângă script
site = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'site_lines.json')))
gtfs = json.load(open(D + 'gtfs_names_by_line.json'))
def key(n):
    n = unicodedata.normalize('NFKD', n.lower())
    n = ''.join(c for c in n if not unicodedata.combining(c))
    n = n.replace('(16c)', ' ').replace('b-dul', 'bd').replace('dec.', 'decembrie ').replace('gim.', '').replace('lic.', 'liceul ')
    n = re.sub(r'\bscoala generala\b', 'generala', n)
    n = re.sub(r'[^a-z0-9 ]+', ' ', n)
    n = re.sub(r'\b(sangeorgiu de mures|sancraiu de mures|cristesti|livezeni|nazna|corunca|valureni)\b', ' ', n)
    return re.sub(r'\s+', ' ', n).strip()
rows = []
total_s = total_g = 0
for line in sorted(set(site) | set(gtfs), key=lambda x: (len(x), x)):
    S = {key(n): n for n in site.get(line, [])}
    G = {key(n): n for n in gtfs.get(line, [])}
    only_s = sorted(k for k in S if k not in G)
    only_g = sorted(k for k in G if k not in S)
    # perechi probabile (scriere diferită a aceluiași nume)
    pairs = []
    for k in list(only_s):
        m = difflib.get_close_matches(k, only_g, n=1, cutoff=0.72)
        if m:
            pairs.append((S[k], G[m[0]])); only_s.remove(k); only_g.remove(m[0])
    total_s += len(only_s); total_g += len(only_g)
    rows.append({'line': line, 'site': len(S), 'gtfs': len(G), 'scriere_diferita': pairs,
                 'doar_pe_site': [S[k] for k in only_s], 'doar_in_gtfs': [G[k] for k in only_g]})
json.dump(rows, open(D + 'site_compare.json', 'w'), ensure_ascii=False, indent=1)
for r in rows:
    if r['doar_pe_site'] or r['doar_in_gtfs']:
        print(r['line'], 'site', r['site'], 'gtfs', r['gtfs'], '| doar site:', r['doar_pe_site'], '| doar GTFS:', r['doar_in_gtfs'])
print('total doar pe site', total_s, ' doar în GTFS', total_g, ' scrieri diferite', sum(len(r['scriere_diferita']) for r in rows))
