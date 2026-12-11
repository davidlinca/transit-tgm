# Transit TGM – modulul de raportare (9–11 dec 2026)

Pagini: `/panou` (pentru conducere: situația, ce e de făcut și cine face, bani, starea datelor) · `/punctualitate` (azi, operativ) · `/raport` (indicatori pe perioadă, analiza traseului) · `/viteza` (kilometri, viteză, flotă).

Indicatori de performanță calculați automat din GPS + GTFS, pentru operator (Transport Local SA) și pentru ADITP. Raportul trimestrial se generează dintr-un apel. Totul rulează în Supabase (`transit-tgm`), din datele care se colectează deja.

> Cifrele sunt sensibile pentru operator. Nu se publică și nu se prezintă până nu validăm metodologia cu Transport Local.

## Cum circulă datele

```
stop_passages (treceri prin stații, deja existente)
  │  noaptea, 03:35 RO: rpt_rollup_day(ieri, final)
  ▼
rpt_trip_day · rpt_route_hour_day · rpt_stop_day · rpt_day_quality     ← zilnic (păstrat 400 de zile)
  │  imediat după: rpt_rollup_month(ziua)
  ▼
rpt_trip_month · rpt_route_hour_month · rpt_stop_month · rpt_month_status  ← lunar (nelimitat)
  │
  ▼
rpt_kpis / rpt_report / rpt_quarterly / rpt_weekly_digest   (citesc lunile complete din stratul lunar, restul din cel zilnic)
```

Rapoartele nu ating niciodată pozițiile brute.

## Regulile de business

| Regulă | Cum e implementată |
| --- | --- |
| **Ziua de serviciu** | Europe/Bucharest; o cursă aparține zilei în care a început. Tipul zilei vine din serviciul care circulă efectiv (o sărbătoare cu orar de weekend = weekend). |
| **Trecere măsurată** | Interpolată între două poziții GPS la ≤ 60 s una de alta (`max_gap_s`). La prima stație se măsoară *plecarea*. |
| **La timp** | Între −60 s și +180 s față de orar, capetele incluse (ca pagina Punctualitate). Pragurile sunt configurabile, în multipli de 30 s. |
| **Cursă realizată** | ≥ 80% din stații observate (`trip_complete_ratio`). Altfel: `partiala` (observată parțial) sau `neobservata` (nicio trecere). |
| **„Neobservat” ≠ „anulat”** | Cursele fără GPS nu apar niciodată ca anulate. Cele neobservate între două curse realizate ale aceleiași linii și aceluiași sens sunt marcate **„de verificat”**, ca listă de discutat cu operatorul. |
| **Km realizați** | Lungimea traseului GTFS pentru cursele realizate. Separat: km observați (distanța acoperită efectiv). |
| **Regularitate** | Doar unde intervalul programat e ≤ 12 min, între două curse consecutive din orar, ambele observate în aceeași stație. Plus timpul de așteptare suplimentar (EWT). |
| **Zile finale** | O zi agregată ca finală nu se mai recalculează (doar cu `p_force`), ca un raport deja trimis să nu se schimbe. |
| **Comparație** | Lună întreagă → luna anterioară; trimestru → trimestrul anterior; altfel → perioada de aceeași lungime dinainte. Tendința (`mai_bine` / `mai_rau`) ține cont dacă indicatorul e mai bun în sus sau în jos. |
| **Reclamații** | Termen = data înregistrării + 30 de zile. Indicator = răspunse în termen / (răspunse + cu termenul expirat fără răspuns); cele încă în termen nu se judecă. Un răspuns nu poate fi gol și nu se dă de două ori. |
| **Zile excluse** | O zi în care colectarea noastră a mers sub 90% din programul de circulație (`min_collect_pct`) nu intră în indicatori; altfel cursele nevăzute ar apărea „neefectuate”. Ex.: 7 dec (colectare 11%) scădea „curse efectuate” pe decembrie de la 77,5% la 53,4%. Raportul spune mereu care zile au fost excluse și de ce. |
| **Încrederea în cifre** | Raportul dă un verdict (ridicată / medie / scăzută) și verificări scrise pentru personal, fiecare cu nivel: zile cu date, zile excluse, curse văzute prin GPS, sursa înghețată, curse atribuite de noi, curse la două autobuze, ziua de azi, Anexa 10. |
| **Reperul pe pagina Punctualitate** | „Azi” se compară până la aceeași oră cu aceeași zi a săptămânii trecute; dacă nu avem date, cu ziua de dinainte – doar cu același orar (aceleași servicii GTFS: duminica nu se compară cu sâmbăta) și cu GPS pe ≥ 60% din curse. |

