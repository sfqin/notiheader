import Foundation

/// A lightweight dynamic JSON value used for hook payloads and plugin specs.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON") }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    /// Build from a Foundation object produced by JSONSerialization.
    public init(any: Any?) {
        switch any {
        case nil, is NSNull: self = .null
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue) } else { self = .number(n.doubleValue) }
        case let s as String: self = .string(s)
        case let a as [Any]: self = .array(a.map { JSONValue(any: $0) })
        case let o as [String: Any]: self = .object(o.mapValues { JSONValue(any: $0) })
        default: self = .null
        }
    }

    public static func parse(_ data: Data) -> JSONValue? {
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return JSONValue(any: obj)
    }

    public static func parse(line: Substring) -> JSONValue? {
        parse(Data(line.utf8))
    }

    public var stringValue: String? {
        switch self {
        case .string(let s): return s
        case .number(let n): return n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }

    public var intValue: Int64? {
        switch self {
        case .number(let n):
            guard n.isFinite, n >= Double(Int64.min), n < Double(Int64.max) else { return nil }
            return Int64(n)
        case .string(let s): return Int64(s)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    // MARK: - Path lookup
    //
    // Supported syntax:  a.b.c   a[0].b   a[*].text   (a[*] collects all matches)

    public func value(at path: String) -> JSONValue? {
        let results = values(at: path)
        if path.contains("[*]") {
            return results.isEmpty ? nil : .array(results)
        }
        return results.first
    }

    public func values(at path: String) -> [JSONValue] {
        var current: [JSONValue] = [self]
        for token in JSONValue.tokenize(path) {
            var next: [JSONValue] = []
            for v in current {
                switch token {
                case .key(let k): if let x = v[k] { next.append(x) }
                case .index(let i):
                    if case .array(let a) = v {
                        let idx = i < 0 ? a.count + i : i
                        if idx >= 0 && idx < a.count { next.append(a[idx]) }
                    }
                case .wildcard:
                    if case .array(let a) = v { next.append(contentsOf: a) }
                    else if case .object(let o) = v { next.append(contentsOf: o.values) }
                }
            }
            current = next
            if current.isEmpty { break }
        }
        return current
    }

    /// Returns a string at path; wildcard paths join all string results with newlines.
    public func string(at path: String) -> String? {
        if path.contains("[*]") {
            let parts = values(at: path).compactMap { $0.stringValue }.filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: "\n")
        }
        return value(at: path)?.stringValue
    }

    public func int(at path: String?) -> Int64 {
        guard let path, !path.isEmpty else { return 0 }
        return value(at: path)?.intValue ?? 0
    }

    enum Token { case key(String), index(Int), wildcard }

    static func tokenize(_ path: String) -> [Token] {
        var tokens: [Token] = []
        for segment in path.split(separator: ".", omittingEmptySubsequences: true) {
            var s = Substring(segment)
            if let b = s.firstIndex(of: "[") {
                let key = s[s.startIndex..<b]
                if !key.isEmpty { tokens.append(.key(String(key))) }
                s = s[b...]
                while let open = s.firstIndex(of: "["), let close = s.firstIndex(of: "]") {
                    let inner = s[s.index(after: open)..<close]
                    if inner == "*" { tokens.append(.wildcard) }
                    else if let i = Int(inner) { tokens.append(.index(i)) }
                    else { tokens.append(.key(String(inner))) }
                    s = s[s.index(after: close)...]
                }
            } else {
                tokens.append(.key(String(s)))
            }
        }
        return tokens
    }

    /// Renders a template such as "{message.id}:{requestId}" using values in this JSON
    /// plus extra variables. Returns nil if any placeholder can't be resolved.
    public func render(template: String, extra: [String: String] = [:]) -> String? {
        var out = ""
        var i = template.startIndex
        while i < template.endIndex {
            let ch = template[i]
            if ch == "{", let close = template[i...].firstIndex(of: "}") {
                let key = String(template[template.index(after: i)..<close])
                if let v = extra[key] ?? string(at: key), !v.isEmpty { out += v } else { return nil }
                i = template.index(after: close)
            } else {
                out.append(ch)
                i = template.index(after: i)
            }
        }
        return out
    }
}
