# Stațiile verificate cu GPS-ul autobuzelor (13 dec 2026)

Întrebarea: marcajele stațiilor de pe hartă sunt acolo unde opresc autobuzele?
Răspunsul pe datele din 10–13 dec:
- **139 confirmate** (autobuzele opresc la ≤ 20 m de marcaj);
- **43 mutate** (34 + cele 9 „de verificat”, aprobate de David);
- **6 dubluri unite**.

Restul n-au verdict: capete de linie, date puține.
Metoda, validarea și rezultatele: `claude/transit-tgm-statii-gps.md` (documentul din proiect).
Google Maps NU e sursă: termenii lui interzic preluarea datelor în altă bază de date de hărți.

## Cum se refac calculele

### 1. Datele, în `data/` (sau `STOPS_DATA=…`)
Rezultatele SQL salvate ca fișiere, apoi `python3 extract.py <răspuns> data/<nume>.json`.

- **`static.json`**: un rând `{j: {platforms, stops, osm, shape_stops, routes, trips}}`, din `stop_platforms`, `gtfs_stops`, `osm_stops`, `gtfs_shape_stops`, `gtfs_routes`, `gtfs_trips`.
- **`shapes.json`**: `select shape_id, route_id, length_m, coords, display_coords, display_source from gtfs_shapes`.
- **`epA.json` / `epB.json`**: staționările pe autobuz (zile lucrătoare / weekend).
  - O staționare = ≥ 2 poziții consecutive la < 5 m, cu ≤ 45 s între ele.
  - Ca array-uri: t0, dur, n, la, lo, plus jm/js (saltul de după), ca să se vadă înghețările feed-ului.
  - Interogarea e în istoricul conversației din 13 dec și în documentul din proiect.
  - Pozițiile brute se păstrează doar 3 zile.
- **`pasA.json` / `pasB.json`**: trecerile din `stop_passages` pe autobuz (t, pl, tr, sq, k).

### 2. Rularea
```
python3 observe.py        # staționări → candidați pe platformă (teritoriul stației, vârfuri, „coadă” la semafor)
python3 classify2.py      # ok / muta_sigur / muta_gps / verifica / neclar + dubluri → data/decisions.json
python3 build_review.py   # datele paginii de verificare → data/review.json (pagina e în pagina/)
python3 fixes_sql.py      # SQL-ul corecturilor aprobate (migrația 20261213210500_stop_platform_fixes_data.sql)
python3 compare_site.py   # listele de pe transportlocal.ro (site_lines.json) față de GTFS
python3 plot_case.py <platform_id> …   # diagnoză vizuală (matplotlib)
```

Pagina de verificare (cea aprobată pe 13 dec, cu datele ei): `pagina/` – se deschide cu un server local
(`python3 -m http.server` în folder), pentru că citește `review.json`.

## Cum se aplică în aplicație
- `stop_platform_fixes` (migrația 20261213210000) păstrează corecturile aprobate.
- `apply_platform_fixes()` le aplică. `import-osm-stops` o apelează după fiecare reconstruire a `stop_platforms`, adică în fiecare noapte.
- Fiecare corectură se regăsește după id; dacă id-ul s-a schimbat, după aceeași stație pe același sens (± 45°).
- Dublurile:
  - platforma unită primește `merged_into` și nu mai apare în `list_platforms`;
  - `platform_for` / `stop_arrivals` o trimit la cea păstrată, cu liniile ambelor stații;
  - numele marcajului unit e în `display_name`.

## Incidentul din 13 dec, 21:22–21:27
- Testul manual al importului a primit de la Overpass un răspuns gol și a reconstruit stațiile fără OSM.
- Copia OSM a fost restaurată (`restore_osm_stops_20261213.sql`, fără etichete), iar importul a fost reluat.
- Rezultatul: toate cele 256 de platforme sunt exact ca înainte, plus corecturile.
- Importul tratează de acum ca eșec orice răspuns cu mult mai puține stații decât copia salvată (`MIN_OSM_STOPS`, 70%).
