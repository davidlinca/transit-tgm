# Transit TGM – mini MVP

Autobuzele din Târgu Mureș pe hartă, în timp real, plus în cât timp ajung în stația ta.
Proiect demo, neoficial – **fără lansare publică fără acordul Transport Local SA**.

```
live.transportlocal.ro ──► Colector (la 15 s) ──► SQLite (positions)
        │                         │
        └─ gtfs.zip ──► Import GTFS ──► SQLite (stops, routes, trips, stop_times, shapes)
                                  │
                         API (Fastify) ◄── Aplicația Expo
```

## Colectarea datelor (non-stop, în cloud)

Colectorul rulează în **Supabase** (proiectul `transit-tgm`, Frankfurt), nu pe laptop:

```
pg_cron (la 15 s) ──► Edge Function `collect` ──► journeys.json (Transport Local)
                                  │
                                  └──► Postgres: positions (istoric), vehicles_latest (acum), collector_runs (jurnal)
```

- Codul funcției: `supabase/functions/collect/index.ts`; schema și programarea: `supabase/migrations/`.
- Regula de polling e impusă în baza de date: cel mult o citire la 10 s, oricine ar apela funcția.
- Backend-ul local citește doar `vehicles_latest` din Supabase (sursa implicită `supabase`) și calculează ETA-urile. Nu mai interoghează el Transport Local și nu mai salvează poziții local.
- Datele le vezi în dashboard-ul Supabase → Table Editor → `positions`, sau în tab-ul „Stare” de la <http://localhost:3000>.

## Harta live online (Vercel)

Pagina din `web/index.html` e publicată pe Vercel (proiectul `transit-tgm`, echipa DAVILEX): <https://transit-tgm-davilex-soft.vercel.app>.
Citește direct din Supabase (Realtime), deci merge fără laptop. Accesul e protejat cu contul Vercel (Vercel Authentication), potrivit pentru faza de beta închisă. Local o găsești și la <http://localhost:3000/live>.

- Autobuzele se mișcă lin între actualizări; de la zoom 15 apar ca **machete 3D** (caroserie în culoarea liniei, geamuri, acoperiș), orientate în direcția de mers.
- Butoane: 3D, stil hartă (Liberty / Positron / Dark), locația mea; filtru pe linie; „Urmărește autobuzul”.
- Hărți: OpenFreeMap (OpenMapTiles, date OpenStreetMap), prin MapLibre GL JS.
- Culorile liniilor: operatorul folosește o singură culoare pentru toate liniile, așa că harta atribuie automat câte o culoare fiecărei linii (view-ul `routes_styled` din Supabase).

## Pornire zilnică (laptop + telefon)

Ai nevoie de: Node.js 20+ (LTS), laptopul și telefonul în aceeași rețea Wi-Fi.

**Terminal 1 – backend**

```bash
cd ~/transit-tgm/transit-tgm/backend
npm install              # doar prima dată sau după update-uri
npm run gtfs:import      # doar prima dată sau când se schimbă orarul
npm run dev
```

Deschide <http://localhost:3000> pentru harta web și starea datelor.

**Terminal 2 – aplicația**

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

Aplicația găsește singură backend-ul pe IP-ul laptopului.

> Dacă macOS întreabă dacă `node` poate primi conexiuni din rețea, alege **Allow** – altfel telefonul nu ajunge la backend.

### Harta

- **Tiles:** [OpenFreeMap](https://openfreemap.org) – vector tiles în schema OpenMapTiles, cu date OpenStreetMap. Gratuit, fără cheie, uz comercial permis; atribuirea apare automat în colțul hărții.
- **Stiluri:** Liberty (luminos, cu clădiri 3D) și Dark (întunecat). Se schimbă în `app/src/theme/map.ts`. Un stil complet propriu îl poți face în [Maputnik](https://maputnik.github.io).
- **2D / 3D:** butonul de pe hartă înclină camera la 60° și apropie harta ca să se vadă clădirile.
- Harta web de la <http://localhost:3000> folosește aceleași tiles (MapLibre GL JS), cu buton 3D și comutare de stil.

### Alte moduri ale backend-ului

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

## API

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

## Cum se calculează ETA (v1)

1. Poziția GPS a autobuzului e proiectată pe traseul cursei (`shape_id`). Pe traseele dus-întors pe aceeași stradă alegem trecerea potrivită după istoricul vehiculului sau, la prima vedere, după ora din orar.
2. Comparăm ora reală cu ora la care autobuzul „ar trebui” să fie în acel punct → întârzierea curentă.
3. ETA în stație = ora din orar + întârzierea curentă.
4. Cursele fără GPS apar cu ora din orar, marcate „Orar” în aplicație. Poziții GPS mai vechi de 3 minute nu sunt folosite.

Limite cunoscute: întârzierea se presupune constantă până la stație (nu recuperează / nu crește); stațiile de capăt nu apar ca plecări; dacă un autobuz e la > 250 m de traseu, trece pe „orar”.

## Reguli respectate

- **Polling politicos:** backend-ul citește `journeys.json` o dată la 15 s (minim 10 s, impus în cod), indiferent câți utilizatori are aplicația; alertele la 2 minute.
- **Sursă interschimbabilă:** restul codului lucrează cu tipurile din `sources/types.ts`. Pentru un feed GTFS-RT oficial se scrie un adapter nou, atât.
- **Confidențialitate:** fără conturi; coordonatele trimise la `/stops/nearby` nu sunt salvate și nu apar în loguri.

## Configurare (opțional)

Variabile de mediu pentru backend: `PORT` (3000), `SOURCE` (`supabase` | `transportlocal` | `mock`), `POLL_VEHICLES_MS` (15000), `DB_PATH`, `ARRIVALS_WINDOW_MIN` (90), `GPS_MAX_AGE_SEC` (180).

Pentru aplicație, când backend-ul e pe un server: creează `app/.env` cu `EXPO_PUBLIC_API_URL=https://serverul-tau`.

## Date colectate

Fiecare poziție nouă ajunge în tabelul `positions` din Supabase (unică pe vehicul + timestamp GPS). Măsurat la pornire: ~80 de poziții la fiecare 15 s, ~360 de octeți pe rând cu indecși, adică în jur de **100 MB pe zi**. Pentru rapoartele de punctualitate pe 2–3 luni, pasul următor e să transformăm pozițiile brute în „treceri prin stații” (linie, cursă, stație, ora reală vs. ora din orar) și să păstrăm datele brute doar câteva zile.

Interogare rapidă (Supabase → SQL Editor):

```sql
select route_short_name, count(*) as pozitii, count(distinct vehicle_id) as vehicule
from positions where collected_at > now() - interval '1 day'
group by 1 order by 2 desc;
```
