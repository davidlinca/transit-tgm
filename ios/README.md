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

## Etape
1. **Acum:** harta, autobuzele live cu mișcare nativă 60 fps, card la apăsare, fără POI-uri, dark mode.
2. Motorul complet (mers pe traseu, profil de viteză, frânare) portat din `app/src/utils/motion.ts`, cu teste.
3. Panoul de jos: căutare, stații apropiate cu minutele, stație → sosiri („acum” ≤ 150 m, „în stație” ≤ 30 m), urmărire autobuz.
4. Macheta 3D + anti-suprapunere (ca pe web), favorite, vibrații.
5. Live Activity / Dynamic Island: „Linia 4 ajunge în 3 min”.