## Indicatorii (tabela `rpt_indicators`)

Punctualitate · Întârziere mediană · Întârziere p90 · Curse realizate · Km realizați · Plecări la timp de la capăt · Regularitate · Acoperire GPS · Reclamații rezolvate în termen.

Fiecare are formula, sursa, unitatea, direcția (mai mare = mai bine?), `contract_ref` și `target`. **Când primim Anexa 10, alinierea se face aici: denumiri, formule, ținte. Nu e nevoie de cod nou.** Pragurile sunt în `rpt_settings`.

Din 10 dec, fiecare indicator are și o denumire și o explicație pentru personal (`plain_name`, `plain_help`): „Plecări la timp”, „Întârziere tipică”, „Întârziere mare (1 din 10)”, „Curse efectuate (confirmate prin GPS)”, „Intervale păstrate (linii dese)” etc. Explicațiile folosesc pragurile din setări (`{late_min}`, `{early_min}`…), deci rămân corecte dacă pragurile se schimbă. Ambele pagini le citesc din `rpt_glossary()`.

## API (RPC Supabase)

| Funcție | Ce întoarce |
| --- | --- |
| `rpt_report(p_from, p_to, p_route?, p_direction?, p_day_type?)` | Raportul complet: `meta`, `kpis` (valoare, perioada anterioară, diferență, tendință, numărător / numitor, acoperire), `by_route`, `by_hour`, `by_month`, `top_routes`, `top_hours`, `top_stops`, `data_quality`, `methodology` |
| `rpt_quarterly(an, trimestru)` | `rpt_report` pe trimestru + antetul pentru ADITP |
| `rpt_weekly_digest(luni?)` | Săptămâna față de cea anterioară: titluri în limbaj simplu, linii și ore degradate / îmbunătățite (≥ 5 pp) |
| `rpt_kpis(...)` | Doar indicatorii, pentru o perioadă |
| `rpt_complaint_register(...)`, `rpt_complaint_answer(...)` | Registrul de reclamații (deocamdată doar cu cheia de serviciu) |
| `rpt_glossary()` | Denumirile și explicațiile pentru personal + pragurile + prima / ultima zi cu date |
| `punctuality_overview(azi \| ieri \| 7zile)` | Rezumatul perioadei, reperul de comparație valid (sau motivul pentru care lipsește), zilele cu date |
| `punctuality_lines(p_from, p_to, p_until?)` | Pe linii, cu cursele programate până la ora dată (pentru „Azi”) |
| `route_diagnosis(p_route, p_from?, p_to?)` | Analiza traseului unei linii: pe sens, interval orar și stație – întârzierea tipică, pierderea pe porțiuni, orarul propus, efectul estimat (zile lucrătoare, cel mult 6 săptămâni) |
| `timetable_opportunities(p_from?, p_to?, p_limit?)` | Unde ajută primul un orar ajustat, după plecările la timp câștigate pe zi. Calcul greu (pe trecerile brute, cu validare pe zile nevăzute): pe perioade lungi depășește limita de 3 s a cheii publice |
| `timetable_opportunities_cached(p_to, p_limit?)` | Același rezultat, calculat noaptea pe ultimele 14 zile (`rpt-opportunities`, 05:25). Panoul îl citește direct; Raportul îl folosește când calculul pe loc nu încape în timp |
| `panel_overview(p_from, p_to)` | Panoul: indicatorii din Raport și km / viteză pentru perioadă și pentru perioada de aceeași lungime dinainte, seriile pe ultimele 30 de zile, cauzele întârzierilor (total, pe intervale, pe linii), cursele din orar după ce s-a văzut prin GPS, schimbările pe linii, coridoarele urmărite, sursa GPS pe zile, joburile de noapte, colectorul, costurile |
| `ops_overview(p_from, p_to, p_day_type?)` | Pagina „Km și viteză”: km (total, în cursă, fără călători, din orar, confirmați), viteza comercială reală / din orar, pe ore, autobuze în mers, porțiunile lente, pe linii, pe autobuze, cu perioada de aceeași lungime de dinainte |
| `ops_speed_map(p_from, p_to, p_band, p_day_type?)` | Porțiunile rețelei ca GeoJSON, cu viteza din intervalul orar ales, viteza „când e liber” și orele pierdute |

