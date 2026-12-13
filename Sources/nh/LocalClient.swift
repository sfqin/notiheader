import Foundation
import NotiCore

/// Lightweight synchronous HTTP client for talking to NotiHeader.app on 127.0.0.1.
enum LocalClient {
    static func baseURL() -> URL {
        URL(string: "http://127.0.0.1:\(Paths.currentPort())")!
    }

    private static func loopbackSession(timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        // Bypass macOS system proxies / VPNs (e.g. Clash/FlClash) so 127.0.0.1 never stalls.
        config.connectionProxyDictionary = [:]
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }

    private final class LockedBool: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
        func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    @discardableResult
    static func post<T: Encodable>(path: String, body: T, timeout: TimeInterval = 2.5, retries: Int = 1) -> Bool {
        guard let data = try? JSONCoding.encoder.encode(body) else { return false }
        let attempts = max(1, 1 + retries)
        for attempt in 0..<attempts {
            var req = URLRequest(url: baseURL().appendingPathComponent(path))
            req.httpMethod = "POST"
            req.timeoutInterval = timeout
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let token = LocalIPC.readToken() {
                req.setValue(token, forHTTPHeaderField: LocalIPC.tokenHeader)
            }
            req.httpBody = data

            let sem = DispatchSemaphore(value: 0)
            let okBox = LockedBool()
            let session = loopbackSession(timeout: timeout)
            let task = session.dataTask(with: req) { _, resp, err in
                if err == nil, let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                    okBox.set(true)
                }
                sem.signal()
            }
            task.resume()
            _ = sem.wait(timeout: .now() + timeout + 0.1)
            session.invalidateAndCancel()
            if okBox.get() { return true }
            if attempt + 1 < attempts {
                Thread.sleep(forTimeInterval: 0.12)
            }
        }
        Log.info("LocalClient POST \(path) failed after \(attempts) attempt(s)")
        return false
    }

    static func health(timeout: TimeInterval = 0.8) -> Bool {
        var req = URLRequest(url: baseURL().appendingPathComponent("/v1/health"))
        req.httpMethod = "GET"
        req.timeoutInterval = timeout

        let sem = DispatchSemaphore(value: 0)
        let okBox = LockedBool()
        let session = loopbackSession(timeout: timeout)
        let task = session.dataTask(with: req) { _, resp, err in
            if err == nil, let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                okBox.set(true)
            }
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + timeout + 0.1)
        session.invalidateAndCancel()
        return okBox.get()
    }
}
