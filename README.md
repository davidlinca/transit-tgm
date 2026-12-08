# Transit TGM – mini MVP

Autobuzele din Târgu Mureș pe hartă, în timp real, plus în cât timp ajung în stația ta.
Proiect demo, neoficial – **fără lansare publică fără acordul Transport Local SA**.

Totul rulează în cloud (Supabase + Vercel); laptopul nu mai e necesar.

```
live.transportlocal.ro ──► collect (la 10 s) ──► positions, vehicles_latest ──► vehicle_progress (cursă + întârziere)
gtfs.zip ──► import-gtfs (noaptea) ──► linii, stații, trasee, orar complet (curse, opriri, calendar)
OpenStreetMap ──► import-osm-stops (noaptea) ──► stop_platforms (stația pe fiecare sens, pe partea corectă)
                                   │
        Supabase REST/RPC + Realtime ◄── aplicația Expo  ·  harta web (Vercel)
```

## Colectarea datelor (non-stop, în cloud)

Colectorul rulează în **Supabase** (proiectul `transit-tgm`, Frankfurt), nu pe laptop:

```
pg_cron (la 10 s) ──► Edge Function `collect` ──► journeys.json (Transport Local)
                                  │
                                  └──► Postgres: positions (istoric), vehicles_latest (acum), collector_runs (jurnal)
```

- Codul funcției: `supabase/functions/collect/index.ts`; schema și programarea: `supabase/migrations/`.
- Regula de polling e impusă în baza de date: cel mult o citire la 10 s, oricine ar apela funcția.
- După fiecare citire, baza de date leagă fiecare autobuz de o cursă din orar și îi calculează întârzierea (`vehicle_progress`) – vezi „Timpii de sosire”.
- Backend-ul local (`backend/`) e acum opțional – doar pentru dezvoltare.
- Datele le vezi în dashboard-ul Supabase → Table Editor → `positions`, sau în tab-ul „Stare” de la <http://localhost:3000>.

## Harta live online (Vercel)

Pagina din `web/index.html` e publicată pe Vercel (proiectul `transit-tgm`, echipa DAVILEX): <https://transit-tgm-davilex-soft.vercel.app>.
Citește direct din Supabase (Realtime), deci merge fără laptop. Accesul e protejat cu contul Vercel (Vercel Authentication), potrivit pentru faza de beta închisă. Local o găsești și la <http://localhost:3000/live>.

- Autobuzele se mișcă lin între actualizări; de la zoom 15 apar ca **machete 3D** (caroserie în culoarea liniei, geamuri, acoperiș), orientate în direcția de mers.
- Butoane: 3D, stil hartă (Liberty / Positron / Dark), locația mea; filtru pe linie; „Urmărește autobuzul”.
- Hărți: OpenFreeMap (OpenMapTiles, date OpenStreetMap), prin MapLibre GL JS.
- Culorile liniilor: operatorul folosește o singură culoare pentru toate liniile, așa că harta atribuie automat câte o culoare fiecărei linii (view-ul `routes_styled` din Supabase).

## Stațiile pe partea corectă a drumului

GTFS-ul operatorului are **un singur punct pe stație** pentru ambele sensuri, iar traseele trec exact prin el – așa că pe unul dintre sensuri stația apărea pe partea greșită. Acum fiecare stație are câte o **platformă pe fiecare sens de mers** (`stop_platforms`), calculată de funcția `import-osm-stops`:

1. **OpenStreetMap:** căutăm platforma OSM din **dreapta sensului de mers** (trafic pe dreapta), aproape pe traseu de stația GTFS și cu nume asemănător.
2. **Regula de rezervă:** unde OSM are doar un punct pe axa drumului (frecvent în Târgu Mureș), poziția se estimează la 9 m în dreapta sensului de mers (mediana potrivirilor OSM sigure).
3. Coordonatele GTFS nu se modifică niciodată. Fiecare platformă are o încredere: `ridicata` (OSM, sigur), `medie` (OSM, de verificat), `estimata` (regula), `scazuta` (punct GTFS).