## Verificat (9 dec)

- **Reconciliere cu pagina Punctualitate (8 dec):** 24.426 de treceri, 12.109 la timp, 49,6% – identic. Toate cele 33 de linii au aceleași treceri, același % la timp și aceleași curse programate. Medianele diferă cu ≤ 9 s (rezoluția de 30 s a histogramei).
- **Stratul lunar dă exact aceleași cifre** ca stratul zilnic.
- **3 curse alese aleator, comparate cu GPS-ul brut:** trecerile din mijlocul traseului sunt la 2–23 s de momentul în care autobuzul a fost cel mai aproape de stație (pozițiile vin la 10–20 s). La prima stație diferența e de 70–122 s, așa cum trebuie: măsurăm plecarea, nu sosirea la capăt.
- **Timp:** raportul pe 2 zile ≈ 0,8 s; T4 2026 ≈ 1 s. Un trimestru complet citește ~3–6 mii de rânduri lunare (cât 3–6 zile de rânduri zilnice), deci rămâne mult sub ținta de 10 s. Testul pe un trimestru sintetic complet nu s-a mai făcut (vezi incidentul).
- **Reclamații:** testat cu tranzacție anulată: în termen / întârziat / expirat / încă în termen → 33,3%, cum era de așteptat.

## Verificat (10 dec)

- **Zilele excluse:** decembrie fără 7 dec – stratul lunar și cel zilnic dau aceleași cifre (curse efectuate 77,5%, curse văzute prin GPS 91,9%).
- **Pe linii până la o oră:** `punctuality_lines` dă aceleași cifre ca `punctuality_report` pentru 9 dec (26.813 treceri).
- **Paginile:** fără erori în consolă, fără depășiri pe telefon (390 px), corecte în modul întunecat; raportul trimestrial se tipărește pe 5 pagini A4; graficul se poate parcurge cu tastatura.

## Incident (9 dec, 21:45)

Prima variantă aduna histogramele cu un agregat care ținea în memorie o copie pe rând. Pe un trimestru sintetic a umplut memoria instanței, iar Postgres s-a repornit: ~2 minute fără colectare (21:45:34 → 21:47:42). Reparat: agregatul a fost șters, histogramele se adună acum cu `unnest` + `sum`, iar pentru lunile încheiate există stratul lunar. Regula de acum înainte: **teste de volum doar pe o ramură Supabase sau local, niciodată pe producție.**

## Paginile (10 dec)

Ambele pagini folosesc același sistem vizual (`web/statistici.css`, `web/statistici.js`), fontul Onest peste tot și vocabularul dispeceratului: „plecări”, „întârziate”, „înainte de orar”, „întârziere tipică”, „1 din 10 peste”, „curse văzute prin GPS” – fără „p90”, „mediană”, „pp”, „acoperire”.

