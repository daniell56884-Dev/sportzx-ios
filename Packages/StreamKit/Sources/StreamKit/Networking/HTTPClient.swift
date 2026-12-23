import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession lives here on Linux
#endif

public struct HTTPResponse: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data
    public init(status: Int, headers: [String: String], body: Data) {
        self.status = status; self.headers = headers; self.body = body
    }
    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

public enum HTTPMethod: String, Sendable { case get = "GET", head = "HEAD" }

/// Abstraction so the engine is testable with a mock and the production client
/// can enforce rate limits and robots.txt without the parsers knowing about it.
public protocol HTTPClient: Sendable {
    func request(_ method: HTTPMethod, url: URL, headers: [String: String],
                 maxBytes: Int?) async throws -> HTTPResponse
}

public extension HTTPClient {
    func get(_ url: URL, headers: [String: String] = [:], maxBytes: Int? = nil) async throws -> HTTPResponse {
        try await request(.get, url: url, headers: headers, maxBytes: maxBytes)
    }
    func head(_ url: URL, headers: [String: String] = [:]) async throws -> HTTPResponse {
        try await request(.head, url: url, headers: headers, maxBytes: 0)
    }
}

public enum HTTPError: Error, Sendable { case invalidResponse, blockedByRobots, rateLimited }

/// URLSession-backed client with a simple per-host rate limiter and robots.txt
/// awareness. It NEVER downloads full media — `maxBytes` caps body reads, and the
/// validator only ever asks for headers or a small manifest slice.
public actor URLSessionHTTPClient: HTTPClient {
    private let session: URLSession
    private let userAgent: String
    private let minInterval: TimeInterval
    private var lastRequestAt: [String: Date] = [:]
    private var robotsCache: [String: RobotsRules] = [:]
    private let respectRobots: Bool

    public init(userAgent: String = "StreamKit/1.0 (+iptv-aggregator)",
                minIntervalPerHost: TimeInterval = 1.0, respectRobots: Bool = true,
                configuration: URLSessionConfiguration = .ephemeral) {
        configuration.timeoutIntervalForRequest = 15
        configuration.httpAdditionalHeaders = ["User-Agent": userAgent]
        self.session = URLSession(configuration: configuration)
        self.userAgent = userAgent
        self.minInterval = minIntervalPerHost
        self.respectRobots = respectRobots
    }

    public func request(_ method: HTTPMethod, url: URL, headers: [String: String],
                        maxBytes: Int?) async throws -> HTTPResponse {
        guard let host = url.host else { throw HTTPError.invalidResponse }
        if respectRobots, try await !robotsAllows(url) { throw HTTPError.blockedByRobots }
        try await throttle(host: host)

        var req = URLRequest(url: url)
        req.httpMethod = method.rawValue
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let maxBytes, maxBytes > 0 { req.setValue("bytes=0-\(maxBytes - 1)", forHTTPHeaderField: "Range") }

        // Stop at the cap ourselves: servers may ignore Range, and a live stream never ends.
        let cap = maxBytes ?? .max
        #if canImport(FoundationNetworking)
        // Linux has no URLSession.bytes. Only the unit tests run there, with a mock client.
        let (data, resp) = try await session.data(for: req)
        let body = Data(data.prefix(cap))
        #else
        let (bytes, resp) = try await session.bytes(for: req)
        var body = Data()
        if cap > 0 {
            for try await byte in bytes {
                body.append(byte)
                if body.count >= cap { break }
            }
        }
        bytes.task.cancel()
        #endif
        guard let http = resp as? HTTPURLResponse else { throw HTTPError.invalidResponse }
        var hdrs: [String: String] = [:]
        for (k, v) in http.allHeaderFields { hdrs["\(k)"] = "\(v)" }
        return HTTPResponse(status: http.statusCode, headers: hdrs, body: body)
    }

    private func throttle(host: String) async throws {
        if let last = lastRequestAt[host] {
            let wait = minInterval - Date().timeIntervalSince(last)
            if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        }
        lastRequestAt[host] = Date()
    }

    private func robotsAllows(_ url: URL) async throws -> Bool {
        guard let host = url.host, let scheme = url.scheme else { return true }
        let key = "\(scheme)://\(host)"
        if let rules = robotsCache[key] { return rules.allows(path: url.path, agent: userAgent) }
        let robotsURL = URL(string: key + "/robots.txt")!
        var req = URLRequest(url: robotsURL); req.httpMethod = "GET"
        let rules: RobotsRules
        if let (data, resp) = try? await session.data(for: req),
           let http = resp as? HTTPURLResponse, http.statusCode == 200,
           let text = String(data: data, encoding: .utf8) {
            rules = RobotsRules(parsing: text)
        } else {
            rules = RobotsRules.allowAll   // no robots.txt => allowed
        }
        robotsCache[key] = rules
        return rules.allows(path: url.path, agent: userAgent)
    }
}

/// Minimal robots.txt matcher: the `*` group's Allow and Disallow path prefixes.
/// The longest matching rule wins, and Allow wins a tie.
public struct RobotsRules: Sendable {
    private let rules: [(allow: Bool, path: String)]
    public static let allowAll = RobotsRules(rules: [])
    private init(rules: [(allow: Bool, path: String)]) { self.rules = rules }

    public init(parsing text: String) {
        var applies = false
        var inAgentLines = false
        var rules: [(allow: Bool, path: String)] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.split(separator: "#", omittingEmptySubsequences: false).first.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard let colon = line.firstIndex(of: ":") else { continue }
            let field = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if field == "user-agent" {
                // Consecutive User-agent lines share the rules that follow them.
                applies = (inAgentLines && applies) || value == "*"
                inAgentLines = true
                continue
            }
            inAgentLines = false
            if applies, !value.isEmpty, field == "allow" || field == "disallow" {
                rules.append((field == "allow", value))
            }
        }
        self.rules = rules
    }

    public func allows(path: String, agent: String) -> Bool {
        let path = path.isEmpty ? "/" : path
        let matches = rules.filter { path.hasPrefix($0.path) }
        guard let longest = matches.map(\.path.count).max() else { return true }
        return matches.contains { $0.allow && $0.path.count == longest }
    }
}
