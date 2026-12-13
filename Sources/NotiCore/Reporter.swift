import Foundation

public struct ReportPayload: Codable, Sendable {
    public struct BucketItem: Codable, Sendable {
        public var hourStart: Date
        public var agent: String
        public var model: String
        public var project: String
        public var input: Int64
        public var output: Int64
        public var cacheRead: Int64
        public var cacheWrite: Int64
        public var reasoning: Int64
        public var total: Int64
        public var calls: Int64
    }

    public var device: String
    public var mode: String
    public var generatedAt: Date
    public var buckets: [BucketItem]
}

public struct ReportResult: Sendable {
    public var ok: Bool
    public var bucketCount: Int
    public var batchCount: Int
    public var statusCode: Int?
    public var message: String
}

/// Optional HTTP reporter that posts hourly aggregated usage buckets to a user-configured endpoint.
/// Supports both periodic incremental reporting and one-time full-history backfill (`fullHistory: true`).
public enum UsageReporter {
    private static let watermarkKey = "report.watermark"

    public enum URLValidation: Equatable, Sendable {
        case valid(URL)
        case invalid(String)
    }

    /// Validates that a report URL uses HTTPS (plain HTTP is allowed only for loopback addresses).
    public static func validateReportURL(_ raw: String) -> URLValidation {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty else {
            return .invalid("未配置有效的上报 URL")
        }
        if scheme == "https" { return .valid(url) }
        if scheme == "http", ["127.0.0.1", "localhost", "::1"].contains(host) {
            return .valid(url)
        }
        return .invalid("安全限制：非本机上报地址必须使用 HTTPS")
    }

    public static func reportNow(
        config: AppConfig = AppConfig.load(),
        store: TokenStore = .shared,
        now: Date = Date(),
        fullHistory: Bool = false,
        chunkSize: Int = 500
    ) async -> ReportResult {
        let url: URL
        switch validateReportURL(config.reportURL) {
        case .valid(let valid): url = valid
        case .invalid(let reason):
            return ReportResult(ok: false, bucketCount: 0, batchCount: 0, statusCode: nil, message: reason)
        }

        // For full-history backfill, collect all local logs first so nothing on disk is missed.
        if fullHistory {
            _ = CollectorEngine.shared.runAll(store: store, waitIfBusy: true)
        }

        let from: Date
        if fullHistory {
            from = Date(timeIntervalSince1970: 0)
        } else if let raw = store.get(watermarkKey), let ts = Double(raw) {
            // Re-send from (watermark - 2h) so late-arriving data in recent hours gets updated via server upsert.
            from = Date(timeIntervalSince1970: ts - 7200)
        } else {
            from = now.addingTimeInterval(-86400)
        }

        let buckets = store.reportBuckets(from: from, to: now)
        if buckets.isEmpty {
            store.set(watermarkKey, String(now.timeIntervalSince1970))
            return ReportResult(ok: true, bucketCount: 0, batchCount: 0, statusCode: nil,
                                message: fullHistory ? "本地暂无历史数据需要上报" : "暂无新数据需要上报")
        }

        let items = buckets.map { bucket -> ReportPayload.BucketItem in
            let projectValue = config.reportAnonymizeProject
                ? EventProcessor.shortProjectName(bucket.project)
                : bucket.project
            return ReportPayload.BucketItem(
                hourStart: bucket.hourStart, agent: bucket.agent, model: bucket.model, project: projectValue,
                input: bucket.totals.input, output: bucket.totals.output, cacheRead: bucket.totals.cacheRead,
                cacheWrite: bucket.totals.cacheWrite, reasoning: bucket.totals.reasoning,
                total: bucket.totals.total, calls: bucket.totals.calls
            )
        }

        let safeChunk = max(1, chunkSize)
        let batches: [[ReportPayload.BucketItem]] = stride(from: 0, to: items.count, by: safeChunk).map {
            Array(items[$0..<min($0 + safeChunk, items.count)])
        }

        let device = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let mode = fullHistory ? "backfill" : "incremental"
        var lastStatus: Int? = nil

        for (index, batch) in batches.enumerated() {
            let payload = ReportPayload(device: device, mode: mode, generatedAt: now, buckets: batch)
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 30
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !config.reportToken.isEmpty {
                req.setValue("Bearer \(config.reportToken)", forHTTPHeaderField: "Authorization")
            }
            guard let body = try? JSONCoding.encoder.encode(payload) else {
                return ReportResult(ok: false, bucketCount: items.count, batchCount: index, statusCode: nil, message: "序列化失败")
            }
            req.httpBody = body

            do {
                let (_, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                lastStatus = code
                guard (200..<300).contains(code) else {
                    Log.info("Usage report (\(mode)) failed at batch \(index + 1)/\(batches.count): HTTP \(code)")
                    return ReportResult(
                        ok: false, bucketCount: items.count, batchCount: index, statusCode: code,
                        message: "第 \(index + 1)/\(batches.count) 批失败：服务端返回 HTTP \(code)"
                    )
                }
            } catch {
                Log.info("Usage report (\(mode)) error at batch \(index + 1)/\(batches.count): \(error)")
                return ReportResult(
                    ok: false, bucketCount: items.count, batchCount: index, statusCode: nil,
                    message: "第 \(index + 1)/\(batches.count) 批请求失败: \(error.localizedDescription)"
                )
            }
        }

        store.set(watermarkKey, String(now.timeIntervalSince1970))
        Log.info("Usage report (\(mode)) succeeded: \(items.count) buckets in \(batches.count) batch(es) -> HTTP \(lastStatus ?? 200)")
        let prefix = fullHistory ? "历史全量上报成功" : "上报成功"
        let batchSuffix = batches.count > 1 ? "，分 \(batches.count) 批" : ""
        return ReportResult(
            ok: true, bucketCount: items.count, batchCount: batches.count, statusCode: lastStatus,
            message: "\(prefix)（共 \(items.count) 条小时汇总\(batchSuffix)，HTTP \(lastStatus ?? 200)）"
        )
    }
}
