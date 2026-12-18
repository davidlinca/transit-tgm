import Foundation
import CoreLocation

/// Traseul unei linii (din `gtfs_shapes`, varianta aliniată la axa străzilor). Distanțe în metri, plan local.
struct RouteShape {
    let coords: [CLLocationCoordinate2D]
    let cum: [Double]          // distanța cumulată până la fiecare punct
    let kx: Double, ky: Double // metri pe grad (lon, lat)
    var length: Double { cum.last ?? 0 }

    init(lonLat: [[Double]]) {
        let raw = lonLat.compactMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) : nil }
        let lat0 = raw.isEmpty ? 46.54 : raw[raw.count / 2].latitude
        ky = 111_320; kx = 111_320 * cos(lat0 * .pi / 180)
        coords = Self.despiked(raw, kx: kx, ky: ky)
        var c: [Double] = [0]
        for i in coords.indices.dropFirst() {
            c.append(c[i - 1] + hypot((coords[i].longitude - coords[i - 1].longitude) * kx, (coords[i].latitude - coords[i - 1].latitude) * ky))
        }
        cum = c
    }

    /// Scoate „vârfurile” din traseu (9 dec seara, bug „se învârt și sar”): un segment care merge înainte ≤ `maxSpike` m
    /// și se întoarce (> 150°). Măsurat: 17 astfel de întoarceri în 14 din 69 de trasee, cele mai multe de 0,6–16 m
    /// (resturi ale alinierii la stradă); autobuzul intra în vârf și se rotea de două ori pe loc. Verificat pe cele 12
    /// locuri reale: 11 dispar, rămâne doar întoarcerea de 40 m de la capătul liniei 42 (traseul chiar revine pe aceeași
    /// stradă) – acolo autobuzul se întoarce lin (vezi `heading`).
    /// Doar pentru desen și mișcare pe telefon; datele GTFS de pe server rămân neatinse.
    static func despiked(_ pts: [CLLocationCoordinate2D], kx: Double, ky: Double, maxSpike: Double = 20) -> [CLLocationCoordinate2D] {
        func d(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
            hypot((b.longitude - a.longitude) * kx, (b.latitude - a.latitude) * ky)
        }
        var out: [CLLocationCoordinate2D] = []
        out.reserveCapacity(pts.count)
        for p in pts {
            if let last = out.last, d(last, p) < 0.3 { continue }               // puncte dublate
            out.append(p)
            while out.count >= 3 {
                let a = out[out.count - 3], b = out[out.count - 2], c = out[out.count - 1]
                let v1 = ((b.longitude - a.longitude) * kx, (b.latitude - a.latitude) * ky)
                let v2 = ((c.longitude - b.longitude) * kx, (c.latitude - b.latitude) * ky)
                let l1 = hypot(v1.0, v1.1), l2 = hypot(v2.0, v2.1)
                guard l1 > 0, l2 > 0, (v1.0 * v2.0 + v1.1 * v2.1) / (l1 * l2) < -0.866, min(l1, l2) <= maxSpike else { break }
                out.remove(at: out.count - 2)                                     // vârful
                if out.count >= 2, d(out[out.count - 2], out[out.count - 1]) < 0.3 { out.removeLast() }
            }
        }
        return out
    }

    /// Direcția de mers la `along`, ca o coardă pe ±`window` m de traseu (nu doar segmentul curent): un zigzag de câțiva
    /// metri sau un colț ascuțit nu mai rotesc autobuzul brusc; la o întoarcere lungă se rotește lin.
    func heading(at along: Double, window: Double = 8) -> Double {
        let a = point(at: along - window).0, b = point(at: along + window).0
        let dx = (b.longitude - a.longitude) * kx, dy = (b.latitude - a.latitude) * ky
        if hypot(dx, dy) < 2 { return point(at: along).1 }
        return (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Cel mai apropiat punct de pe traseu. Cu `near` căutăm doar în ±400 m de poziția anterioară
    /// (altfel, pe traseele care se întorc pe aceeași stradă, autobuzul ar sări pe celălalt sens).
    func project(_ p: CLLocationCoordinate2D, near: Double? = nil) -> (along: Double, dist: Double)? {
        guard coords.count > 1 else { return nil }
        let px = p.longitude * kx, py = p.latitude * ky
        var best: (Double, Double)?
        for i in 0..<(coords.count - 1) {
            if let n = near, cum[i + 1] < n - 400 || cum[i] > n + 400 { continue }
            let ax = coords[i].longitude * kx, ay = coords[i].latitude * ky
            let bx = coords[i + 1].longitude * kx, by = coords[i + 1].latitude * ky
            let dx = bx - ax, dy = by - ay, len2 = dx * dx + dy * dy
            let u = len2 > 0 ? max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / len2)) : 0
            let d = hypot(ax + u * dx - px, ay + u * dy - py)
            if best == nil || d < best!.1 { best = (cum[i] + u * (cum[i + 1] - cum[i]), d) }
        }
        return best.map { (along: $0.0, dist: $0.1) }
    }

    /// Prima trecere pe lângă `p` după `from` (m pe traseu): pe traseele în buclă o stație poate fi atinsă de două ori,
    /// iar pe noi ne interesează următoarea. Nil dacă traseul nu trece la ≤ `maxDist` m de punct.
    /// Dacă stația e chiar în urma lui `from`, întoarce `from` (FollowLayer: „autobuzul a trecut de stația ta”).
    /// Verificat pe date (9 dec): din 1.130 de perechi traseu–peron, 11 au o a doua trecere la ≤ 80 m, dar toate pe
    /// o stradă vecină (34–75 m) și nicio stație nu e servită de două ori pe cursă → regula rămâne așa.
    func projectAhead(_ p: CLLocationCoordinate2D, from: Double, maxDist: Double = 80) -> Double? {
        guard coords.count > 1 else { return nil }
        let px = p.longitude * kx, py = p.latitude * ky
        var best: (along: Double, d: Double)?
        for i in 0..<(coords.count - 1) where cum[i + 1] >= from {
            let ax = coords[i].longitude * kx, ay = coords[i].latitude * ky
            let dx = coords[i + 1].longitude * kx - ax, dy = coords[i + 1].latitude * ky - ay, len2 = dx * dx + dy * dy
            let u = len2 > 0 ? max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / len2)) : 0
            let d = hypot(ax + u * dx - px, ay + u * dy - py)
            let a = max(from, cum[i] + u * (cum[i + 1] - cum[i]))
            if d <= maxDist, best == nil || d < best!.d { best = (a, d) }
            else if let b = best, d > maxDist * 1.5, a > b.along + 100 { break }    // am trecut de prima apropiere
        }
        return best?.along
    }

    /// Bucata de traseu dintre `a` și `b` (m), pentru „traseul rămas” până la stația ta.
    func slice(from a: Double, to b: Double) -> [CLLocationCoordinate2D] {
        let a = max(0, min(length, a)), b = max(a, min(length, b))
        var out = [point(at: a).0]
        var lo = 0, hi = cum.count
        while lo < hi { let m = (lo + hi) / 2; if cum[m] <= a { lo = m + 1 } else { hi = m } }
        var i = lo
        while i < coords.count, cum[i] < b { out.append(coords[i]); i += 1 }
        out.append(point(at: b).0)
        return out
    }

    /// Punctul și direcția de mers la distanța `along` de la început.
    func point(at along: Double) -> (CLLocationCoordinate2D, Double) {
        let a = max(0, min(length, along))
        var lo = 0, hi = cum.count - 1
        while hi - lo > 1 { let m = (lo + hi) / 2; if cum[m] <= a { lo = m } else { hi = m } }
        let seg = max(cum[hi] - cum[lo], 1e-6), u = (a - cum[lo]) / seg
        let p0 = coords[lo], p1 = coords[hi]
        let c = CLLocationCoordinate2D(latitude: p0.latitude + (p1.latitude - p0.latitude) * u,
                                       longitude: p0.longitude + (p1.longitude - p0.longitude) * u)
        let br = (atan2((p1.longitude - p0.longitude) * kx, (p1.latitude - p0.latitude) * ky) * 180 / .pi + 360)
            .truncatingRemainder(dividingBy: 360)
        return (c, br)
    }
}

