import SwiftUI
import CoreLocation
import Observation
import WidgetKit

/// O stație salvată (steaua). Păstrăm doar ce trebuie ca s-o afișăm fără internet.
struct FavStop: Codable, Hashable, Identifiable {
    let platform_id: String
    let stop_id: String?
    let name: String
    let lat: Double
    let lon: Double
    var id: String { platform_id }
    init(_ p: Platform) { platform_id = p.platform_id; stop_id = p.stop_id; name = p.name; lat = p.lat; lon = p.lon }
    var platform: Platform { Platform(platform_id: platform_id, stop_id: stop_id, name: name, lat: lat, lon: lon, routes: nil, toward: nil) }
}

/// Stațiile salvate – doar pe telefon (UserDefaults), fără cont. O stație e aceeași dacă are același nume (ambele
/// sensuri sunt arătate oricum).
///
/// Simplificare 13 dec: un singur fel de „salvat” – stația. „Acasă” / „Serviciu” (două rânduri goale „Adaugă stația”
/// pentru oricine nu le setează) și liniile favorite (o linie se găsește din căutare în două atingeri) au ieșit.
/// Datele vechi nu se pierd: Acasă și Serviciu devin primele stații salvate.
@Observable
final class FavoritesStore {
    private(set) var stops: [FavStop] = []
    @ObservationIgnored private let key = "favorites.v1"
    @ObservationIgnored private let defaults: UserDefaults
    /// Catalogul stațiilor (pentru stop_id-urile ambelor sensuri pe care le primește widget-ul).
    @ObservationIgnored private var platforms: [Platform] = []

    /// Forma salvată. `home`, `work`, `lines` = forma veche (până la 12 dec): doar citite, apoi rescrise fără ele.
    private struct Saved: Codable { var home: FavStop?; var work: FavStop?; var stops: [FavStop]; var lines: [String]? }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard let d = defaults.data(forKey: key), let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        stops = Self.unique([s.home, s.work].compactMap { $0 } + s.stops)
        if s.home != nil || s.work != nil || s.lines != nil { save() }      // o singură dată, la prima pornire
    }

    private func save() {
        if let d = try? JSONEncoder().encode(Saved(home: nil, work: nil, stops: stops, lines: nil)) {
            defaults.set(d, forKey: key)
        }
        publishShared()
    }

    /// Widget-ul, Control Center și Comenzile rapide citesc stațiile salvate din App Group – le rescriem doar când
    /// s-au schimbat (și atunci widget-urile se reîncarcă).
    private func publishShared() {
        guard defaults == .standard else { return }
        let next = Self.shared(stops, platforms: platforms)
        QuickActions.update(saved: next)                       // apăsarea lungă pe iconiță: primele 3 stații
        guard next != SharedStore.savedStops() else { return }
        SharedStore.setSavedStops(next)
        WidgetCenter.shared.reloadAllTimelines()
        ControlCenter.shared.reloadAllControls()
        TransitShortcuts.updateAppShortcutParameters()
    }

    /// Toate peroanele, pentru widget-ul „Automat” când nu ai stații salvate (cu stop_id-urile ambelor sensuri, ca la cele salvate).
    static func publishPlatforms(_ platforms: [Platform]) {
        guard !platforms.isEmpty else { return }
        SharedStore.setPlatforms(shared(platforms.map(FavStop.init), platforms: platforms))
    }

    static func shared(_ stops: [FavStop], platforms: [Platform]) -> [SharedStore.SavedStop] {
        stops.map { s in
            SharedStore.SavedStop(platformID: s.platform_id, stopID: s.stop_id, name: s.name, lat: s.lat, lon: s.lon,
                                  stopIDs: platforms.isEmpty ? nil : StopArrivalsLoader.stopIDs(for: s.platform, platforms: platforms))
        }
    }

    /// Ordinea stațiilor salvate (trase în listă, ca în aplicațiile Apple).
    func move(from source: IndexSet, to destination: Int) {
        stops.move(fromOffsets: source, toOffset: destination)
        save()
    }

    func remove(_ s: FavStop) {
        stops.removeAll { $0.platform_id == s.platform_id }
        save()
    }

    /// La pornire (după catalog): App Group-ul primește stațiile, cu stop_id-urile ambelor sensuri.
    func publish() { publishShared() }

    /// Fără dubluri (după nume), în ordinea în care au fost salvate.
    static func unique(_ list: [FavStop]) -> [FavStop] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.name).inserted }
    }

    /// Stațiile de pe server se mai corectează (13 dec: poziții după GPS-ul autobuzelor, nume la dublurile unite), așa
    /// că stațiile salvate iau poziția și numele de acum, după id. Un peron unit cu altul nu mai e în catalog: rămâne
    /// cum era, iar sosirile lui vin oricum (serverul știe cu ce s-a unit).
    func refresh(from platforms: [Platform]) {
        if !platforms.isEmpty { self.platforms = platforms }
        guard !platforms.isEmpty, !stops.isEmpty else { return }
        let byID = Dictionary(platforms.map { ($0.platform_id, $0) }, uniquingKeysWith: { a, _ in a })
        var changed = false
        let updated = stops.map { s -> FavStop in
            guard let p = byID[s.platform_id], p.name != s.name || p.lat != s.lat || p.lon != s.lon else { return s }
            changed = true
            return FavStop(p)
        }
        guard changed else { return }
        stops = Self.unique(updated)
        save()
    }

    func isFavorite(_ p: Platform) -> Bool { stops.contains { $0.name == p.name } }
    func toggle(_ p: Platform) {
        if isFavorite(p) { stops.removeAll { $0.name == p.name } } else { stops.append(FavStop(p)) }
        save()
    }
}

/// Sosirile unei stații din AMBELE sensuri: toate stop_id-urile cu același nume pe o rază de 300 m
/// (în GTFS fiecare sens are de obicei stația lui). Folosit de cardul stației și de stațiile salvate.
enum StopArrivalsLoader {
    static func stopIDs(for p: Platform, catalog: CatalogStore) -> [String] { stopIDs(for: p, platforms: catalog.platforms) }

    static func stopIDs(for p: Platform, platforms: [Platform]) -> [String] {
        var ids = Set<String>()
        if let s = p.stop_id { ids.insert(s) }
        let here = CLLocation(latitude: p.lat, longitude: p.lon)
        for q in platforms where q.name == p.name {
            if let s = q.stop_id, CLLocation(latitude: q.lat, longitude: q.lon).distance(from: here) <= 300 { ids.insert(s) }
        }
        return ids.sorted()
    }

    /// Peronul însuși: serverul adaugă și liniile care opresc aici sub alt nume (dubluri unite, 13 dec – ex. linia 22
    /// la „Corina 2” oprește la Corina). Apelurile după stop_id aduc și sensul opus. Dublurile dispar (o cursă = o sosire).
    static func load(_ p: Platform, catalog: CatalogStore, limit: Int = 10) async -> [StopArrival] {
        (try? await TransitAPI.arrivals(platformID: p.platform_id, stopIDs: stopIDs(for: p, catalog: catalog), limit: limit)) ?? []
    }

    /// Aceeași cursă din două apeluri → o singură sosire (varianta live câștigă) – vezi `ArrivalRow.merged`.
    static func merged(_ all: [StopArrival], now: Date) -> [StopArrival] { ArrivalRow.merged(all, now: now) }
}