- **Punctualitate** (`/punctualitate`, `?perioada=ieri|7zile`): constatări pe puncte, fiecare cu cifra și reperul ei (ansamblu, ultima oră încheiată, intervalul cel mai greu, plecările înainte de orar și liniile care le fac, linia cu cele mai multe abateri, date parțiale); 4 cifre cu reper; graficul pe ore cu întârzierile în sus și plecările înainte de orar în jos (ora în curs mai deschisă, accesibil de la tastatură, cu tabel); două liste de acțiune (întârzie / pleacă înainte de orar, ordonate după numărul de plecări afectate); tabelul tuturor liniilor; se reîmprospătează singură la 5 minute pentru „Azi”. Numărul liniei duce la raportul ei.
- **Raport** (`/raport`, filtrele în adresă: `?linie=44`, `?perioada=trimestru&t=2026-4`, `?de=…&pana=…`, `&zile=lucru`): pe scurt; 4 cifre; toți indicatorii cu explicația și denumirea oficială; cât de sigure sunt cifrele; pe luni; pe ore; unde e de intervenit; toate liniile; metodologia și verificarea tehnică pliate. Tipărirea deschide metodologia.

## Analiza traseului și orarul propus (10 dec, după-amiază)

Pentru o linie (`/raport?linie=ID`), pe fiecare sens (varianta principală de traseu) și pe interval orar după ora de plecare din capăt (până la 07, 07–09, 09–14, 14–18, după 18):
- **unde se pierde timpul:** cât adaugă tipic autobuzul la întârziere pe fiecare porțiune stație → stație; primele două porțiuni și cât din întârzierea adunată pe traseu reprezintă;
- **orarul propus:** orele de acum + ce se adaugă tipic până la fiecare stație, rotunjit la minut. Plecarea din capăt rămâne la aceeași oră (aceeași frecvență), o porțiune nu scade sub 30 s, o porțiune cu sub 8 observații nu se schimbă;
- **efectul, estimat onest:** pentru fiecare zi, orarul se calculează din celelalte zile și se verifică pe ea. Dacă alți timpi nu ajută (≥ 2% plecări în plus la timp), pagina nu recomandă schimbarea și numește cauza: **plecarea târzie din capăt** (întârzierea tipică la prima stație peste pragul de la timp → mai multă pauză la capăt sau un autobuz în plus) sau **mersul neregulat** (unele întârzie, altele pleacă înainte → stații de control și dispecerizare);
- fără linie aleasă, **„Unde ajută primul un orar ajustat”**: liniile, sensurile și intervalele unde un orar ajustat ar aduce cele mai multe plecări la timp pe zi.

Ce nu propunem: alt traseu pe străzi. Din GPS vedem unde se pierde timpul, nu câți călători urcă și coboară; pentru variante de traseu trebuie validările pe stații de la Transport Local. Pe porțiunile cu pierderi mari, soluția de durată e prioritatea pentru autobuz (bandă, semafor, stație mutată).

Primele rezultate (8–10 dec, 3 zile lucrătoare): linia 23 spre Spitalul Județean, 09–14: 61% → 81% la timp (+33 plecări la timp pe zi, cursa +2 min în orar); linia 5 spre Sângeorgiu de Mureș, 09–14: 58% → 71%. Linia 44: orarul nu e problema, ci mersul neregulat. Cifrele se confirmă pe 2–4 săptămâni înainte de orice discuție cu Transport Local.

## Kilometri, viteză și flotă (10 dec, seara)

Pagina **„Km și viteză”** (`/viteza`, `?perioada=ieri|30zile`, `&zile=lucru|weekend`), pentru deciziile de exploatare: pe scurt (fiecare frază cu cifra și ce înseamnă), 4 cifre cu comparație față de perioada de dinainte, viteza pe ore (reală / din orar), autobuzele în mers pe ore (după orar / la viteza reală / au circulat), harta porțiunilor lente pe interval orar (MapLibre + OpenFreeMap, ca harta aplicației) cu lista porțiunilor unde se pierde cel mai mult timp, tabelul pe linii, autobuzele cele mai solicitate și cele folosite puțin, metodologia.