/// Toate traseele (69, ~150 KB). Se iau o dată, se păstrează pe telefon și se reîmprospătează o dată pe zi.
final class ShapeStore {
    private(set) var shapes: [String: RouteShape] = [:]
    private(set) var routeOf: [String: String] = [:]     // shape_id → route_id
    /// Stațiile fiecărui traseu ca distanțe pe traseul DESENAT (m, crescător) – „poarta” estimării (12 dec): autobuzul
    /// nu e desenat trecut de următoarea stație până nu o confirmă o poziție GPS. Calculate pe telefon, proiectând
    /// peronul pe traseul aliniat la stradă (traseul GTFS de pe server are alte distanțe).
    private(set) var stopsAlong: [String: [Double]] = [:]

    func shapes(forRoute id: String) -> [RouteShape] { routeOf.compactMap { $0.value == id ? shapes[$0.key] : nil } }
    private static let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    private let file = ShapeStore.dir.appending(path: "shapes-v2.json")
    /// v2 (13 dec): peroanele corectate după GPS (poarta estimării oprește la stația reală) → copie nouă imediat.
    private let stopsFile = ShapeStore.dir.appending(path: "shape-stops-v2.json")

    struct Row: Decodable { let shape_id: String; let route_id: String?; let coords: [[Double]]?; let display_coords: [[Double]]? }

    /// Se păstrează pe telefon (24 h) doar un răspuns complet: pe 18 dec importul de noapte a lăsat traseele fără
    /// geometria afișată (03:23–10:04) – un telefon care le-ar fi luat atunci le-ar fi ținut o zi. Așa le folosim
    /// doar acum, iar la următoarea pornire le cerem din nou.
    static func cacheable(_ rows: [Row]) -> Bool { !rows.isEmpty && rows.allSatisfy { ($0.display_coords?.count ?? 0) > 1 } }
    /// Ordinea stațiilor pe traseu (`gtfs_shape_stops`, 1.036 de rânduri) și peroanele (`stop_platforms`, 256) – ~60 KB.
    private struct StopRow: Codable { let shape_id: String; let stop_sequence: Int; let platform_id: String? }
    private struct PlatformRow: Codable { let platform_id: String; let lat: Double; let lon: Double }
    private struct StopsCache: Codable { let stops: [StopRow]; let platforms: [PlatformRow] }
    private var stopsCache: StopsCache?

