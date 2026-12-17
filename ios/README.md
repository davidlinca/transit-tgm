# Transit TGM – iOS nativ (Swift, iOS 26)

Aplicația iOS în Swift + SwiftUI, cu harta Apple (MapKit) și foaia de jos nativă (Liquid Glass). Datele vin din același
Supabase ca web-ul (`vehicles_live`, `stop_arrivals`, `line_eta` …). Aplicația Expo din `app/` rămâne pentru Android.

## Prima rulare (pe Mac)
```
brew install xcodegen          # o singură dată
cd ~/transit-tgm/transit-tgm/ios
xcodegen                       # generează TransitTGM.xcodeproj din project.yml
open TransitTGM.xcodeproj
```
Echipa (Team) e deja în `project.yml`. Alege iPhone-ul (cu cablu) sus și apasă ▶. La prima rulare pe telefon, Xcode
înregistrează singur App Group-ul (`group.ro.transittgm.app`) pentru widget. Pentru viteza reală: Product → Scheme →
Edit Scheme → Run → Build Configuration = Release. **Fișiere noi → `xcodegen` din nou.**

Build + teste la fiecare push pe un branch `claude/**`: GitHub Actions (`.github/workflows/ios.yml`, macOS 26). La cerere
(Actions → iOS → Run workflow → „Capturi”): turul aplicației în Simulator, cu capturi și video.

## Cum arată (17 dec – o hartă, o foaie, ca Apple Maps)
Harta e mereu pe ecran; peste ea, foaia de jos (trasă cu degetul: mică / jumătate / sus). Ce e deschis în foaie e și pe
hartă – o singură sursă de adevăr (`AppState`): înapoi în foaie = înapoi pe hartă; o apăsare pe hartă schimbă foaia.
- **Aproape** (`UI/HomeView.swift`) – căutarea sus, stațiile salvate, apoi stațiile din jur (linia, direcția, minutele,
  sursa: live / estimat / orar). La final: „Cum calculăm timpii · Despre”.
- **Căutarea** (`UI/SearchView.swift`) – linii (după număr sau capete) și stații, fără diacritice obligatorii.
- **Stația** (`UI/StopView.swift`) – strada, liniile din ambele sensuri, sosirile; o sosire live → urmărești autobuzul.
- **Linia** (`UI/LineView.swift`) – Tur / Retur, „Orar”, stațiile cu minutele, autobuzele live pe traseu; pe hartă:
  traseul, stațiile și unda pe rută.
- **Autobuzul** (`UI/VehicleView.swift`) – „Urmărește”, „Ecran de blocare” (Live Activity), stațiile următoare.
- **Despre** (`UI/AboutView.swift`) – de unde vin minutele. **Opțiunile de testare: apasă lung pe „Versiune”** – mod
  diagnostic, autobuzele fără linie, consumul, măsurătorile MetricKit ale telefonului.

## În afara aplicației
- **Widget „Stația mea”** (`TransitTGMWidgets/SavedStopWidget.swift`) – ecranul principal și cel de blocare; o cerere la
  ~15 min, minutele scad singure între timp; buton de reîncărcare.
- **Live Activity** (`TransitTGMWidgets/BusTripLiveActivity.swift`) – autobuzul tău până la stația ta, pe ecranul de
  blocare și în Dynamic Island; minutele și bara le desenează sistemul (fără rețea, fără baterie în plus).
- **Control Center / butonul Action** (`TransitTGMWidgets/StopControl.swift`) – „Stația mea” deschide aplicația la stație.
- **Comenzi rapide / Spotlight** (`Platform/Shortcuts.swift`) – „Următoarele autobuze” răspunde fără să deschidă aplicația.
- Link-uri: `transittgm://stop/<platform_id>`, `transittgm://line/<nume>`, `transittgm://vehicle/<id>?stop=<platform_id>`.

## Arhitectură (principii Uber/Bolt/Gojek – detalii în proiect: transit-tgm-ios-principii.md)
- `Data/LiveStore` – push prin Supabase Realtime (`Realtime.swift`) pentru poziții + `vehicles_live` la 30 s (10 s fără
  push; Economie: fără push, la 20 s). Oprit în fundal și la 20 s după ce foaia acoperă harta.
- `Motion/MotionEngine` – poziția „acum” pe traseu (Kalman, poarta stațiilor, niciodată înapoi), `Motion/MapRules` –
  ocolirea autobuzelor (`Declutter`), direcția netezită (`BusHeading`), cadrele pe secundă după viteza reală (`FrameRate`).
- `Map/TransitMap` – MKMapView (stil standard estompat, fără puncte de interes, punctul albastru nativ). Autobuzele sunt
  adnotări mutate din CADisplayLink (exact și în timpul gesturilor); 1 Hz pentru calcule; `CameraDirector` – un singur
  proprietar al camerei, centrări în zona liberă de deasupra foii; `RouteLayer` – traseul, urmărirea până la stația ta,
  bula cu minutele, unda; `StopLayer` – stațiile pe niveluri.
- `Data/Energy` – Economie / Normal / Fluid, automat (Economie în Low Power Mode sau cu telefonul încins).
- `Platform/Metrics` – MetricKit: consumul real al telefonului, o dată pe zi (în opțiunile de testare).
- `Shared/` – codul comun aplicației și widget-ului: Supabase, textele de sosire, App Group, Live Activity, App Intents.