**Agregarea de noapte.** Pozițiile GPS se păstrează doar 3 zile, așa că în fiecare noapte la 05:10 (`rpt-ops-rollup` → `rpt_ops_nightly()`) ziua de ieri se strânge în tabele mici, păstrate 400 de zile: `rpt_vehicle_day` (km și ore pe autobuz), `rpt_speed_rh_day` (viteza pe linie, sens, oră), `rpt_segment_day` (porțiuni stație → stație pe interval orar), `rpt_fleet_hour_day` (autobuze pe ore), `rpt_segment_geom` (geometria porțiunilor, din traseele GTFS). 8 și 9 dec au fost calculate pe 10 dec, înainte să se șteargă pozițiile.

| Mărime | Cum se calculează |
| --- | --- |
| **Km din GPS** | Suma deplasărilor între poziții consecutive (~12 s). Nu intră: goluri de semnal > 5 min, salturi > 90 km/h, deplasări < 10 m (tremurul unui autobuz oprit). Pragurile sunt în `rpt_settings` (`gps_max_gap_s`, `gps_max_kmh`, `gps_min_move_m`). |
| **În cursă / fără călători** | În cursă: între prima și ultima trecere prin stație a cursei, pe același autobuz. Fără călători: restul (autobază, mutări, curse nepotrivite). |
| **Viteza comercială** | Distanța pe traseu între prima și ultima stație văzută / timpul real, cu opririle; doar curse văzute pe ≥ 50% din traseu. Viteza din orar: aceeași distanță / timpul din orar. |
| **Timp pierdut** | Pe porțiune: timpul în plus față de intervalul orar cel mai rapid al porțiunii (≥ 20 de treceri), reper luat din ultimele 28 de zile până la sfârșitul perioadei; se socotește pe fiecare zi, apoi se adună (media perioadei = media zilelor). Include opririle mai lungi la orele aglomerate. |
| **Autobuze în mers** | După orar: curse în desfășurare simultan, în medie, în ora respectivă. La viteza reală: același număr × durata reală / durata din orar a curselor din ora aceea. Au circulat: autobuze cu ≥ 1 km parcurs în ora respectivă. |
| **Lei** | Pe pagina „Km și viteză”: doar dacă Transport Local dă costul unei ore-autobuz (`cost_bus_hour_lei`; 0 = nesetat). Pe Panou: vezi mai jos. |

**Verificat:** km GPS în cursă față de lungimea traseului: −4,7% (pozițiile la ~12 s taie curbele; confirmat pe 6 curse: −3…−5%). Filtrele scot ~2,5% (salturi 148 km/zi, tremur). Orele pierdute se adună corect: 9 dec 135,8 + 8 dec 147,0 → media celor două zile 141,4; suma intervalelor = totalul; harta pe un interval = intervalul din rezumat. Paginile: fără erori, telefon 390 px, mod întunecat, tipărire.

**Primele rezultate (8–9 dec, uz intern):** 18.295 km pe zi după GPS, din care 19% fără călători; viteza comercială 16,8 km/h față de 18,2 în orar (cursele durează cu 8% mai mult); la 07–08 ar trebui 83 de autobuze în mers la viteza reală față de 63 în orar, iar au circulat 84 – nu mai rămâne pauză la capete, de aici întârzierile care trec de la o cursă la alta; cea mai scumpă porțiune: Braseria Universității → Nicolae Iorga (5,9 km/h la 14–18, 22,7 km/h când e liber, 6,5 ore-autobuz pe zi); 141 de ore-autobuz pierdute pe zi în toată rețeaua, 60 dintre ele la 14–18.

**Sursa operatorului:** din 9 dec lipsesc pentru ~99% din poziții și viteza (pe lângă linie și cursă); regulile de mai sus nu se sprijină pe ea.

## Panoul (11 dec)

Pagina **„Panou”** (`/panou`, `?perioada=ieri|30zile`; implicit ultimele 7 zile) e prima din meniu și e gândită pentru conducerea Transport Local: pe un ecran, cum a mers, ce e de făcut, cine face și ce se câștigă. Restul paginilor rămân pentru detalii.

