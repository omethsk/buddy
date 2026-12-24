import Foundation
import Network
import IOKit.pwr_mgt

/// Lets the Buddy Android app talk to Buddy from another device.
/// Only answers on the home network or Tailscale, and only to devices paired with the code shown in Settings.
@Observable @MainActor
final class RemoteServer {
    static let port: UInt16 = 8787
    static let apkDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Buddy")
    private static let tokensKey = "remoteDevices"
    private static let enabledKey = "remoteEnabled"

    struct Device: Codable, Identifiable, Equatable { var id: String { token }; let token: String; let name: String; var lastSeen: Date }

    private(set) var running = false
    private(set) var pairingCode = RemoteServer.newCode()
    private(set) var devices: [Device] = []
    private(set) var problem: String?
    var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: Self.enabledKey); enabled ? start() : stop() } }

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private weak var assistant: Assistant?
    @ObservationIgnored private var awake: IOPMAssertionID = 0
    @ObservationIgnored private var powerObserver: NSObjectProtocol?

    init() {
        enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        if let d = UserDefaults.standard.data(forKey: Self.tokensKey), let list = try? JSONDecoder().decode([Device].self, from: d) { devices = list }
    }

    func attach(_ assistant: Assistant) { self.assistant = assistant; if enabled { start() } }

    static func newCode() -> String { String(format: "%06d", Int.random(in: 0...999_999)) }
    func newPairingCode() { pairingCode = Self.newCode() }
    func remove(_ device: Device) { devices.removeAll { $0 == device }; saveDevices() }
    private func saveDevices() { UserDefaults.standard.set(try? JSONEncoder().encode(devices), forKey: Self.tokensKey) }

    /// Addresses the phone can use, e.g. the Tailscale one (100.x) and the Wi-Fi one.
    var addresses: [String] {
        var out: [String] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return out }
        defer { freeifaddrs(ifap) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            if Self.isPrivate(ip), !ip.hasPrefix("127.") { out.append(ip) }
        }
        return out.sorted { $0.hasPrefix("100.") && !$1.hasPrefix("100.") }
    }

    static func isPrivate(_ ip: String) -> Bool {
        let ip = ip.replacingOccurrences(of: "::ffff:", with: "")
        if ip == "::1" || ip.hasPrefix("fe80") || ip.lowercased().hasPrefix("fd7a:115c") { return true }
        let p = ip.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1]))
            || (p[0] == 100 && (64...127).contains(p[1]))   // Tailscale
    }

    private func start() {
        guard listener == nil else { return }
        do {
            let l = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: Self.port)!)
            // Announce on the home Wi-Fi so the phone can find the Mac if its address changes.
            l.service = NWListener.Service(name: Host.current().localizedName ?? "Buddy", type: "_buddy._tcp")
            l.newConnectionHandler = { [weak self] c in Task { @MainActor in self?.accept(c) } }
            l.stateUpdateHandler = { [weak self] s in Task { @MainActor in
                switch s {
                case .ready: self?.running = true; self?.problem = nil
                case .failed(let e): self?.running = false; self?.problem = "Couldn't start: \(e.localizedDescription)"; self?.listener = nil
                default: break
                }
            } }
            l.start(queue: .main)
            listener = l
            LidMode.shared.active = true
            if powerObserver == nil {
                powerObserver = NotificationCenter.default.addObserver(forName: .powerChanged, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.updateAwake() }
                }
            }
            updateAwake()
        } catch { problem = "Couldn't start: \(error.localizedDescription)" }
    }

    private func stop() {
        listener?.cancel(); listener = nil; running = false
        LidMode.shared.active = false
        updateAwake()
    }

    /// On the charger, stay awake so the phone can reach Buddy. On battery, let the Mac sleep as normal.
    private func updateAwake() {
        let want = listener != nil && PowerSaver.onCharger
        if want, awake == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "Buddy remote access" as CFString, &awake)
        } else if !want, awake != 0 { IOPMAssertionRelease(awake); awake = 0 }
    }

    // MARK: HTTP

    struct Request { let method: String; let path: String; let query: [String: String]; let headers: [String: String]; let body: Data }

    /// Small access log for troubleshooting the phone link (~/Library/Logs/Buddy-phone.log, kept short).
    static func log(_ line: String) {
        let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/Buddy-phone.log")
        let stamp = Date().formatted(date: .omitted, time: .standard)
        var old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if old.count > 200_000 { old = String(old.suffix(100_000)) }
        try? (old + stamp + " " + line + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func accept(_ c: NWConnection) {
        Self.log("connect \(c.endpoint)")
        if case .hostPort(let host, _) = c.endpoint, !Self.isPrivate("\(host)".components(separatedBy: "%").first ?? "") {
            c.cancel(); return
        }
        c.start(queue: .main)
        receive(c, buffer: Data())
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
            Task { @MainActor in
                guard let self else { return }
                var buf = buffer; if let data { buf.append(data) }
                if let req = Self.parse(buf) { self.respond(c, to: req); return }
                if done || err != nil || buf.count > 4 << 20 { c.cancel(); return }
                self.receive(c, buffer: buf)
            }
        }
    }

    static func parse(_ data: Data) -> Request? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = head.first?.split(separator: " ") ?? []
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in head.dropFirst() { if let i = line.firstIndex(of: ":") {
            headers[line[..<i].lowercased()] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let body = data[end.upperBound...]
        guard body.count >= length else { return nil }
        let comps = URLComponents(string: String(first[1]))
        var q: [String: String] = [:]
        comps?.queryItems?.forEach { q[$0.name] = $0.value ?? "" }
        return Request(method: String(first[0]), path: comps?.path ?? "/", query: q, headers: headers, body: Data(body.prefix(length)))
    }

    private func send(_ c: NWConnection, _ status: Int, json: Any? = nil, data: Data? = nil, type: String = "application/json", name: String? = nil) {
        let body = data ?? (json.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data())
        Self.log("  -> \(status) \(body.count)b")
        var head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if let name { head += "Content-Disposition: attachment; filename=\"\(name.replacingOccurrences(of: "\"", with: ""))\"\r\n" }
        var out = Data((head + "\r\n").utf8); out.append(body)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }

    private func respond(_ c: NWConnection, to r: Request) {
        Self.log("\(c.endpoint) \(r.method) \(r.path)")
        let body = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:]
        if r.method == "POST", r.path == "/pair" {
            guard (body["code"] as? String) == pairingCode else { return send(c, 403, json: ["error": "Wrong code"]) }
            let token = UUID().uuidString + UUID().uuidString
            devices.append(Device(token: token, name: (body["name"] as? String) ?? "Phone", lastSeen: Date()))
            saveDevices(); newPairingCode()
            return send(c, 200, json: ["token": token, "mac": Host.current().localizedName ?? "Mac"])
        }
        let token = r.headers["authorization"]?.replacingOccurrences(of: "Bearer ", with: "") ?? ""
        guard !token.isEmpty, let i = devices.firstIndex(where: { $0.token == token }) else { return send(c, 401, json: ["error": "Not paired"]) }
        if Date().timeIntervalSince(devices[i].lastSeen) > 60 { devices[i].lastSeen = Date(); saveDevices() }
        guard let assistant else { return send(c, 503, json: ["error": "Buddy isn't ready"]) }

        switch (r.method, r.path) {
        case ("GET", "/state"):
            let turns = assistant.turns.suffix(60).map { t -> [String: Any] in
                var d: [String: Any] = ["id": t.id.uuidString, "fromUser": t.fromUser, "text": t.text, "choices": t.choices]
                if let n = t.note { d["note"] = n }
                if let f = t.file { d["file"] = f.lastPathComponent }
                return d
            }
            send(c, 200, json: ["busy": assistant.busy, "status": assistant.status ?? "", "turns": turns])
        case ("POST", "/ask"):
            guard let text = body["text"] as? String, !text.isEmpty else { return send(c, 400, json: ["error": "Empty"]) }
            if assistant.busy { return send(c, 409, json: ["error": "Buddy is still working on the last one"]) }
            assistant.fromPhone = true
            assistant.ask(text)
            send(c, 200, json: ["ok": true])
        case ("POST", "/tts"):
            guard let text = body["text"] as? String, !text.isEmpty else { return send(c, 400, json: ["error": "Empty"]) }
            Task {
                if let wav = await NeuralVoice.shared.audio(text) { send(c, 200, data: wav, type: "audio/wav") }
                else { send(c, 503, json: ["error": "Mac voice isn't available"]) }
            }
        case ("GET", "/update"):
            // The newest phone app, published by BuddyPhone/publish.sh next to Buddy.apk.
            let info = Self.apkDir.appendingPathComponent("Buddy.apk.json")
            guard let d = try? Data(contentsOf: info), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                return send(c, 200, json: ["versionCode": 0])
            }
            send(c, 200, json: j)
        case ("GET", "/apk"):
            guard let data = try? Data(contentsOf: Self.apkDir.appendingPathComponent("Buddy.apk")) else { return send(c, 404, json: ["error": "No app build"]) }
            send(c, 200, data: data, type: "application/vnd.android.package-archive", name: "Buddy.apk")
        case ("GET", "/file"):
            guard let id = r.query["id"].flatMap(UUID.init), let t = assistant.turns.first(where: { $0.id == id }), let url = t.file,
                  let data = try? Data(contentsOf: url) else { return send(c, 404, json: ["error": "File not found"]) }
            send(c, 200, data: data, type: "application/octet-stream", name: url.lastPathComponent)
        default:
            send(c, 404, json: ["error": "Unknown"])
        }
    }
}
