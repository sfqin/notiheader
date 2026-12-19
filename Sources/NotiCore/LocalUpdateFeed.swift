import Darwin
import Foundation
import Network

/// Serves only the same-user, already signed update channel. Sparkle independently
/// verifies the feed and archive; this transport does not handle any signing secrets.
public final class LocalUpdateFeed: @unchecked Sendable {
    public enum Startup: Equatable, Sendable {
        case ready
        case unavailable
        case portOccupied
        case timedOut
    }

    public static let port: UInt16 = 18745
    private static let maximumHeader = 16 * 1024
    private static let maximumAssetSize = 128 * 1024 * 1024
    private let folder: URL
    private let port: UInt16
    private let queue = DispatchQueue(label: "io.notiheader.update-feed")
    // Listener, connection set and callbacks are exclusively accessed on queue.
    private var listener: NWListener?
    private var ready = false
    private var callbacks: [@Sendable (Startup) -> Void] = []
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    public init(folder: URL, port: UInt16 = LocalUpdateFeed.port) {
        self.folder = folder
        self.port = port
    }

    public func prepare(_ completion: @escaping @Sendable (Startup) -> Void) {
        queue.async { [self] in
            if ready { completion(.ready); return }
            callbacks.append(completion)
            guard listener == nil else { return }
            guard let endpoint = NWEndpoint.Port(rawValue: port), let directory = openFolder() else {
                finish(.unavailable); return
            }
            close(directory)
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpoint)
            do {
                let candidate = try NWListener(using: params)
                listener = candidate
                candidate.stateUpdateHandler = { [weak self, weak candidate] state in
                    guard let self, let candidate, self.listener === candidate else { return }
                    switch state {
                    case .ready:
                        guard candidate.port?.rawValue == self.port else { self.shutdown(.unavailable); return }
                        self.ready = true
                        self.finish(.ready)
                    case .failed(let error):
                        self.shutdown(error == .posix(.EADDRINUSE) ? .portOccupied : .unavailable)
                    case .cancelled:
                        self.shutdown(.unavailable)
                    default:
                        break
                    }
                }
                candidate.newConnectionHandler = { [weak self] connection in
                    guard let self, self.ready, self.connections.count < 12 else { connection.cancel(); return }
                    let id = ObjectIdentifier(connection)
                    self.connections[id] = connection
                    connection.start(queue: self.queue)
                    self.receive(connection, buffer: Data())
                    self.queue.asyncAfter(deadline: .now() + 15) { [weak self, weak connection] in
                        guard let self, let connection, self.connections[id] === connection else { return }
                        self.closeConnection(connection)
                    }
                }
                candidate.start(queue: queue)
                queue.asyncAfter(deadline: .now() + 3) { [weak self, weak candidate] in
                    guard let self, let candidate, self.listener === candidate, !self.ready else { return }
                    self.shutdown(.timedOut)
                }
            } catch let error as NWError {
                finish(error == .posix(.EADDRINUSE) ? .portOccupied : .unavailable)
            } catch {
                finish(.unavailable)
            }
        }
    }

    public func stop(_ completion: @escaping @Sendable () -> Void = {}) {
        queue.async { [self] in
            shutdown(.unavailable)
            completion()
        }
    }

    private func finish(_ result: Startup) {
        let waiting = callbacks
        callbacks.removeAll()
        waiting.forEach { $0(result) }
    }

    private func shutdown(_ result: Startup) {
        ready = false
        let old = listener
        listener = nil
        old?.cancel()
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        finish(result)
    }

    private func openFolder() -> Int32? {
        let parentURL = folder.deletingLastPathComponent()
        let parent = open(parentURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { return nil }
        defer { close(parent) }
        var meta = stat()
        guard fstat(parent, &meta) == 0, meta.st_uid == getuid(), (meta.st_mode & 0o777) == 0o700 else { return nil }
        let directory = openat(parent, folder.lastPathComponent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        guard fstat(directory, &meta) == 0, meta.st_uid == getuid(), (meta.st_mode & 0o777) == 0o700 else {
            close(directory)
            return nil
        }
        return directory
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maximumHeader) { [weak self] data, _, complete, error in
            guard let self, self.connections[ObjectIdentifier(connection)] != nil else { connection.cancel(); return }
            var pending = buffer
            if let data { pending.append(data) }
            guard pending.count <= Self.maximumHeader else { self.respond(connection, "431 Request Header Fields Too Large"); return }
            guard let delimiter = pending.range(of: Data("\r\n\r\n".utf8)) else {
                if !complete, error == nil { self.receive(connection, buffer: pending) }
                else { self.respond(connection, "400 Bad Request") }
                return
            }
            // LocalIPC's general parser intentionally strips queries. Enforce the
            // exact request target and no request body/pipelining before using it.
            guard delimiter.upperBound == pending.endIndex,
                  let text = String(data: pending[..<delimiter.lowerBound], encoding: .utf8),
                  let firstLine = text.components(separatedBy: "\r\n").first
            else { self.respond(connection, "400 Bad Request"); return }
            let parts = firstLine.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == 3, ["HTTP/1.0", "HTTP/1.1"].contains(parts[2]),
                  !parts[1].contains("?"), !parts[1].contains("#"),
                  ["GET", "HEAD"].contains(parts[0]),
                  case .request(let request) = LocalIPC.parse(pending)
            else { self.respond(connection, "404 Not Found"); return }
            self.dispatch(request, sendTo: connection)
        }
    }

    private func dispatch(_ request: LocalIPC.Request, sendTo connection: NWConnection) {
        guard ["GET", "HEAD"].contains(request.method),
              request.headers["host"] == "localhost:\(port)",
              request.headers["origin"] == nil, request.headers["sec-fetch-site"] == nil,
              request.headers["transfer-encoding"] == nil,
              request.headers["range"] == nil, request.body.isEmpty,
              request.headers["content-length"].map({ $0 == "0" }) ?? true,
              !request.path.isEmpty, request.path.first == "/" else {
            respond(connection, "404 Not Found"); return
        }
        let asset = String(request.path.dropFirst())
        let isFeed = asset == "appcast.xml"
        guard isFeed || asset.range(of: #"^NotiHeader-build-[1-9][0-9]{0,8}\.zip$"#, options: .regularExpression) != nil,
              let directory = openFolder() else { respond(connection, "404 Not Found"); return }
        let fd = openat(directory, asset, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        close(directory)
        guard fd >= 0 else { respond(connection, "404 Not Found"); return }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        let limit = isFeed ? 512 * 1024 : Self.maximumAssetSize
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), (info.st_mode & S_IFMT) == S_IFREG,
              (info.st_mode & 0o077) == 0, info.st_size > 0, info.st_size <= limit
        else { respond(connection, "404 Not Found"); return }
        let mime = isFeed ? "application/xml" : "application/zip"
        respond(connection, "200 OK", type: mime, length: Int(info.st_size), file: request.method == "GET" ? file : nil)
    }

    private func respond(_ connection: NWConnection, _ status: String, type: String = "text/plain", length: Int = 0, file: FileHandle? = nil) {
        let header = Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(length)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
        connection.send(content: header, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil, let file else { self?.closeConnection(connection); return }
            self.sendFile(file, remaining: length, connection: connection)
        })
    }

    private func sendFile(_ file: FileHandle, remaining: Int, connection: NWConnection) {
        guard remaining > 0, let data = try? file.read(upToCount: min(64 * 1024, remaining)), !data.isEmpty else {
            closeConnection(connection)
            return
        }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { self?.closeConnection(connection); return }
            self.sendFile(file, remaining: remaining - data.count, connection: connection)
        })
    }

    private func closeConnection(_ connection: NWConnection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }
}