Ordinea paginii: **pe scurt** (4–5 fraze, fiecare cu cifra ei) → **6 cifre** cu evoluția pe zile (la timp în stații, curse confirmate complet, viteza comercială, timp pierdut în trafic, km fără călători, curse văzute prin GPS) → **ce e de făcut** → **de ce întârzie autobuzele** → **coridorul central** → **bani (estimare)** → **pe zile** și ce s-a schimbat pe linii → **starea datelor** → cum calculăm.

**Ce e de făcut** – fiecare pas are responsabil, efort, dovada din date și efectul în unitatea lui, în ordinea „întâi ce nu costă nimic”:

| Pas | Responsabil | Din ce se calculează | Efectul afișat |
| --- | --- | --- | --- |
| Plecări la oră din capăt | Dispecerat, fără cost | `rpt_trip_delay_day`: curse care pleacă din capăt cu > 3 min întârziere; liniile cu cele mai multe curse recuperabile; plecările cu > 1 min mai devreme | curse pe zi care ar ajunge la timp doar plecând la oră (pe drum au pierdut < 3 min) |
| Timp de parcurs realist în orar la vârf | Exploatare, modificare de orar | `ops_overview.hours`: timpul rămas pentru pauze la capete = (autobuze în cursă − necesare la viteza reală) ÷ autobuze în cursă; sub 8% = vârf fără pauză. Ajustările din `timetable_opportunities_cached`, grupate pe linie și sens | treceri prin stații la timp, în plus, pe zi |
| Prioritate pentru autobuz pe coridorul central | Primărie, investiție a orașului | `rpt_corridor*` + `rpt_segment_day`: ore-autobuz pierdute pe coridor, pe sens și interval; cea mai lentă porțiune din `ops_overview.segments` | ore-autobuz pe zi și lei pe zi |
| Date GPS complete | IT și furnizor GPS | `rpt_feed_day` (linie, cursă, viteză în sursă), curse nevăzute / văzute parțial | km din orar neconfirmați pe zi |
| Mai puțini km fără călători | Exploatare, verificare internă | `ops_summary`, km pe autobuz | lei pe zi pentru fiecare punct procentual |

**De ce întârzie autobuzele.** Pentru fiecare cursă văzută de la una din primele două stații până la una din ultimele două (`rpt_trip_delay_day`, calculat noaptea): întârzierea la plecare și la sosire. O cursă care ajunge cu > 3 min întârziere fie a plecat deja târziu din capăt (> 3 min; ține de dispecerat și de pauza de la capăt), fie a plecat la timp și a întârziat pe drum (orar și trafic). `fixable_start` = cursele întârziate care ar fi ajuns la timp plecând la oră (întârzierea adunată pe drum, singură, ≤ 3 min). Pe intervale orare, pe linii (cu „unde e pârghia”: plecarea din capăt ≥ 50% din cursele întârziate, drumul ≤ 25%, altfel amândouă) și graficul pe ore al timpului rămas pentru pauze.

**Coridorul central** (`rpt_corridor`, `rpt_corridor_segment`): porțiunile dintre stații de pe traseul proiectului cu benzi dedicate (Piața Victoriei – Piața Trandafirilor – str. Revoluției, licitație TED 276139-2026; continuă cu Tronsonul 1 Tudor Vladimirescu – 22 Decembrie 1989). Spre nord: Grand → Spitalul Județean (5 porțiuni, 3,1 km); spre sud: Parcul Eroilor → Piața Teatrului (4 porțiuni, 2,0 km; plecarea din capătul Spitalul Județean are prea puține treceri măsurate). Durata pe intervale orare față de drumul liber, orele pierdute, liniile care fac tot coridorul și durata la vârf zi de zi. E reperul „înainte”: după lucrări, aceeași măsurătoare arată câte ore s-au recuperat. Alte coridoare se adaugă cu câte un rând în cele două tabele.

**Bani (estimare).** Cost pe km implicit 9,24 lei (`cost_km_lei`, contractul de delegare din 2019, art. 9.1, valoarea din primul an). Cost pe oră-autobuz: `cost_bus_hour_lei` dacă e setat, altfel cost pe km × viteza comercială (≈ 156 lei). Ambele se pot schimba pe pagină și rămân doar în browserul respectiv. Rânduri: timp pierdut în trafic (din care pe coridor), km fără călători (și fiecare punct procentual), km din orar neconfirmați de GPS (din care curse nevăzute deloc). Luna = media pe zi × 30; rândurile nu se adună.