Platformele aceleiași stații de pe aceeași bordură (aproape, autobuzele vin din aceeași direcție) sunt unite într-una singură, chiar dacă liniile au destinații diferite. Situația la 7 dec 2026: 257 de platforme – 90 OSM sigure, 7 OSM de verificat, 160 estimate. Pe harta web, butonul cu bifă („Verificare stații”) colorează platformele după încredere și arată detaliile + link OSM. Corecturile făcute direct în OpenStreetMap (o platformă pe fiecare parte a drumului, cu nume) sunt preluate automat la importul de noapte.

## Timpii de sosire (în cloud)

1. **Autobuz → cursă:** folosim `trip_id` din feed când e plauzibil; altfel (≈45% din poziții n-au trip_id, iar la capăt de linie feed-ul păstrează uneori cursa veche) deducem cursa după linie, traseul cel mai apropiat (< 60 m), direcția de mers și ora (`match_vehicle`).
2. **Poziție pe traseu și întârziere:** metri parcurși pe traseu (nu merge înapoi din cauza zgomotului GPS) și diferența față de orar în acel punct (`vehicle_progress`, actualizat la fiecare citire).
3. **Sosiri** (`stop_arrivals`): ora din orar + întârzierea curentă. Devreme la capăt de linie → autobuzul așteaptă ora de plecare. Cursele fără autobuz urmărit apar cu ora din orar, marcate **orar**; cele cu GPS, **live**.

Validare pe date reale (seara de 7 dec 2026, 84 de autobuze, replay pe 30 min): 96% din poziții legate de o cursă. Eroarea mediană a sosirii prezise vs. ora reală la care autobuzul a ajuns în stație:

| Cât de departe e sosirea | Eroare mediană live | 90% din cazuri sub | Doar orar (mediană) |
| --- | --- | --- | --- |
| 0–3 min | 12 s | 51 s | 2,6 min |
| 3–6 min | 38 s | 1,5 min | 2,6 min |
| 6–10 min | 52 s | 2,3 min | 2,7 min |
| 10–20 min | 69 s | 3,3 min | 2,7 min (90%: 14 min) |

**La orele de vârf** (verificat pe trecerile reale din 8 dec, 07–10): autobuzele continuă să piardă timp pe traseu – între 7 și 9 întârzierea crește cu ~15–20 s la fiecare minut de mers din orar. Doar cu „întârzierea de acum”, sosirile la 10–20 min distanță ieșeau cu ~2 min prea devreme (eroare mediană 132 s). De aceea ETA-ul include și **corecția de vârf** (`delay_drift`): cât crește în medie întârzierea, pe tip de zi, oră și linie, calculat noaptea din trecerile prin stații din ultimele 21 de zile. Pe aceleași date: 132 s → 101 s (mediană), 399 s → 304 s (90%). Pe termen scurt (sub 5 min) eroarea rămâne ~20 s. Corecția se îmbunătățește singură pe măsură ce se adună zile de date.

Date de trafic de la Google nu folosim: condițiile Google Maps Platform interzic, în varianta standard, folosirea conținutului Directions API pe o hartă non-Google (pentru conturile din SEE există termeni separați, de verificat), ar costa pentru sute de cereri pe oră, iar timpii pentru mașini nu includ opririle în stații. Propriile autobuze sunt „senzorii” de trafic pe exact străzile pe care circulă.

## Treceri prin stații și punctualitate

Din progresul autobuzelor pe cursă, baza de date înregistrează fiecare **trecere printr-o stație** (`stop_passages`): linia, cursa, stația, ora reală și ora din orar. Ora reală se interpolează între două citiri GPS consecutive (de regulă la 10–15 s una de alta).
- Stații intermediare și prima stație: momentul în care autobuzul trece cu 10 m de stație (≈ plecarea), comparat cu ora de plecare din orar.
- Ultima stație: sosirea (la 20 m de ea), comparată cu ora de sosire.
- ~4 MB pe zi, păstrate oricât; pozițiile GPS brute se păstrează doar **3 zile** (curățenie zilnică la 03:05, `cleanup_raw_data`).

