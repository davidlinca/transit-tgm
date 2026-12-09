import Foundation
import CoreLocation

/// Traseul unei linii (din `gtfs_shapes`, varianta aliniată la axa străzilor). Distanțe în metri, plan local.
struct RouteShape {
    let coords: [CLLocationCoordinate2D]
    let cum: [Double]          // distanța cumulată până la fiecare punct
    let kx: Double, ky: Double // metri pe grad (lon, lat)
    var length: Double { cum.last ?? 0 }

    init(lonLat: [[Double]]) {
        coords = lonLat.compactMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) : nil }
        let lat0 = coords.isEmpty ? 46.54 : coords[coords.count / 2].latitude
        ky = 111_320; kx = 111_320 * cos(lat0 * .pi / 180)
        var c: [Double] = [0]
        for i in coords.indices.dropFirst() {
            c.append(c[i - 1] + hypot((coords[i].longitude - coords[i - 1].longitude) * kx, (coords[i].latitude - coords[i - 1].latitude) * ky))
        }
        cum = c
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

    func shapes(forRoute id: String) -> [RouteShape] { routeOf.compactMap { $0.value == id ? shapes[$0.key] : nil } }
    private let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "shapes-v2.json")

    private struct Row: Decodable { let shape_id: String; let route_id: String?; let coords: [[Double]]?; let display_coords: [[Double]]? }

    func load() async {
        if let data = try? Data(contentsOf: file), let rows = try? JSONDecoder().decode([Row].self, from: data) { apply(rows) }
        let fresh = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            .map { Date().timeIntervalSince($0) < 86_400 } ?? false
        if fresh && !shapes.isEmpty { return }
        var req = URLRequest(url: Config.supabaseURL.appending(path: "rest/v1/gtfs_shapes")
            .appending(queryItems: [.init(name: "select", value: "shape_id,route_id,coords,display_coords")]))
        req.setValue(Config.supabaseKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(Config.supabaseKey)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let rows = try? JSONDecoder().decode([Row].self, from: data) else { return }
        try? data.write(to: file)
        apply(rows)
    }

    /// Un traseu pus direct (testele unitare; fără rețea).
    func add(_ id: String, _ shape: RouteShape, route: String? = nil) {
        shapes[id] = shape
        if let route { routeOf[id] = route }
    }

    private func apply(_ rows: [Row]) {
        var out: [String: RouteShape] = [:], routes: [String: String] = [:]
        for r in rows {
            if let c = r.display_coords ?? r.coords, c.count > 1 { out[r.shape_id] = RouteShape(lonLat: c) }
            if let rid = r.route_id { routes[r.shape_id] = rid }
        }
        shapes = out; routeOf = routes
    }
}
