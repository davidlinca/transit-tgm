# Simularea mișcării autobuzelor pe date reale (now-casting, 12 dec 2026)

Întrebarea: unde e desenat autobuzul față de poziția lui reală din momentul în care te uiți la hartă?
David, în oraș (11 dec): autobuzul era în fața lui, dar pe hartă el apărea cu ~200 m înaintea autobuzului.

## Cum se rulează
1. `extract.sql` → rezultatele ca JSON în `data/` (shapes, shape_stops, trips, pos1…pos4). `extract.py <răspuns> data/<nume>.json`
   scoate JSON-ul din răspunsul instrumentului SQL, dacă e cazul.
2. `python3 preprocess.py data` – proiectează pozițiile pe traseul cursei (aceeași regulă ca aplicația: plan local,
   ±400 m în jurul poziției anterioare, toleranță 60 m) → `data/segs.txt`, `data/stops.txt`.
3. `gcc -O3 -march=native -o sim sim.c -lm && ./sim data`

## Ce măsoară
- **EXACT**: la momentul fiecărei poziții GPS (adevărul e cunoscut), poziția desenată de motor cu datele sosite până
  atunci (latența reală din `collected_at` + 0,5 s Realtime). Eroare |e| (p50/p90/p99), media cu semn (− = în urmă),
  în mers (> 2 m/s), pe vechimea datelor și pe starea la ultima poziție.
- „trecere falsă de stație”: autobuzul desenat trecut de o stație la care cel real încă n-a ajuns.
- secundar (adevăr interpolat între poziții la ≤ 30 s): eroarea la apropierea de stație, smucituri (p99 al schimbării
  de viteză între secunde), salturi pe oră.

## Rezultat (11 dec, verificat pe 10 dec – o zi pe care nu s-a reglat nimic)
| | azi (v3, redare cu 8–22 s întârziere) | v4 now-casting (poartă la stație, frânare, ×0,9) |
|---|---|---|
| în mers, eroarea tipică | 127 m în urmă | 35 m |
| în mers, 1 din 10 momente | peste 217 m | peste 110 m |
| apropierea de stație, tipic | 140 m | 30 m |
| trecut de stație înainte de autobuz | 0,06–0,12% | 0,00–0,01% |
| smucituri p99 | 7,2–7,4 m/s² | 4,9 m/s² |

Variante încercate și lăsate deoparte: viteză constantă fără stații (16% treceri false de stație), frânare τ 15/30 s
(mai mult în urmă), plecare estimată din stație (mai multe salturi), corecție înapoi (1,1–2,1 km de mers înapoi pe oră
pe autobuz), alt reglaj Kalman (fără efect la 12–21 s între poziții), alt arc / alte limite de accelerație (± 1–4 m).