Raportul (Supabase → SQL Editor, sau `POST /rest/v1/rpc/...`):

```sql
select * from punctuality_report('2026-12-08', '2026-12-08');            -- pe linie: % la timp / devreme / întârziat, mediană, p90, stația cea mai întârziată
select * from punctuality_by_hour('2026-12-08', '2026-12-08');           -- pe ore
select * from punctuality_by_hour('2026-12-08', '2026-12-08', '19');     -- o singură linie (route_id)
```

„La timp” = între 1 min devreme și 3 min întârziere (parametri `p_early_s`, `p_late_s`). Plecarea devreme e numărată separat: pentru călător e mai gravă decât întârzierea.

## Traseele pe hartă

- **Netezite pentru afișare** (`gtfs_shapes.display_coords`): traseele operatorului au punctele stațiilor inserate în linie, deci fac un zig-zag spre trotuar la fiecare stație (2 676 de cotituri de peste 60°). Le scoatem (plus punctele duplicate și vârfurile de câțiva metri) și rotunjim colțurile. Rezultat: 86 de cotituri de peste 60°, abatere mediană de 8 m față de original (exact zig-zag-urile eliminate). Pozițiile și ETA-urile se calculează în continuare pe geometria originală.
- **Potrivite pe străzile din OpenStreetMap** (funcția `match-shapes`, OSRM map matching): traseele operatorului sunt decalate pe alocuri cu până la ~15 m față de axa străzii, iar harta e desenată din OSM. Fiecare traseu e potrivit pe rețeaua de străzi OSM pe bucăți de ~400 m; o bucată e acceptată doar dacă rămâne la max. 30–35 m de traseul original și are lungime asemănătoare, altfel rămâne varianta netezită. Rezultatul (`display_source` = `osrm` / `osrm_partial` / `netezit`) se reface noaptea, doar pentru traseele schimbate.
- **Selecția unei linii** (meniul „Toate liniile” sau „Vezi linia” din cardul autobuzului): pe hartă rămân doar autobuzele, traseul și stațiile liniei. Cardul are **Tur / Retur**: sensul ales e evidențiat cu săgeți, celălalt estompat, iar lista stațiilor arată unde sunt acum autobuzele (🚌 înaintea stației spre care merg, cu întârzierea dacă e peste 2 min). Funcția din spate: `route_patterns(route_id)`.

## Aplicația: panoul de jos și căutarea

Pe ecranul hărții, un panou glisant ca în Google Maps (trei poziții: strâns, jumătate, deschis):
- **Implicit:** stațiile din apropiere (pe sens de mers, cu liniile) și toate liniile.
- **Căutare** după stație sau linie, fără diacritice („piata tr”, „19”, „dambul”) – logica în `app/src/utils/search.ts` (testată în `search.test.ts`).
- **Linie:** Tur / Retur, stațiile în ordine și autobuzele în dreptul stației spre care merg; pe hartă rămân doar linia, autobuzele și stațiile ei.
- **Stație:** sosirile live / orar; **autobuz:** întârzierea și „Linia X”.
- Componente: `components/map/MapSheet.tsx` (panoul), `components/sheet/*` (căutare, rânduri, linia).
- Previzualizare în browser (fără hartă, doar interfața): `npx expo start --web`.

## Pornire zilnică (telefon)

Aplicația și harta web citesc direct din Supabase – nu mai trebuie pornit backend-ul. Ai nevoie de Node.js 20+ (LTS) pe laptop doar pentru serverul Expo.

**Aplicația**

Aplicația are două moduri de rulare:

| | Expo Go | Development build (recomandat) |
| --- | --- | --- |
| Hartă | nativă Apple/Google (rezervă) | **MapLibre + OpenFreeMap**, 2D/3D cu clădiri |
| Instalare | doar aplicația Expo Go | aplicația ta proprie pe telefon, o singură dată |
| Pornire | `npm run start:go` | `npm start` |

*Expo Go* (rapid, pentru design):

```bash
cd app
npm install
npm run start:go
```

*Development build* (harta adevărată). Variantă locală, cu Xcode instalat și iPhone-ul conectat prin cablu:

```bash
cd app
npm install
npm run ios:device     # compilează și instalează aplicația pe telefon (prima dată durează câteva minute)
```

Variantă în cloud, fără Xcode, cu contul Apple Developer: `npx eas-cli@latest build --profile development --platform ios`, apoi instalezi din linkul primit. După instalare, de fiecare dată: `npm start` și deschizi aplicația Transit TGM de pe telefon. Recompilezi doar când adaugi pachete cu cod nativ.

Datele vin din Supabase, deci telefonul are nevoie doar de internet (laptopul servește doar codul aplicației prin Expo).

### Harta

- **Tiles:** [OpenFreeMap](https://openfreemap.org) – vector tiles în schema OpenMapTiles, cu date OpenStreetMap. Gratuit, fără cheie, uz comercial permis; atribuirea apare automat în colțul hărții.
- **Stiluri:** Liberty (luminos, cu clădiri 3D) și Dark (întunecat). Se schimbă în `app/src/theme/map.ts`. Un stil complet propriu îl poți face în [Maputnik](https://maputnik.github.io).
- **2D / 3D:** butonul de pe hartă înclină camera la 60° și apropie harta ca să se vadă clădirile.
- Harta web (Vercel) folosește aceleași tiles (MapLibre GL JS), cu buton 3D și comutare de stil.

### Backend-ul local (opțional, dezvoltare)

```bash
npm run dev:mock                     # autobuze simulate din orar (fără internet / noaptea)
SOURCE=transportlocal npm run dev    # citire directă de la Transport Local (colector local)
```

Pune autobuze simulate pe toate cursele care circulă acum după orar (cu 0–4 min întârziere). Util pentru design seara târziu, când nu circulă nimic, sau când sursa e indisponibilă.

## Ce e unde

```
backend/
  src/
    sources/      adaptere pentru date live (transportlocal.ts = harta publică, mock.ts = simulare)
    collector/    citește sursa la 15 s, ține ultima stare în memorie, salvează pozițiile în SQLite
    gtfs/         import gtfs.zip + acces la orar/trasee
    eta/          calculul timpilor de sosire
    api/          rutele HTTP
    lib/          geo (proiecție pe traseu) și timp (Europe/Bucharest, ore GTFS > 24:00)
  test/           teste pe un GTFS sintetic (npm test)
  data/           transit.db (SQLite) – nu intră în git
app/
  src/
    app/          ecranele (Expo Router): (tabs)/index = hartă, (tabs)/stops, (tabs)/settings, stop/[id]
    components/   componente vizuale – AICI intră designul
    hooks/        logica de date (polling, locație)
    api/          clientul HTTP + tipurile răspunsurilor
    i18n/         ro, hu, en
    theme/        design tokens: culori, spații, colțuri, tipografie
```

### Cum pui designul peste

- **Culori, spații, fonturi** → `app/src/theme/tokens.ts`. Toate componentele citesc de aici (inclusiv mod întunecat).
- **Componente** → `app/src/components/`. Primesc doar date prin props (ex. `ArrivalRow` primește un `arrival`), nu încarcă nimic singure. Le poți rescrie complet fără să atingi logica.
- **Ecrane** → `app/src/app/`. Leagă hook-urile de componente. Schimbi layout-ul aici.
- **Texte** → `app/src/i18n/locales/*.json`. Nu scrie text direct în componente; adaugă o cheie în toate cele 3 fișiere.
- **Iconițe** → `components/Icon.tsx` (Ionicons); schimbi setul într-un singur loc.
- **Font** → Inter, încărcat în `app/src/app/_layout.tsx`.
- **Autobuzul de pe hartă** → `components/map/VehicleBadge.tsx` (același desen pe ambele hărți).

## API (Supabase)

Cheia publică (publishable) permite doar citire. Funcțiile se apelează cu `POST /rest/v1/rpc/<nume>`.

| Ce | Unde |
| --- | --- |
| Autobuzele live (+ cursa dedusă, întârzierea) | `GET /rest/v1/vehicles_live` și Realtime pe `vehicles_latest` |
| Stațiile din jur, pe sens de mers | `rpc/nearby_platforms` `{p_lat, p_lon, p_radius_m, p_limit}` |
| Toate platformele (pentru hartă) | `rpc/list_platforms` `{p_platform_ids?}` |
| Sosirile într-o stație | `rpc/stop_arrivals` `{p_platform_id}` sau `{p_stop_id}`, `p_horizon_min`, `p_limit` |
| Traseul unei curse | `GET /rest/v1/gtfs_shapes?shape_id=eq.<id>` |
| Starea colectorului | `rpc/collector_status` |
| Linia pe sensuri (tur/retur, stații, traseu netezit) | `rpc/route_patterns` `{p_route_id}` |
| Punctualitate | `rpc/punctuality_report`, `rpc/punctuality_by_hour` |
| Treceri prin stații | `GET /rest/v1/stop_passages` |

### API backend local (opțional, dezvoltare)

| Endpoint | Ce întoarce |
| --- | --- |
| `GET /vehicles` | Autobuzele live (din cache), cu culoarea liniei și întârzierea estimată |
| `GET /stops/nearby?lat=&lon=&radius=` | Stațiile din jur, sortate după distanță, cu liniile care opresc |
| `GET /stops/:id/arrivals` | Următoarele sosiri: linie, destinație, minute, sursă `gps`/`orar` |
| `GET /stops/:id` | Detaliile unei stații |
| `GET /shapes/:id` | Traseul unei curse (pentru linia desenată pe hartă) |
| `GET /routes` | Liniile, cu culori |
| `GET /alerts` | Alertele curente |
| `GET /health` | Starea colectorului (ultima citire, nr. vehicule, poziții salvate) |

## Reguli respectate

- **Polling politicos:** colectorul din Supabase citește `journeys.json` o dată la 10 s (minim impus în baza de date), indiferent câți utilizatori au aplicația și harta.
- **Sursă interschimbabilă:** restul codului lucrează cu tipurile din `sources/types.ts`. Pentru un feed GTFS-RT oficial se scrie un adapter nou, atât.
- **Confidențialitate:** fără conturi; coordonatele trimise la `nearby_platforms` sunt folosite doar pentru căutare și nu se salvează.
- **Transparență:** fiecare sosire are sursa `gps` (live) sau `orar`.

## Configurare (opțional)

Variabile de mediu pentru backend: `PORT` (3000), `SOURCE` (`supabase` | `transportlocal` | `mock`), `POLL_VEHICLES_MS` (15000), `DB_PATH`, `ARRIVALS_WINDOW_MIN` (90), `GPS_MAX_AGE_SEC` (180).

Aplicația folosește implicit Supabase. Doar dacă vrei backend-ul local: creează `app/.env` cu `EXPO_PUBLIC_API_URL=http://IP-ul-laptopului:3000`.

## Date colectate

Fiecare poziție nouă ajunge în tabelul `positions` din Supabase (unică pe vehicul + timestamp GPS): ~100 MB pe zi, păstrate 3 zile. Pe termen lung rămân trecerile prin stații (`stop_passages`, ~4 MB pe zi) – suficiente pentru rapoartele de punctualitate pe luni de zile.

Interogare rapidă (Supabase → SQL Editor):

```sql
select route_short_name, count(*) as pozitii, count(distinct vehicle_id) as vehicule
from positions where collected_at > now() - interval '1 day'
group by 1 order by 2 desc;
```
