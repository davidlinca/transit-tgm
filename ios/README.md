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
  `vehicles_live` (cursa/traseul potrivit de server) la 30 s, sau la 10 s dacă push-ul nu merge.
- `Shapes.swift` – traseele (69, ~150 KB), cache pe telefon, reîmprospătate zilnic.
- `MotionEngine` – poziția pe traseu, redare cu întârziere adaptivă; `tick()` o dată pe secundă (keyframe), `pose()` la fiecare cadru.
- `MapScreen` – harta = fundal permanent; autobuzele = strat de simboluri (văzute de sus, rotite după direcția de mers),
  desenate doar în ecran, din CADisplayLink (30 fps; 15 în Low Power / căldură / zoom mic; oprit în fundal / când nu se mișcă nimic);
  un singur proprietar al camerei (liber / urmărește autobuzul / locația mea); panoul de jos dă padding hărții;
  locația doar la cerere, oprită în fundal.
- `BusModel.swift` – macheta 3D veche, nefolosită momentan (păstrată pentru o eventuală revenire).

## Etape
1. **Acum:** harta, autobuzele live cu mișcare nativă 60 fps, card la apăsare, fără POI-uri, dark mode.
2. Motorul complet (mers pe traseu, profil de viteză, frânare) portat din `app/src/utils/motion.ts`, cu teste.
3. Panoul de jos: căutare, stații apropiate cu minutele, stație → sosiri („acum” ≤ 150 m, „în stație” ≤ 30 m), urmărire autobuz.
4. Macheta 3D + anti-suprapunere (ca pe web), favorite, vibrații.
5. Live Activity / Dynamic Island: „Linia 4 ajunge în 3 min”.
