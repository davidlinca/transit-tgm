import Foundation
import CoreLocation

/// Macheta 3D a autobuzului + regulile anti-suprapunere – aceleași ca pe web (web/app.js).
enum BusModel {
    static let minZoom = 15.0
    static let maxScale = 2.2            // de departe, macheta e mărită ca să se vadă
    static let length = 12.0, halfWidth = 1.27, queueGap = 1.5

    /// ×2,2 la zoom 15 → ×1,15 de la zoom 17,5 (de aproape, aproape de mărimea reală → nu se mai calcă).
    static func scale(zoom: Double) -> Double { min(maxScale, max(1.15, maxScale - (zoom - minZoom) * 0.42)) }

    /// Contur local în metri: f = înainte, r = dreapta. Colțuri rotunjite, botul mai rotund decât spatele.
    static func roundedRect(fwd: Double, back: Double, hw: Double, rFront: Double, rBack: Double) -> [(Double, Double)] {
        var pts: [(Double, Double)] = []
        func arc(_ cf: Double, _ cr: Double, _ rad: Double, _ a0: Double) {
            for k in 0...4 { let a = a0 + Double(k) * .pi / 8; pts.append((cf + rad * cos(a), cr + rad * sin(a))) }
        }
        arc(fwd - rFront, hw - rFront, rFront, 0)
        arc(-back + rBack, hw - rBack, rBack, .pi / 2)
        arc(-back + rBack, -hw + rBack, rBack, .pi)
        arc(fwd - rFront, -hw + rFront, rFront, .pi * 1.5)
        pts.append(pts[0])
        return pts
    }

    struct Part { let shape: [(Double, Double)]; let base: Double; let top: Double; let color: String? }  // nil = culoarea liniei
    static let body = roundedRect(fwd: 6, back: 6, hw: 1.27, rFront: 0.7, rBack: 0.35)
    static let parts: [Part] = [
        Part(shape: roundedRect(fwd: 5.6, back: 5.6, hw: 1.12, rFront: 0.5, rBack: 0.3), base: 0, top: 0.42, color: "#111827"), // roți / fustă
        Part(shape: body, base: 0.42, top: 1.3, color: nil),                                                                    // caroseria
        Part(shape: body, base: 1.3, top: 1.42, color: "#F8FAFC"),                                                              // brâu alb
        Part(shape: roundedRect(fwd: 5.9, back: 5.92, hw: 1.2, rFront: 0.62, rBack: 0.3), base: 1.42, top: 2.4, color: "#2B3A4C"), // geamuri
        Part(shape: body, base: 2.4, top: 2.82, color: "#F8FAFC"),                                                              // acoperiș
        Part(shape: roundedRect(fwd: 1.2, back: 2.4, hw: 0.62, rFront: 0.2, rBack: 0.2), base: 2.82, top: 3.12, color: "#CBD5E1"), // aer condiționat
    ]
    static let shadow = roundedRect(fwd: 6.5, back: 6.3, hw: 1.6, rFront: 1, rBack: 0.8)

    /// Conturul rotit după direcția de mers și mutat la poziție.
    static func place(_ local: [(Double, Double)], at c: CLLocationCoordinate2D, bearing: Double, scale k: Double) -> [CLLocationCoordinate2D] {
        let mLon = 111_320 * cos(c.latitude * .pi / 180), b = bearing * .pi / 180
        let fx = sin(b), fy = cos(b), rx = cos(b), ry = -sin(b)
        return local.map { f, r in
            CLLocationCoordinate2D(latitude: c.latitude + k * (f * fy + r * ry) / 111_320,
                                   longitude: c.longitude + k * (f * fx + r * rx) / mLon)
        }
    }

    // MARK: - Anti-suprapunere (doar afișare)
    struct Item { let id: String; let x: Double; let y: Double; let fx: Double; let fy: Double; var ox = 0.0; var oy = 0.0 }

    /// 1) banda din dreapta (sensurile opuse se despart); 2) același sens prea aproape → cel din spate stă la coadă
    /// (ordinea din GPS); 3) sens opus încă atins → se dau în lături; 4) intersecție → se depărtează puțin.
    static func declutter(_ input: [Item], scale s: Double) -> [Item] {
        var items = input
        let L = length * s, W2 = 2 * halfWidth * s + 0.4 * s, lane = (halfWidth + 0.25) * s, keep = L + queueGap * s
        for i in items.indices { items[i].ox = items[i].fy * lane; items[i].oy = -items[i].fx * lane }
        for _ in 0..<8 {
            var moved = false
            for i in items.indices { for j in items.indices where j > i {
                let a = items[i], c = items[j]
                let dx = c.x + c.ox - a.x - a.ox, dy = c.y + c.oy - a.y - a.oy
                if abs(dx) > keep || abs(dy) > keep { continue }
                let dot = a.fx * c.fx + a.fy * c.fy
                let sx = dot >= 0 ? c.fx : -c.fx, sy = dot >= 0 ? c.fy : -c.fy
                let n = max(hypot(a.fx + sx, a.fy + sy), 1e-6), ux = (a.fx + sx) / n, uy = (a.fy + sy) / n
                let along = dx * ux + dy * uy, side = dy * ux - dx * uy
                if abs(dot) < 0.5 {
                    let d = max(hypot(dx, dy), 0.01), need = 0.55 * L - d
                    guard need > 0 else { continue }
                    items[i].ox -= dx / d * need / 2; items[i].oy -= dy / d * need / 2
                    items[j].ox += dx / d * need / 2; items[j].oy += dy / d * need / 2; moved = true
                } else if abs(side) >= W2 || abs(along) >= (dot > 0 ? keep : L) - 0.01 {
                    continue
                } else if dot > 0 {
                    let aheadC = (c.x - a.x) * ux + (c.y - a.y) * uy >= 0
                    let need = aheadC ? keep - along : keep + along
                    guard need > 0.01 else { continue }
                    let r = aheadC ? i : j
                    items[r].ox -= ux * need; items[r].oy -= uy * need; moved = true
                } else {
                    let need = (W2 - abs(side)) / 2, sg = side >= 0 ? 1.0 : -1.0, px = -uy * sg, py = ux * sg
                    items[i].ox -= px * need; items[i].oy -= py * need
                    items[j].ox += px * need; items[j].oy += py * need; moved = true
                }
            } }
            if !moved { break }
        }
        return items
    }
}
