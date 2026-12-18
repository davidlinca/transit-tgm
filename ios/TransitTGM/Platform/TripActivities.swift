import ActivityKit
import Foundation
import Observation

/// Live Activity „autobuzul meu” (ecranul de blocare + Dynamic Island): pornită doar la cererea ta, din pagina
/// autobuzului urmărit până la stația ta. Cât e aplicația deschisă, estimarea se actualizează la fiecare reîncărcare;
/// între timp minutele scad singure (numărătoare inversă desenată de sistem), iar după ora estimată + 2 min
/// sistemul o arată ca „veche”. Se încheie singură când autobuzul a ajuns sau a trecut de stația ta.
@Observable
final class TripActivities {
    private(set) var current: Activity<BusTripAttributes>?

    /// După o repornire a aplicației, activitatea pornită înainte rămâne a noastră (o actualizăm și o putem opri).
    init() { current = Activity<BusTripAttributes>.activities.first { $0.activityState == .active } }

    /// Utilizatorul a permis Live Activities (Setări → Transit TGM).
    var available: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }
    func isRunning(for vehicleID: String) -> Bool {
        guard let a = current, a.activityState == .active else { return false }
        return a.attributes.vehicleID == vehicleID
    }

    func start(vehicle v: Vehicle, stop: Platform, arrival: Date, source: String, remaining: Int?) {
        end(immediately: true)
        let attrs = BusTripAttributes(vehicleID: v.vehicle_id, line: v.label, lineColor: v.route_color ?? "#0F766E",
                                      lineText: v.route_text_color ?? "#FFFFFF", headsign: v.headsign ?? "",
                                      stopName: stop.name, platformID: stop.platform_id, startedAt: Date())
        let state = BusTripAttributes.ContentState(arrival: arrival, source: source, remaining: remaining,
                                                   phase: BusTripAttributes.ContentState.phase(arrival: arrival, source: source, remaining: remaining),
                                                   updatedAt: Date())
        current = try? Activity.request(attributes: attrs, content: .init(state: state, staleDate: arrival.addingTimeInterval(120)), pushType: nil)
    }

    /// Ce face activitatea când se schimbă urmărirea din aplicație. Activitatea de pe ecranul de blocare ESTE urmărirea
    /// (autobuzul ăsta, spre stația asta) – David, 18 dec: „dacă nu mai vreau să urmăresc autobuzul, activitatea nu ar
    /// trebui să mai apară”. Până atunci, închiderea paginii autobuzului o lăsa pe ecran până se învechea.
    enum Outcome: Equatable { case update, endNow, passed }
    static func outcome(activityVehicle: String, activityStop: String, vehicleID: String?, followStop: String?) -> Outcome {
        guard vehicleID == activityVehicle else { return .endNow }       // pagina autobuzului închisă / alt autobuz
        guard let s = followStop else { return .passed }                 // urmărirea s-a oprit singură: a trecut de stație
        return s == activityStop ? .update : .endNow                     // altă stație aleasă: activitatea era pentru cealaltă
    }

    /// Din aplicație: estimarea nouă pentru stația ta; urmărirea oprită → activitatea pleacă de pe ecran.
    func update(follow: AppState.FollowStop?, vehicleID: String?, remaining: Int?) {
        guard let a = current, a.activityState == .active else { return }
        switch Self.outcome(activityVehicle: a.attributes.vehicleID, activityStop: a.attributes.platformID,
                            vehicleID: vehicleID, followStop: follow?.platform.platform_id) {
        case .endNow:
            end(immediately: true)
            return
        case .passed:
            // autobuzul a trecut de stația ta: o lăsăm un minut, cu „a trecut”, apoi pleacă singură
            let st = BusTripAttributes.ContentState(arrival: Date(), source: a.content.state.source, remaining: 0, phase: .passed, updatedAt: Date())
            Task { await a.end(ActivityContent(state: st, staleDate: nil), dismissalPolicy: .after(Date().addingTimeInterval(60))) }
            current = nil
            return
        case .update:
            break
        }
        guard let fs = follow, let arrival = fs.arrival else { return }
        let source = fs.source ?? "orar"
        let phase = BusTripAttributes.ContentState.phase(arrival: arrival, source: source, remaining: remaining)
        let st = BusTripAttributes.ContentState(arrival: arrival, source: source, remaining: remaining, phase: phase, updatedAt: Date())
        guard Self.significant(st, since: a.content.state) else { return }
        Task {
            await a.update(ActivityContent(state: st, staleDate: arrival.addingTimeInterval(120)))
            if phase == .atStop { await a.end(ActivityContent(state: st, staleDate: nil), dismissalPolicy: .after(Date().addingTimeInterval(120))) }
        }
        if phase == .atStop { current = nil }
    }

    /// Actualizăm doar când se schimbă ceva ce se vede (faza, sursa, ora cu ≥ 20 s, distanța cu ≥ 150 m) – fiecare
    /// actualizare redesenează ecranul de blocare; minutele și bara merg oricum singure între actualizări.
    static func significant(_ new: BusTripAttributes.ContentState, since old: BusTripAttributes.ContentState) -> Bool {
        if new.phase != old.phase || new.source != old.source { return true }
        if abs(new.arrival.timeIntervalSince(old.arrival)) >= 20 { return true }
        switch (new.remaining, old.remaining) {
        case let (n?, o?): return abs(n - o) >= 150
        case (nil, nil): return false
        default: return true
        }
    }

    func end(immediately: Bool = false) {
        guard let a = current else { return }
        current = nil
        Task { await a.end(nil, dismissalPolicy: immediately ? .immediate : .default) }
    }
}
