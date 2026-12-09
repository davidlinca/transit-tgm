import Foundation
import Network

/// Push în loc de polling (principiul Uber RAMEN): Supabase Realtime prin websocket, fără SDK.
/// Ascultăm schimbările din `vehicles_latest` (poziția nouă a fiecărui autobuz, la ~10 s).
/// Ca la RAMEN (9 dec, după blogul Uber: heartbeat la 4–5 s, reconectare după 7 s de liniște, revenire treptată):
/// - heartbeat la 10 s (răspunsul serverului ține legătura „vie” și noaptea, când sunt puține autobuze);
/// - 15 s fără niciun mesaj = legătură moartă → reconectare (înainte: 35 s cu poziții vechi pe ecran);
/// - reconectare cu pauze crescătoare 1, 2, 4, 8, 16, 30 s + o mică abatere aleatoare (nu toți odată);
/// - rețeaua telefonului urmărită (NWPathMonitor): fără rețea nu încercăm degeaba; când revine, reconectăm imediat.
final class RealtimeClient: NSObject, URLSessionWebSocketDelegate {
    struct Position { let id: String; let lat: Double; let lon: Double; let gpsTime: Date }

    var onPosition: ((Position) -> Void)?
    var onStatus: ((Bool) -> Void)?
    private(set) var isLive = false { didSet { if isLive != oldValue { onStatus?(isLive) } } }

    private var session: URLSession!
    private var socket: URLSessionWebSocketTask?
    private var ref = 0
    private var heartbeat: Timer?
    private var lastMessage = Date()
    private var running = false
    private var reconnecting = false
    private var attempt = 0
    private let path = NWPathMonitor()
    private var online = true
    /// Rețeaua a revenit (după o pauză): magazinul reia imediat lista completă.
    var onNetworkBack: (() -> Void)?

    override init() {
        super.init()
        // Audit 9 dec: totul pe firul principal (înainte, răspunsurile veneau pe alt fir și atingeau aceleași
        // variabile ca start/stop → curse de date). Mesajele sunt mici, parsarea lor e neglijabilă.
        session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        path.pathUpdateHandler = { [weak self] p in
            DispatchQueue.main.async { self?.networkChanged(p.status == .satisfied) }
        }
        path.start(queue: DispatchQueue(label: "tgm.net"))
    }

    private func networkChanged(_ up: Bool) {
        guard up != online else { return }
        online = up
        guard running else { return }
        if up {
            attempt = 0
            socket?.cancel(with: .goingAway, reason: nil); socket = nil
            reconnecting = false
            connect()
            onNetworkBack?()
        } else {
            isLive = false
        }
    }

    func start() {
        guard !running else { return }
        running = true
        attempt = 0
        connect()
    }

    func stop() {
        running = false
        heartbeat?.invalidate(); heartbeat = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        isLive = false
    }

    private func connect() {
        reconnecting = false
        guard running, online else { return }
        var c = URLComponents(url: Config.supabaseURL.appending(path: "realtime/v1/websocket"), resolvingAgainstBaseURL: false)!
        c.scheme = "wss"
        c.queryItems = [.init(name: "apikey", value: Config.supabaseKey), .init(name: "vsn", value: "1.0.0")]
        let s = session.webSocketTask(with: c.url!)
        socket = s
        s.resume()
        receive(s)
        let changes: [[String: Any]] = [["event": "*", "schema": "public", "table": "vehicles_latest"]]
        let config: [String: Any] = ["broadcast": ["ack": false, "self": false] as [String: Any],
                                     "presence": ["key": ""] as [String: Any],
                                     "private": false, "postgres_changes": changes]
        let payload: [String: Any] = ["config": config, "access_token": Config.supabaseKey]
        send(["topic": "realtime:vehicles", "event": "phx_join", "join_ref": "1", "payload": payload])
        lastMessage = Date()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.heartbeat?.invalidate()
            let t = Timer(timeInterval: 10, repeats: true) { [weak self] _ in self?.beat() }
            t.tolerance = 1
            RunLoop.main.add(t, forMode: .common)
            self.heartbeat = t
        }
    }

    private func beat() {
        guard running else { return }
        if Date().timeIntervalSince(lastMessage) > 15 { reconnect(); return }
        send(["topic": "phoenix", "event": "heartbeat", "payload": [String: String]()])
    }

    /// O singură reconectare odată (înainte, o eroare + un „phx_close” deschideau două conexiuni, una rămânea agățată).
    private func reconnect() {
        isLive = false
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        guard running, online, !reconnecting else { return }
        reconnecting = true
        let delay = min(30, pow(2, Double(attempt))) * Double.random(in: 0.8...1.2)   // 1, 2, 4 … 30 s
        attempt += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.connect() }
    }

    private func send(_ obj: [String: Any]) {
        ref += 1
        var m = obj; m["ref"] = String(ref)
        guard let data = try? JSONSerialization.data(withJSONObject: m), let text = String(data: data, encoding: .utf8) else { return }
        socket?.send(.string(text)) { _ in }
    }

    private func receive(_ s: URLSessionWebSocketTask) {
        s.receive { [weak self] result in
            guard let self, s === self.socket else { return }
            switch result {
            case .failure:
                self.reconnect()
            case .success(let msg):
                self.lastMessage = Date()
                if case .string(let text) = msg { self.handle(text) }
                self.receive(s)
            }
        }
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = obj["event"] as? String else { return }
        let payload = obj["payload"] as? [String: Any]
        switch event {
        case "phx_reply":
            if obj["topic"] as? String == "realtime:vehicles" {
                isLive = (payload?["status"] as? String) == "ok"
                if isLive { attempt = 0 }
            }
        case "phx_error", "phx_close":
            reconnect()
        case "postgres_changes":
            guard let rec = (payload?["data"] as? [String: Any])?["record"] as? [String: Any],
                  let id = rec["vehicle_id"] as? String,
                  let lat = (rec["lat"] as? NSNumber)?.doubleValue, let lon = (rec["lon"] as? NSNumber)?.doubleValue,
                  let ts = rec["gps_ts"] as? String, let t = Self.parseDate(ts) else { return }
            onPosition?(Position(id: id, lat: lat, lon: lon, gpsTime: t))
        default: break
        }
    }

    /// Realtime trimite datele ca text Postgres („2026-12-08 18:12:20.123+00”) sau ISO; le acceptăm pe amândouă.
    /// Audit 9 dec: formatoarele se creează o singură dată (înainte: două la FIECARE dată citită – sute pe minut).
    static func parseDate(_ s: String) -> Date? {
        var x = s.replacingOccurrences(of: " ", with: "T")
        if let r = x.range(of: #"[+-]\d{2}$"#, options: .regularExpression) { x.replaceSubrange(r, with: String(x[r]) + ":00") }
        x = x.replacingOccurrences(of: #"\.(\d{3})\d+"#, with: ".$1", options: .regularExpression)   // microsecunde → milisecunde
        return isoFrac.date(from: x) ?? iso.date(from: x)
    }
    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
}
