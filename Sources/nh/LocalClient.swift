import Foundation
import NotiCore

/// Lightweight synchronous HTTP client for talking to NotiHeader.app on 127.0.0.1.
enum LocalClient {
    static func baseURL() -> URL {
        URL(string: "http://127.0.0.1:\(Paths.currentPort())")!
    }

    @discardableResult
    static func post<T: Encodable>(path: String, body: T, timeout: TimeInterval = 1.0) -> Bool {
        guard let data = try? JSONCoding.encoder.encode(body) else { return false }
        var req = URLRequest(url: baseURL().appendingPathComponent(path))
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = LocalIPC.readToken() {
            req.setValue(token, forHTTPHeaderField: LocalIPC.tokenHeader)
        }
        req.httpBody = data

        let sem = DispatchSemaphore(value: 0)
        var ok = false
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        let task = session.dataTask(with: req) { _, resp, err in
            if err == nil, let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                ok = true
            }
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + timeout + 0.1)
        session.invalidateAndCancel()
        return ok
    }

    static func health(timeout: TimeInterval = 0.8) -> Bool {
        var req = URLRequest(url: baseURL().appendingPathComponent("/v1/health"))
        req.httpMethod = "GET"
        req.timeoutInterval = timeout

        let sem = DispatchSemaphore(value: 0)
        var ok = false
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        let task = session.dataTask(with: req) { _, resp, err in
            if err == nil, let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                ok = true
            }
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + timeout + 0.1)
        session.invalidateAndCancel()
        return ok
    }
}
