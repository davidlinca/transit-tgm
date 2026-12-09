# Transit TGM – modulul de raportare (baza, 9 dec 2026)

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
| **Calitatea datelor la vedere** | Fiecare raport are avertismente în limbaj simplu: zile lipsă, acoperire GPS, % curse atribuite de noi, curse cu mai multe autobuze, minute cu sursa înghețată, setul de indicatori încă nealiniat la Anexa 10. |

## Indicatorii (tabela `rpt_indicators`)

Punctualitate · Întârziere mediană · Întârziere p90 · Curse realizate · Km realizați · Plecări la timp de la capăt · Regularitate · Acoperire GPS · Reclamații rezolvate în termen.

Fiecare are formula, sursa, unitatea, direcția (mai mare = mai bine?), `contract_ref` și `target`. **Când primim Anexa 10, alinierea se face aici: denumiri, formule, ținte. Nu e nevoie de cod nou.** Pragurile sunt în `rpt_settings`.

## API (RPC Supabase)

| Funcție | Ce întoarce |
| --- | --- |
| `rpt_report(p_from, p_to, p_route?, p_direction?, p_day_type?)` | Raportul complet: `meta`, `kpis` (valoare, perioada anterioară, diferență, tendință, numărător / numitor, acoperire), `by_route`, `by_hour`, `by_month`, `top_routes`, `top_hours`, `top_stops`, `data_quality`, `methodology` |
| `rpt_quarterly(an, trimestru)` | `rpt_report` pe trimestru + antetul pentru ADITP |
| `rpt_weekly_digest(luni?)` | Săptămâna față de cea anterioară: titluri în limbaj simplu, linii și ore degradate / îmbunătățite (≥ 5 pp) |
| `rpt_kpis(...)` | Doar indicatorii, pentru o perioadă |
| `rpt_complaint_register(...)`, `rpt_complaint_answer(...)` | Registrul de reclamații (deocamdată doar cu cheia de serviciu) |

## Verificat (9 dec)

- **Reconciliere cu pagina Punctualitate (8 dec):** 24.426 de treceri, 12.109 la timp, 49,6% – identic. Toate cele 33 de linii au aceleași treceri, același % la timp și aceleași curse programate. Medianele diferă cu ≤ 9 s (rezoluția de 30 s a histogramei).
- **Stratul lunar dă exact aceleași cifre** ca stratul zilnic.
- **3 curse alese aleator, comparate cu GPS-ul brut:** trecerile din mijlocul traseului sunt la 2–23 s de momentul în care autobuzul a fost cel mai aproape de stație (pozițiile vin la 10–20 s). La prima stație diferența e de 70–122 s, așa cum trebuie: măsurăm plecarea, nu sosirea la capăt.
- **Timp:** raportul pe 2 zile ≈ 0,8 s; T4 2026 ≈ 1 s. Un trimestru complet citește ~3–6 mii de rânduri lunare (cât 3–6 zile de rânduri zilnice), deci rămâne mult sub ținta de 10 s. Testul pe un trimestru sintetic complet nu s-a mai făcut (vezi incidentul).
- **Reclamații:** testat cu tranzacție anulată: în termen / întârziat / expirat / încă în termen → 33,3%, cum era de așteptat.

## Incident (9 dec, 21:45)

Prima variantă aduna histogramele cu un agregat care ținea în memorie o copie pe rând. Pe un trimestru sintetic a umplut memoria instanței, iar Postgres s-a repornit: ~2 minute fără colectare (21:45:34 → 21:47:42). Reparat: agregatul a fost șters, histogramele se adună acum cu `unnest` + `sum`, iar pentru lunile încheiate există stratul lunar. Regula de acum înainte: **teste de volum doar pe o ramură Supabase sau local, niciodată pe producție.**

## Decizii de luat (David)

1. **Accesul la rapoarte.** Acum `rpt_report` și celelalte se pot apela cu cheia publică (anon), la fel ca pagina Punctualitate. Cât timp Vercel e privat, e în regulă. Înainte de orice demo extern: autentificare sau cheie separată.
2. **Cursele atribuite de noi.** Documentul cerea doar `gtfs-confirmed`, dar azi ~70–98% din treceri sunt pe curse pe care feed-ul nu le indică corect și le potrivim noi (testat: sens greșit 15% → 0%). Dacă le-am exclude, raportul n-ar avea aproape nimic. Le includem (`include_inferred = 1`) și raportul spune procentul. Se poate schimba dintr-o setare.
3. **Pragul pentru cursă realizată (80%)** și pragurile de la capăt de linie: provizorii, până la Anexa 10.

## Limite cunoscute

- **Plecările de la capăt** au acoperire mică (~19%): autobuzul stă la capăt legat încă de cursa veche. Se îmbunătățește odată cu atribuirea curselor.
- **Curse cu 2 autobuze (~6,7%):** trecerile merg la primul autobuz înregistrat. Se rezolvă cu atribuirea unu-la-unu (deja în plan).
- **Filtrul pe UAT** există în schemă (`rpt_stop_attributes`), dar e gol până avem limitele UAT.
- **Ziua curentă** intră în raport după agregarea de noapte. Pentru „azi” rămâne pagina Punctualitate.
- **Spațiu:** ~1 MB/zi în stratul zilnic. Ștergerea automată ține 400 de zile de detaliu zilnic și 90 de zile de treceri brute (doar pentru zilele deja agregate final).

## Pașii următori

1. ~~Pagina „Raport” pe web~~ – gata (9 dec, 22:20): `web/raport.html` → `/raport`. Perioade: luna curentă, luna trecută, trimestru, interval. Filtre: linie, sens, tip zi. Comparație cu săgeți, calitatea datelor la vedere, topuri, tabel pe linii, metodologie. Raportul trimestrial are antet pentru ADITP. Export CSV (`;`, zecimale cu virgulă, pentru Excel în română) și tipărire curată (Print → PDF, A4). Rămâne de făcut un export XLSX nativ, dacă e nevoie.
2. Sumarul săptămânal trimis automat (e-mail sau WhatsApp) lunea dimineața.
3. Anexa 10 (HCL 269/2025 sau cerere în baza Legii 544/2001) → aliniere în `rpt_indicators`.
4. Conturi cu roluri (operator / ADITP / dispecer) → acces la rapoarte și la registrul de reclamații.
5. Limitele UAT → filtrul metropolitan.

## Fișiere

`supabase/migrations/20261209200000` … `20261209200800` – aplicate deja pe proiect, în această ordine.
