import Foundation
import Security

/// Shared protocol helpers for the loopback HTTP channel between `nh` and NotiHeader.app.
///
/// Security model:
/// - The app writes a random token to `~/Library/Application Support/NotiHeader/token` (0600).
/// - Every mutating request must carry `X-NotiHeader-Token`. A custom header also forces browsers
///   into a CORS preflight that we never answer, so web pages cannot reach the API.
/// - Requests carrying an `Origin` header (i.e. coming from a browser) are always rejected.
/// - `Host` must be a loopback name to defeat DNS-rebinding.
public enum LocalIPC {
    public static let tokenHeader = "X-NotiHeader-Token"

    // MARK: - Token management

    /// Returns the existing token or creates a new one (app side).
    @discardableResult
    public static func loadOrCreateToken(at url: URL = Paths.tokenFile) -> String {
        if let existing = readToken(at: url) { return existing }
        let token = randomHex(bytes: 32)
        let fm = FileManager.default
        try? fm.removeItem(at: url)
        fm.createFile(atPath: url.path, contents: Data((token + "\n").utf8), attributes: [.posixPermissions: 0o600])
        return token
    }

    /// Reads the token (client side). Rejects symlinks, foreign owners, or group/world-readable files.
    public static func readToken(at url: URL = Paths.tokenFile) -> String? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        guard st.st_uid == getuid() else { return nil }
        guard (st.st_mode & 0o077) == 0 else { return nil }
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count >= 32 ? t : nil
    }

    public static func randomHex(bytes: Int) -> String {
        var buf = [UInt8](repeating: 0, count: bytes)
        if SecRandomCopyBytes(kSecRandomDefault, bytes, &buf) != errSecSuccess {
            for i in 0..<bytes { buf[i] = UInt8.random(in: 0...255) }
        }
        return buf.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Request parsing

    public struct Request: Sendable {
        public var method: String
        public var path: String
        /// Header names are lower-cased.
        public var headers: [String: String]
        public var body: Data
    }

    public enum ParseResult: Sendable {
        case incomplete
        case invalid
        case request(Request)
    }

    private static let headerSeparator = Data("\r\n\r\n".utf8)
    public static let maxBodyBytes = 4 * 1024 * 1024

    public static func parse(_ data: Data) -> ParseResult {
        guard let sepRange = data.range(of: headerSeparator) else {
            return data.count > 64 * 1024 ? .invalid : .incomplete
        }
        let headerData = data[data.startIndex..<sepRange.lowerBound]
        guard let headerStr = String(data: headerData, encoding: .utf8) else { return .invalid }
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let reqLine = lines.first else { return .invalid }
        let parts = reqLine.split(separator: " ")
        guard parts.count >= 2 else { return .invalid }
        let method = String(parts[0]).uppercased()
        let rawPath = String(parts[1])
        let path = rawPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawPath

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[k] = v
        }
        var contentLength = 0
        if let raw = headers["content-length"] {
            guard let n = Int(raw), n >= 0, n <= maxBodyBytes else { return .invalid }
            contentLength = n
        }
        let bodyStart = sepRange.upperBound
        let available = data.endIndex - bodyStart
        if available < contentLength { return .incomplete }
        let body = contentLength > 0 ? Data(data[bodyStart..<(bodyStart + contentLength)]) : Data()
        return .request(Request(method: method, path: path, headers: headers, body: body))
    }

    // MARK: - Authorization

    public enum AuthResult: Equatable, Sendable {
        case ok
        case forbidden(String)
        case unauthorized
    }

    /// Validates a request. `requireToken` is false only for the unauthenticated health probe.
    public static func authorize(_ req: Request, token: String, requireToken: Bool = true) -> AuthResult {
        if req.headers["origin"] != nil { return .forbidden("browser origin not allowed") }
        if let host = req.headers["host"] {
            let name = hostName(host)
            if !["127.0.0.1", "localhost", "::1"].contains(name) { return .forbidden("bad host") }
        }
        guard requireToken else { return .ok }
        if req.method == "POST" {
            let ct = (req.headers["content-type"] ?? "").lowercased()
            if !ct.hasPrefix("application/json") { return .forbidden("content-type must be application/json") }
        }
        guard let provided = req.headers[tokenHeader.lowercased()], constantTimeEquals(provided, token) else {
            return .unauthorized
        }
        return .ok
    }

    static func hostName(_ hostHeader: String) -> String {
        var h = hostHeader.trimmingCharacters(in: .whitespaces).lowercased()
        if h.hasPrefix("[") , let close = h.firstIndex(of: "]") {
            return String(h[h.index(after: h.startIndex)..<close])
        }
        if let colon = h.lastIndex(of: ":") { h = String(h[..<colon]) }
        return h
    }

    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }
}

/// File-backed `0600` secret store under Application Support so secrets stay out of `config.json`
/// without triggering macOS legacy Keychain authorization prompts on self-signed / CLI binaries.
public enum SecretStore {
    private static func fileURL(for account: String) -> URL {
        let safe = account.replacingOccurrences(of: "/", with: "_")
        return Paths.appSupport.appendingPathComponent(".\(safe)")
    }

    public static func get(_ account: String) -> String? {
        let url = fileURL(for: account)
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    @discardableResult
    public static func set(_ account: String, _ value: String?) -> Bool {
        let url = fileURL(for: account)
        let fm = FileManager.default
        guard let value, !value.isEmpty else {
            try? fm.removeItem(at: url)
            return true
        }
        try? fm.removeItem(at: url)
        return fm.createFile(
            atPath: url.path,
            contents: Data((value + "\n").utf8),
            attributes: [.posixPermissions: 0o600]
        )
    }
}