**Starea datelor:** colectorul (ultima rulare, % interogări reușite în 24 h – ~3% primesc de la sursă un răspuns gol sau tăiat), joburile de noapte, sursa GPS pe zile (`rpt_feed_day`: poziții, autobuze, % cu linie / cursă / viteză, intervalul tipic), curse văzute prin GPS, zile excluse.

**Noaptea, în plus:** `rpt_ops_nightly()` (05:10) calculează acum și `rpt_rollup_delay_day` și `rpt_rollup_feed_day`; `rpt-opportunities` (05:25) calculează ajustările de orar pe 14 zile, separat, ca să nu blocheze restul dacă durează.

**Verificat (11 dec):** cifrele Panoului sunt aceleași cu ale paginilor existente – la timp 52,1% (Raport), timp pierdut 151,7 ore pe zi = media zilelor 158,0 / 147,0 / 149,9, viteza 16,9 km/h, km fără călători 18,8%, curse confirmate 78,2% (Km și viteză). `panel_overview` ≈ 0,6 s (1,8 s la rece), `ops_overview` ≈ 0,1 s, ajustările din cache ≈ 2 ms; toate sub limita de 3 s a cheii publice. Pagina: fără erori, telefon 390 px, mod întunecat, tipărire pe 9 pagini A4, tastatură pe grafic și pe tabel; fără date / cu o funcție căzută, restul paginii se încarcă.

**Primele rezultate (8–10 dec, uz intern):** 52% din treceri la timp; din cursele urmărite cap-coadă, 51% ajung cu > 3 min întârziere, iar 36% dintre ele pleacă deja târziu din capăt – 192 de curse pe zi ar ajunge la timp doar plecând la oră (liniile 30, 43, 44 în frunte); 102 curse pe zi pleacă cu > 1 min mai devreme. La 07:00 și 15–17 rămâne 2–4% din timp pentru pauze la capete (față de 15–26% între vârfuri). Coridorul central: 22,2 ore-autobuz pe zi (15% din tot timpul pierdut în rețea) pe 5,1 km; spre nord, la 07–09 drumul durează 17 min față de 10 când e liber. Sursa GPS: linia și cursa în 28% din poziții pe 8 dec, sub 1% din 9 dec.

## Corecturi (10 dec)

- **Verificarea de noapte** alegea „autobuzele în cursă” după linia din sursa operatorului. Din 9 dec sursa nu mai trimite linia pentru ~99% din poziții, așa că a raportat „doar 6 autobuze în cursă” (alarmă falsă, afișată pe pagină). Acum: autobuz în cursă = cel puțin o trecere prin stație în ziua respectivă (103 pe 9 dec). Harta nu e afectată: liniile vin din potrivirea noastră.
- **Pe linii, pentru „Azi”**, cursele văzute se raportau la toate cursele zilei (o linie apărea cu 46% la prânz). Acum la cursele programate până la ora curentă.

## Decizii de luat (David)

1. **Accesul la rapoarte.** Acum `rpt_report` și celelalte se pot apela cu cheia publică (anon), la fel ca pagina Punctualitate. Cât timp Vercel e privat, e în regulă. Înainte de orice demo extern: autentificare sau cheie separată.
2. **Cursele atribuite de noi.** Documentul cerea doar `gtfs-confirmed`, dar azi ~70–98% din treceri sunt pe curse pe care feed-ul nu le indică corect și le potrivim noi (testat: sens greșit 15% → 0%). Dacă le-am exclude, raportul n-ar avea aproape nimic. Le includem (`include_inferred = 1`) și raportul spune procentul. Se poate schimba dintr-o setare.
3. **Pragul pentru cursă realizată (80%)** și pragurile de la capăt de linie: provizorii, până la Anexa 10.

## Limite cunoscute

