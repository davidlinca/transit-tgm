import Foundation

/// Push în loc de polling (principiul Uber RAMEN): Supabase Realtime prin websocket, fără SDK.
/// Ascultăm schimbările din `vehicles_latest` (poziția nouă a fiecărui autobuz, la ~10 s). Heartbeat la 25 s;
/// dacă 35 s nu vine nimic (nici heartbeat), reconectăm. Starea `isLive` spune magazinului dacă poate opri polling-ul.
final class RealtimeClient: NSObject, URLSessionWebSocketDelegate {
    struct Position { let id: String; let lat: Double; let lon: Double; let gpsTime: Date }

    var onPosition: ((Position) -> Void)?
    var onStatus: ((Bool) -> Void)?
    private(set) var isLive = false { didSet { if isLive != oldValue { let v = isLive; DispatchQueue.main.async { self.onStatus?(v) } } } }

    private var session: URLSession!
    private var socket: URLSessionWebSocketTask?
    private var ref = 0
    private var heartbeat: Timer?
    private var lastMessage = Date()
    private var running = false

    override init() {
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: OperationQueue())
    }

    func start() {
        guard !running else { return }
        running = true
        connect()
    }

    func stop() {
        running = false
        heartbeat?.invalidate(); heartbeat = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        isLive = false
    }

    private func connect() {
        guard running else { return }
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
            let t = Timer(timeInterval: 25, repeats: true) { [weak self] _ in self?.beat() }
            t.tolerance = 2
            RunLoop.main.add(t, forMode: .common)
            self.heartbeat = t
        }
    }

    private func beat() {
        guard running else { return }
        if Date().timeIntervalSince(lastMessage) > 35 { reconnect(); return }
        send(["topic": "phoenix", "event": "heartbeat", "payload": [String: String]()])
    }

    private func reconnect() {
        isLive = false
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.connect() }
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
            }
        case "phx_error", "phx_close":
            reconnect()
        case "postgres_changes":
            guard let rec = (payload?["data"] as? [String: Any])?["record"] as? [String: Any],
                  let id = rec["vehicle_id"] as? String,
                  let lat = (rec["lat"] as? NSNumber)?.doubleValue, let lon = (rec["lon"] as? NSNumber)?.doubleValue,
                  let ts = rec["gps_ts"] as? String, let t = Self.parseDate(ts) else { return }
            let p = Position(id: id, lat: lat, lon: lon, gpsTime: t)
            DispatchQueue.main.async { self.onPosition?(p) }
        default: break
        }
    }

    /// Realtime trimite datele ca text Postgres („2026-12-08 18:12:20.123+00”) sau ISO; le acceptăm pe amândouă.
    static func parseDate(_ s: String) -> Date? {
        var x = s.replacingOccurrences(of: " ", with: "T")
        if let r = x.range(of: #"[+-]\d{2}$"#, options: .regularExpression) { x.replaceSubrange(r, with: String(x[r]) + ":00") }
        x = x.replacingOccurrences(of: #"\.(\d{3})\d+"#, with: ".$1", options: .regularExpression)   // microsecunde → milisecunde
        let f1 = ISO8601DateFormatter(); f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let f2 = ISO8601DateFormatter(); f2.formatOptions = [.withInternetDateTime]
        return f1.date(from: x) ?? f2.date(from: x)
    }
}
