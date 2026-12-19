import Foundation
import Network
import NotiCore

/// Minimal HTTP/1.1 server bound strictly to 127.0.0.1 for receiving events and usage from `nh`.
/// Requires a per-install random token (`X-NotiHeader-Token`) and rejects browser `Origin` requests.
final class LocalHTTPServer: @unchecked Sendable {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "notiheader.http", qos: .userInitiated)
    private let onEvent: @Sendable (HookEnvelope) -> Void
    private let onUsage: @Sendable ([UsageRecord]) -> Void
    private let authToken: String
    private(set) var port: UInt16 = Paths.defaultPort

    init(
        authToken: String = LocalIPC.loadOrCreateToken(),
        onEvent: @escaping @Sendable (HookEnvelope) -> Void,
        onUsage: @escaping @Sendable ([UsageRecord]) -> Void
    ) {
        self.authToken = authToken
        self.onEvent = onEvent
        self.onUsage = onUsage
    }

    func start(preferredPort: UInt16 = Paths.defaultPort) {
        startListener(port: preferredPort, allowFallback: true)
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func startListener(port requestedPort: UInt16, allowFallback: Bool) {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = requestedPort == 0 ? .any : (NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)

        do {
            let l = try NWListener(using: params)
            l.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let actual = l.port?.rawValue {
                        self.port = actual
                        try? "\(actual)\n".write(to: Paths.portFile, atomically: true, encoding: .utf8)
                        Log.info("LocalHTTPServer listening on 127.0.0.1:\(actual)")
                    }
                case .failed(let err):
                    Log.info("LocalHTTPServer failed on port \(requestedPort): \(err)")
                    l.cancel()
                    if allowFallback && requestedPort != 0 {
                        self.startListener(port: 0, allowFallback: false)
                    }
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            self.listener = l
            l.start(queue: queue)
        } catch {
            Log.info("Failed to create NWListener: \(error)")
            if allowFallback && requestedPort != 0 {
                startListener(port: 0, allowFallback: false)
            }
        }
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        receiveLoop(conn: conn, buffer: Data())
    }

    private func receiveLoop(conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var acc = buffer
            if let data { acc.append(data) }
            if acc.count > LocalIPC.maxBodyBytes + 64 * 1024 {
                self.sendResponse(conn: conn, status: "413 Payload Too Large", body: "{\"error\":\"too large\"}")
                return
            }
            switch LocalIPC.parse(acc) {
            case .request(let parsed):
                self.dispatch(request: parsed, conn: conn)
                return
            case .invalid:
                self.sendResponse(conn: conn, status: "400 Bad Request", body: "{\"error\":\"invalid request\"}")
                return
            case .incomplete:
                if isComplete || error != nil {
                    self.sendResponse(conn: conn, status: "400 Bad Request", body: "{\"error\":\"incomplete\"}")
                    return
                }
                self.receiveLoop(conn: conn, buffer: acc)
            }
        }
    }

    private func dispatch(request: LocalIPC.Request, conn: NWConnection) {
        let isHealth = (request.method == "GET" && request.path == "/v1/health")
        switch LocalIPC.authorize(request, token: authToken, requireToken: !isHealth) {
        case .ok:
            break
        case .unauthorized:
            sendResponse(conn: conn, status: "401 Unauthorized", body: "{\"error\":\"unauthorized\"}")
            return
        case .forbidden(let reason):
            Log.info("LocalHTTPServer rejected request (\(request.method) \(request.path)): \(reason)")
            sendResponse(conn: conn, status: "403 Forbidden", body: "{\"error\":\"forbidden\"}")
            return
        }

        switch (request.method, request.path) {
        case ("GET", "/v1/health"):
            sendResponse(conn: conn, status: "200 OK", body: "{\"ok\":true}")

        case ("POST", "/v1/event"):
            do {
                let env = try JSONCoding.decoder.decode(HookEnvelope.self, from: request.body)
                if env.event == DoubaoNativeStop.event {
                    guard let raw = env.payload?.string(at:"helper_pid"), let pid = Int32(raw),
                          DoubaoStopOrigin.verify(pid, fingerprint:AppState.doubaoStopFingerprint) else {
                        Log.info("DoubaoOfficialStop rejected: desktop source not verified")
                        sendResponse(conn:conn,status:"403 Forbidden",body:"{\"error\":\"desktop origin unavailable\"}")
                        return
                    }
                }
                onEvent(env)
                sendResponse(conn: conn, status: "200 OK", body: "{\"ok\":true}")
            } catch {
                Log.info("Bad /v1/event payload: \(error)")
                sendResponse(conn: conn, status: "400 Bad Request", body: "{\"error\":\"invalid event\"}")
            }

        case ("POST", "/v1/usage"):
            if let arr = try? JSONCoding.decoder.decode([UsageRecord].self, from: request.body) {
                onUsage(arr)
                sendResponse(conn: conn, status: "200 OK", body: "{\"ok\":true,\"count\":\(arr.count)}")
            } else if let one = try? JSONCoding.decoder.decode(UsageRecord.self, from: request.body) {
                onUsage([one])
                sendResponse(conn: conn, status: "200 OK", body: "{\"ok\":true,\"count\":1}")
            } else {
                sendResponse(conn: conn, status: "400 Bad Request", body: "{\"error\":\"invalid usage\"}")
            }

        default:
            sendResponse(conn: conn, status: "404 Not Found", body: "{\"error\":\"not found\"}")
        }
    }

    private func sendResponse(conn: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var resp = Data(header.utf8)
        resp.append(bodyData)
        conn.send(content: resp, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }
}
