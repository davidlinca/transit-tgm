import Foundation
import ActivityKit

/// Live Activity: autobuzul tău, până la stația ta – pe ecranul de blocare și în Dynamic Island (ca la Uber când vine
/// mașina). Pornită doar de tine, din pagina autobuzului („Arată pe ecranul de blocare”).
///
/// Fără notificări push (încă): aplicația actualizează estimarea cât e deschisă; între timp, numărătoarea inversă
/// (`Text(timerInterval:)`) merge singură, iar după `staleDate` activitatea spune că estimarea e veche.
struct BusTripAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Când ajunge autobuzul în stația ta (estimarea de acum).
        var arrival: Date
        /// gps · estimat · orar – sursa e mereu vizibilă.
        var source: String
        /// Cât mai are de mers până la stația ta (m), dacă știm (doar live).
        var remaining: Int?
        var phase: Phase
        var updatedAt: Date

        enum Phase: String, Codable, Hashable { case coming, arriving, atStop, passed }
    }

    var vehicleID: String
    var line: String
    var lineColor: String     // #RRGGBB
    var lineText: String      // #RRGGBB
    var headsign: String
    var stopName: String
    var platformID: String
    /// Când a pornit (bara de progres merge de aici până la sosire, desenată de sistem – fără actualizări).
    var startedAt: Date
}

extension BusTripAttributes.ContentState {
    /// Faza după distanța rămasă și minute (aceleași reguli ca în liste: „în stație” ≤ 30 m, „acum” ≤ 150 m și ≤ 60 s).
    static func phase(arrival: Date, source: String, remaining: Int?, now: Date = Date()) -> Phase {
        if source == "gps", let m = remaining {
            if m <= 30 { return .atStop }
            if m <= 150 && arrival.timeIntervalSince(now) <= 60 { return .arriving }
        }
        return .coming
    }
}
