import Foundation
import Testing
@testable import NotiCore

@Suite(.serialized)
struct LocalUpdateFeedTests {
    private func issue(port: UInt16, path: String, method: String = "GET", origin: String? = nil) async throws -> (Int, Data) {
        var request = URLRequest(url: URL(string: "http://localhost:\(port)\(path)")!)
        request.httpMethod = method
        if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 4
        let (data, response) = try await URLSession(configuration: configuration).data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    private func fixture() throws -> URL {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("noti-local-feed-\(UUID().uuidString)")
        let feed = root.appendingPathComponent("feed")
        for folder in [root, feed] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        func write(_ name: String, _ content: String) throws {
            let url = feed.appendingPathComponent(name)
            try Data(content.utf8).write(to: url)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        try write("appcast.xml", "test feed")
        try write("NotiHeader-build-27.zip", "archive")
        try write("secret", "must never serve")
        try manager.createSymbolicLink(at: feed.appendingPathComponent("NotiHeader-build-28.zip"), withDestinationURL: feed.appendingPathComponent("secret"))
        return feed
    }

    private func prepare(_ server: LocalUpdateFeed) async -> LocalUpdateFeed.Startup {
        await withCheckedContinuation { continuation in server.prepare { continuation.resume(returning: $0) } }
    }

    private func stop(_ server: LocalUpdateFeed) async {
        await withCheckedContinuation { continuation in server.stop { continuation.resume() } }
    }

    @Test("Local update listener starts once and restricts HTTP paths, verbs, origins and symbolic links")
    func transport() async throws {
        let feed = try fixture()
        defer { try? FileManager.default.removeItem(at: feed.deletingLastPathComponent()) }
        let port: UInt16 = 38883
        let server = LocalUpdateFeed(folder: feed, port: port)
        defer { server.stop() }
        async let first = prepare(server)
        async let second = prepare(server)
        let (firstResult, secondResult) = await (first, second)
        #expect(firstResult == .ready)
        #expect(secondResult == .ready)
        let (feedStatus, body) = try await issue(port: port, path: "/appcast.xml")
        #expect(feedStatus == 200)
        #expect(String(decoding: body, as: UTF8.self) == "test feed")
        let (headStatus, headBody) = try await issue(port: port, path: "/NotiHeader-build-27.zip", method: "HEAD")
        #expect(headStatus == 200 && headBody.isEmpty)
        for path in ["/", "/secret", "/NotiHeader-build-28.zip", "/appcast.xml?x=1", "/%2e%2e/private.txt"] {
            let (status, _) = try await issue(port: port, path: path)
            #expect(status == 404)
        }
        let (browser, _) = try await issue(port: port, path: "/appcast.xml", origin: "https://foreign.invalid")
        #expect(browser == 404)
        let (upload, _) = try await issue(port: port, path: "/appcast.xml", method: "POST")
        #expect(upload == 404)
        await stop(server)
    }

    @Test("Local update listener fails closed on occupied port and retries after release")
    func conflictRecovery() async throws {
        let feed = try fixture()
        defer { try? FileManager.default.removeItem(at: feed.deletingLastPathComponent()) }
        let port: UInt16 = 38884
        let first = LocalUpdateFeed(folder: feed, port: port)
        let second = LocalUpdateFeed(folder: feed, port: port)
        defer { first.stop(); second.stop() }
        #expect(await prepare(first) == .ready)
        #expect(await prepare(second) == .portOccupied)
        await stop(first)
        // Listener cancellation reaches the kernel asynchronously.
        var recovered = await prepare(second)
        for _ in 0..<5 where recovered != .ready {
            try await Task.sleep(for: .milliseconds(100))
            recovered = await prepare(second)
        }
        #expect(recovered == .ready)
        await stop(second)
    }
    @Test("A partial download does not prevent retry after listener restart")
    func downloadRestart() async throws {
        let feed = try fixture()
        let file = feed.appendingPathComponent("NotiHeader-build-29.zip")
        defer { try? FileManager.default.removeItem(at: feed.deletingLastPathComponent()) }
        try Data(repeating: 7, count: 512 * 1024).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let port: UInt16 = 38885
        let server = LocalUpdateFeed(folder: feed, port: port)
        defer { server.stop() }
        let beforeStart = try? await issue(port: port, path: "/appcast.xml")
        #expect(beforeStart == nil)
        #expect(await prepare(server) == .ready)
        let request = Task { try await issue(port: port, path: "/NotiHeader-build-29.zip") }
        request.cancel()
        do {
            let reply = try await request.value
            // Cancellation may race a completely delivered response on loopback.
            #expect(reply.0 == 200 && reply.1.count == 512 * 1024)
        } catch {
            #expect((error as? URLError)?.code == .cancelled || error is CancellationError)
        }
        await stop(server)
        var recovered = await prepare(server)
        for _ in 0..<10 where recovered != .ready {
            try await Task.sleep(for: .milliseconds(100))
            recovered = await prepare(server)
        }
        #expect(recovered == .ready)
        let (finalStatus, finalData) = try await issue(port: port, path: "/NotiHeader-build-29.zip")
        #expect(finalStatus == 200 && finalData == Data(repeating: 7, count: 512 * 1024))
        await stop(server)
    }

}