    /// Citirea și decodarea – în fundal; publicarea (`apply…`) – pe firul principal, unde harta le citește la fiecare
    /// cadru (din 18 dec traseele se încarcă în paralel cu primele autobuze, nu înaintea lor).
    func load() async {
        if let data = try? Data(contentsOf: file), let rows = try? JSONDecoder().decode([Row].self, from: data) {
            await MainActor.run { self.apply(rows) }
        }
        if let data = try? Data(contentsOf: stopsFile), let c = try? JSONDecoder().decode(StopsCache.self, from: data) {
            await MainActor.run { self.stopsCache = c; self.applyStops() }
        }
        let fresh = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            .map { Date().timeIntervalSince($0) < 86_400 } ?? false
        if !(fresh && !shapes.isEmpty) {
            if let data = await Self.get("gtfs_shapes", select: "shape_id,route_id,coords,display_coords"),
               let rows = try? JSONDecoder().decode([Row].self, from: data) {
                if Self.cacheable(rows) { try? data.write(to: file) }
                await MainActor.run { self.apply(rows) }
            }
        }
        let stopsFresh = (try? stopsFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            .map { Date().timeIntervalSince($0) < 86_400 } ?? false
        if !(stopsFresh && stopsCache != nil) {
            if let s = await Self.get("gtfs_shape_stops", select: "shape_id,stop_sequence,platform_id"),
               let p = await Self.get("stop_platforms", select: "platform_id,lat,lon"),
               let stops = try? JSONDecoder().decode([StopRow].self, from: s),
               let plats = try? JSONDecoder().decode([PlatformRow].self, from: p), !stops.isEmpty {
                let c = StopsCache(stops: stops, platforms: plats)
                try? JSONEncoder().encode(c).write(to: stopsFile)
                await MainActor.run { self.stopsCache = c }
            }
        }
        await MainActor.run { self.applyStops() }
    }

    private static func get(_ table: String, select: String) async -> Data? {
        let req = TransitAPI.request(SupabaseConfig.url.appending(path: "rest/v1/" + table)
            .appending(queryItems: [.init(name: "select", value: select)]), timeout: 20)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    /// Un traseu pus direct (testele unitare; fără rețea), cu stațiile lui (m pe traseu), dacă vrem.
    func add(_ id: String, _ shape: RouteShape, route: String? = nil, stops: [Double]? = nil) {
        shapes[id] = shape
        if let route { routeOf[id] = route }
        if let stops { stopsAlong[id] = stops.sorted() }
    }

    /// Prima stație de pe traseu strict după `along` (m) – nil dacă nu mai e niciuna sau nu știm stațiile.
    func nextStop(_ shapeID: String, after along: Double) -> Double? {
        guard let s = stopsAlong[shapeID], !s.isEmpty else { return nil }
        var lo = 0, hi = s.count
        while lo < hi { let m = (lo + hi) / 2; if s[m] <= along { lo = m + 1 } else { hi = m } }
        return lo < s.count ? s[lo] : nil
    }

    func hasStops(_ shapeID: String) -> Bool { !(stopsAlong[shapeID]?.isEmpty ?? true) }

    private func apply(_ rows: [Row]) {
        var out: [String: RouteShape] = [:], routes: [String: String] = [:]
        for r in rows {
            if let c = r.display_coords ?? r.coords, c.count > 1 { out[r.shape_id] = RouteShape(lonLat: c) }
            if let rid = r.route_id { routes[r.shape_id] = rid }
        }
        shapes = out; routeOf = routes
        applyStops()
    }

    /// Peronul fiecărei stații proiectat pe traseul desenat, în ordinea stațiilor: „prima trecere după stația
    /// anterioară” (pe traseele în buclă o stradă poate fi parcursă de două ori). Peste 60 m de traseu → ignorată.
    private func applyStops() {
        guard let c = stopsCache, !shapes.isEmpty else { return }
        let plat = Dictionary(c.platforms.map { ($0.platform_id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [String: [Double]] = [:]
        for (sid, rows) in Dictionary(grouping: c.stops, by: \.shape_id) {
            guard let shape = shapes[sid] else { continue }
            var prev = 0.0, list: [Double] = []
            for r in rows.sorted(by: { $0.stop_sequence < $1.stop_sequence }) {
                guard let pid = r.platform_id, let p = plat[pid] else { continue }
                let pt = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)
                guard let a = shape.projectAhead(pt, from: max(0, prev - 30), maxDist: 60)
                        ?? shape.project(pt).flatMap({ $0.dist <= 60 ? $0.along : nil }) else { continue }
                list.append(a)
                prev = max(prev, a)
            }
            out[sid] = list.sorted()
        }
        stopsAlong = out
    }
}