- **Plecările de la capăt** au acoperire mică (~19%): autobuzul stă la capăt legat încă de cursa veche. Se îmbunătățește odată cu atribuirea curselor.
- **Curse cu 2 autobuze (~6,7%):** trecerile merg la primul autobuz înregistrat. Se rezolvă cu atribuirea unu-la-unu (deja în plan).
- **Filtrul pe UAT** există în schemă (`rpt_stop_attributes`), dar e gol până avem limitele UAT.
- **Ziua curentă** intră în raport după agregarea de noapte. Pentru „azi” rămâne pagina Punctualitate.
- **Plecarea din capăt** pe Panou = prima sau a doua stație văzută (acoperire ~93% din curse, față de ~40% doar la prima). La a doua stație, întârzierea include deja o porțiune de drum (în medie +48 s), deci „pleacă târziu din capăt” e ușor supraestimat.
- **Limita de 3 s a cheii publice** (`statement_timeout` pentru `anon`): calculele grele pe trecerile brute (ajustările de orar pe perioade lungi) se fac noaptea și se citesc gata făcute.
- **Spațiu:** ~1 MB/zi în stratul zilnic. Ștergerea automată ține 400 de zile de detaliu zilnic și 90 de zile de treceri brute (doar pentru zilele deja agregate final).

## Pașii următori

1. ~~Pagina „Raport” pe web~~ – gata (9 dec, 22:20; refăcută pe 10 dec, vezi „Paginile”): `web/raport.html` → `/raport`. Perioade: luna curentă, luna trecută, trimestru, interval. Filtre: linie, sens, tip zi. Comparație cu săgeți, calitatea datelor la vedere, topuri, tabel pe linii, metodologie. Raportul trimestrial are antet pentru ADITP. Export CSV (`;`, zecimale cu virgulă, pentru Excel în română) și tipărire curată (Print → PDF, A4). Rămâne de făcut un export XLSX nativ, dacă e nevoie.
2. Sumarul săptămânal trimis automat (e-mail sau WhatsApp) lunea dimineața.
3. Anexa 10 (HCL 269/2025 sau cerere în baza Legii 544/2001) → aliniere în `rpt_indicators`.
4. Conturi cu roluri (operator / ADITP / dispecer) → acces la rapoarte și la registrul de reclamații.
5. Limitele UAT → filtrul metropolitan.
6. De verificat cu dispeceratul: linia 4 (30 din 68 de curse văzute la prânz, 10 dec) și linia 18 (56 din 94) – autobuze fără GPS sau curse neefectuate.
7. De urmărit: sursa operatorului nu mai trimite linia / cursa / viteza pentru aproape toate pozițiile (din 9 dec); potrivirea noastră acoperă, dar merită întrebat furnizorul.
8. De la Transport Local: costul de azi pe km și pe oră-autobuz (Panoul folosește 9,24 lei/km din contractul din 2019), anexa cu indicatorii de performanță (în contractul din 2019 apare ca Anexa 11; mai sus am scris „Anexa 10” – de verificat când o primim), data începerii lucrărilor pe coridorul central și, dacă există, validările pe stații (pentru variante de traseu).
9. Viteza comercială ca indicator în Raport (`rpt_indicators`), dacă apare în Anexa 10.
10. Graficul pe zile pentru coridorul central, după 2–3 săptămâni de date (acum e un tabel pe zile).

## Fișiere

`supabase/migrations/20261209200000` … `20261209200800`, `20261209210000_punctuality_overview`, `20261210120000_stats_plain_language`, `20261210123000_stats_excluded_days_report_v3`, `20261210124500_quality_check_in_service`, `20261210125000_punctuality_lines`, `20261210140000_route_diagnosis`, `20261210150000_ops_km_speed`, `20261210151000_ops_api`, `20261211100000_panel_data`, `20261211101000_panel_api`, `20261211102000_opportunity_cache` – aplicate deja pe proiect, în această ordine.
`web/statistici.css`, `web/statistici.js`, `web/panou.html`, `web/punctualitate.html`, `web/raport.html`, `web/viteza.html`.
