# Transit TGM – iOS nativ (Swift)

Aplicația iOS în Swift + SwiftUI, cu harta MapLibre Native (OpenFreeMap / OpenStreetMap). Datele vin din același
Supabase ca web-ul (`vehicles_live`, `stop_arrivals` …). Aplicația Expo din `app/` rămâne pentru Android și ca referință.

## Prima rulare (pe Mac)
```
brew install xcodegen          # o singură dată
cd ~/transit-tgm/transit-tgm/ios
xcodegen                       # generează TransitTGM.xcodeproj din project.yml
open TransitTGM.xcodeproj
```
În Xcode: ținta TransitTGM → Signing & Capabilities → Team = contul tău Apple Developer. Alege iPhone-ul (cu cablu) sus
și apasă ▶. Pentru viteza reală: Product → Scheme → Edit Scheme → Run → Build Configuration = Release.

## Arhitectură (principii Uber/Bolt/Gojek – detalii în proiect: transit-tgm-ios-principii.md)
- `LiveStore` – date: push prin Supabase Realtime (`Realtime.swift`, websocket, heartbeat 25 s, reconectare) pentru poziții;
  `vehicles_live` (cursa/traseul potrivit de server) la 30 s, sau la 10 s dacă push-ul nu merge; în Economie fără push, la 20 s.
- `Energy.swift` – modurile de consum Economie / Normal / Fluid (Setări + butonul de straturi). Economie pornește singur
  în Low Power Mode; telefonul încins coboară un pas. Decid: câte cadre pe secundă au autobuzele, push sau listă, 3D, GPS.
- `Shapes.swift` – traseele (69, ~150 KB), cache pe telefon, reîmprospătate zilnic; `projectAhead` / `slice` pentru
  „traseul rămas până la stația ta”.
- `MotionEngine` – poziția pe traseu, redare cu întârziere adaptivă; `tick()` o dată pe secundă (keyframe), `pose()` la fiecare cadru.
- `MapScreen` – harta = fundal permanent; autobuzele = strat de simboluri (macheta văzută de sus, cu lumină și umbră,
  rotită după direcția de mers), desenate doar în ecran, din CADisplayLink (cadre după modul de consum și zoom; oprit în
  fundal / când nu se mișcă nimic); un singur proprietar al camerei (liber / urmărește autobuzul / locația mea);
  urmărire spre stația ta ca la Uber (traseul rămas, bula cu minutele, încadrare autobuz + stație); panoul de jos dă
  padding hărții; locația doar la cerere, oprită în fundal.
- `MapStyles/tgm-light.json`, `tgm-dark.json` – stilul propriu de hartă, în aplicație (fără Google). Se regenerează cu
  `python3 ios/tools/make_map_styles.py` (baza: Positron de la OpenFreeMap, `tools/positron-base.json`). Dacă nu se
  încarcă, harta trece singură pe Positron / Dark de pe rețea. „Detaliat” = Liberty (OpenFreeMap).
- `BottomPanel.swift` (panoul glisant), `Favorites.swift`, `Line.swift` (pagina liniei, orar), `Nearby.swift` („Aproape”).

**Fișiere noi → `xcodegen` din nou** (proiectul Xcode se generează din `project.yml`).
