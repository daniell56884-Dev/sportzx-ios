import Foundation

// MARK: - Search-backed discovery

/// A candidate page returned by a configured public web-search provider.
/// Search results are candidates only; they are not treated as authorized sources.
public struct SearchCandidate: Sendable, Hashable, Codable {
    public let url: URL
    public let title: String
    public let snippet: String

    public init(url: URL, title: String = "", snippet: String = "") {
        self.url = url
        self.title = title
        self.snippet = snippet
    }
}

public protocol WebSearchProvider: Sendable {
    func search(query: String, limit: Int) async throws -> [SearchCandidate]
}

public enum WebDiscoveryError: Error, Sendable {
    case searchNotConfigured
    case searchFailed(Int)
    case invalidSearchResponse
}

/// Brave Search adapter. The API key is supplied by the host app at runtime and
/// is never stored in the package or committed to source control.
public struct BraveWebSearchProvider: WebSearchProvider {
    private let http: HTTPClient
    private let apiKey: String

    public init(http: HTTPClient, apiKey: String) {
        self.http = http
        self.apiKey = apiKey
    }

    public func search(query: String, limit: Int = 10) async throws -> [SearchCandidate] {
        var components = URLComponents(string: "https://api.search.brave.com/res/v1/web/search")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "count", value: String(min(max(limit, 1), 20)))
        ]
        guard let url = components.url else { throw WebDiscoveryError.invalidSearchResponse }
        let response = try await http.get(
            url,
            headers: ["Accept": "application/json", "X-Subscription-Token": apiKey],
            maxBytes: 1_000_000
        )
        guard (200..<300).contains(response.status) else {
            throw WebDiscoveryError.searchFailed(response.status)
        }
        guard
            let root = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
            let web = root["web"] as? [String: Any],
            let results = web["results"] as? [[String: Any]]
        else { throw WebDiscoveryError.invalidSearchResponse }

        return results.compactMap { item in
            guard let rawURL = item["url"] as? String,
                  let url = URL(string: rawURL),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http",
                  url.host != nil else { return nil }
            return SearchCandidate(
                url: url,
                title: item["title"] as? String ?? "",
                snippet: item["description"] as? String ?? ""
            )
        }
    }
}

// MARK: - Crawl policy and evidence

/// A crawl is restricted to exact, explicitly approved hostnames. Search results
/// outside this scope are reported as candidates but are never fetched.
public struct CrawlPolicy: Sendable {
    public let allowedHosts: Set<String>
    public let maxPages: Int
    public let maxDepth: Int
    public let maxPageBytes: Int
    public let detectMediaReferences: Bool

    public init(allowedHosts: Set<String>, maxPages: Int = 100,
                maxDepth: Int = 2, maxPageBytes: Int = 1_000_000,
                detectMediaReferences: Bool = true) {
        self.allowedHosts = Set(allowedHosts.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) })
        self.maxPages = min(max(maxPages, 1), 500)
        self.maxDepth = min(max(maxDepth, 0), 5)
        self.maxPageBytes = min(max(maxPageBytes, 16_384), 2_000_000)
        self.detectMediaReferences = detectMediaReferences
    }

    public func permits(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased(),
              host != "localhost",
              !host.hasSuffix(".localhost"),
              !host.hasSuffix(".local"),
              !host.contains(":"),
              host.range(of: #"^[0-9.]+$"#, options: .regularExpression) == nil
        else { return false }
        return allowedHosts.contains(host)
    }
}

public enum DetectedMediaFormat: String, Sendable, Codable {
    case hls, dash, progressive
}

public struct DetectedMediaReference: Sendable, Hashable, Codable {
    /// Query and fragment are removed so signed tokens are not persisted in reports.
    public let url: URL
    public let format: DetectedMediaFormat

    public init(url: URL, format: DetectedMediaFormat) {
        self.url = url
        self.format = format
    }
}

public struct CrawlFinding: Sendable, Codable {
    public let pageURL: URL
    public let statusCode: Int
    public let sameScopeLinks: [URL]
    public let mediaReferences: [DetectedMediaReference]
    public let containsVideoElement: Bool
    public let containsIframe: Bool
    public let playerHints: [String]
    public let inspectedAt: Date
}

public struct CrawlReport: Sendable, Codable {
    public let searchCandidates: [SearchCandidate]
    public let outOfScopeCandidates: [SearchCandidate]
    public let findings: [CrawlFinding]

    public init(searchCandidates: [SearchCandidate] = [],
                outOfScopeCandidates: [SearchCandidate] = [],
                findings: [CrawlFinding] = []) {
        self.searchCandidates = searchCandidates
        self.outOfScopeCandidates = outOfScopeCandidates
        self.findings = findings
    }
}

// MARK: - Crawler

/// A bounded HTML crawler for authorized domains. It inspects page markup and
/// player technology indicators; it does not fetch media segments, execute
/// arbitrary page scripts, defeat access controls, or crawl unapproved hosts.
public struct WebCrawler: Sendable {
    private let http: HTTPClient
    private let searchProvider: WebSearchProvider?

    public init(http: HTTPClient, searchProvider: WebSearchProvider? = nil) {
        self.http = http
        self.searchProvider = searchProvider
    }

    /// Search for candidate pages, then crawl only candidates whose exact
    /// hostname is included in the caller's approved-host policy.
    public func discover(query: String, policy: CrawlPolicy, limit: Int = 10) async throws -> CrawlReport {
        guard let searchProvider else { throw WebDiscoveryError.searchNotConfigured }
        let candidates = try await searchProvider.search(query: query, limit: limit)
        let approved = candidates.filter { policy.permits($0.url) }.map(\.url)
        let outOfScope = candidates.filter { !policy.permits($0.url) }
        let findings = await crawl(seeds: approved, policy: policy)
        return CrawlReport(searchCandidates: candidates,
                           outOfScopeCandidates: outOfScope,
                           findings: findings)
    }

    /// Crawl approved seed pages and same-host links up to the configured bounds.
    public func crawl(seeds: [URL], policy: CrawlPolicy) async -> [CrawlFinding] {
        var queue: [(URL, Int)] = seeds.filter { policy.permits($0) }.map { ($0, 0) }
        var queued = Set(queue.map { Self.canonicalKey($0.0) })
        var visited = Set<String>()
        var findings: [CrawlFinding] = []

        while !queue.isEmpty && findings.count < policy.maxPages {
            let (url, depth) = queue.removeFirst()
            let key = Self.canonicalKey(url)
            guard visited.insert(key).inserted else { continue }

            do {
                let response = try await http.get(url, maxBytes: policy.maxPageBytes)
                guard (200..<300).contains(response.status) else { continue }
                let contentType = response.header("Content-Type")?.lowercased() ?? ""
                let html = String(decoding: response.body, as: UTF8.self)
                guard contentType.contains("text/html") || html.lowercased().contains("<html") else { continue }

                let inspection = HTMLPageInspector.inspect(html, baseURL: url, policy: policy)
                findings.append(CrawlFinding(
                    pageURL: url,
                    statusCode: response.status,
                    sameScopeLinks: inspection.links,
                    mediaReferences: inspection.media,
                    containsVideoElement: inspection.containsVideo,
                    containsIframe: inspection.containsIframe,
                    playerHints: inspection.playerHints,
                    inspectedAt: Date()
                ))

                if depth < policy.maxDepth {
                    for link in inspection.links {
                        let linkKey = Self.canonicalKey(link)
                        if !visited.contains(linkKey) && queued.insert(linkKey).inserted {
                            queue.append((link, depth + 1))
                        }
                    }
                }
            } catch {
                // A failed page is isolated; remaining approved pages continue.
                continue
            }
        }
        return findings
    }

    private static func canonicalKey(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        return (components?.url ?? url).absoluteString
    }
}

// MARK: - HTML inspection

private enum HTMLPageInspector {
    struct Result {
        var links: [URL] = []
        var media: [DetectedMediaReference] = []
        var containsVideo = false
        var containsIframe = false
        var playerHints: [String] = []
    }

    static func inspect(_ html: String, baseURL: URL, policy: CrawlPolicy) -> Result {
        var result = Result()
        let lower = html.lowercased()
        result.containsVideo = lower.range(of: #"<video\b"#, options: .regularExpression) != nil
        result.containsIframe = lower.range(of: #"<iframe\b"#, options: .regularExpression) != nil

        let knownPlayers = ["video.js", "videojs", "jwplayer", "shaka-player", "dashjs", "hls.js", "plyr", "clappr"]
        result.playerHints = knownPlayers.filter { lower.contains($0) }

        let tagPattern = #"(?is)<(?:a|iframe|video|source)\b[^>]*>"#
        let attributePattern = #"(?i)\b(?:href|src)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#
        guard let tagRegex = try? NSRegularExpression(pattern: tagPattern),
              let attributeRegex = try? NSRegularExpression(pattern: attributePattern) else { return result }

        let source = html as NSString
        let tags = tagRegex.matches(in: html, range: NSRange(location: 0, length: source.length))
        var seenLinks = Set<String>()
        var seenMedia = Set<String>()

        for tagMatch in tags {
            let tag = source.substring(with: tagMatch.range)
            let tagString = tag as NSString
            guard let attr = attributeRegex.firstMatch(in: tag, range: NSRange(location: 0, length: tagString.length)) else { continue }
            var rawValue: String?
            for group in 1...3 where attr.range(at: group).location != NSNotFound {
                rawValue = tagString.substring(with: attr.range(at: group))
                break
            }
            guard let rawValue, !rawValue.isEmpty,
                  !rawValue.lowercased().hasPrefix("javascript:"),
                  !rawValue.lowercased().hasPrefix("data:"),
                  let resolved = URL(string: rawValue, relativeTo: baseURL)?.absoluteURL,
                  let scheme = resolved.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else { continue }

            let path = resolved.path.lowercased()
            let format: DetectedMediaFormat?
            if path.hasSuffix(".m3u8") { format = .hls }
            else if path.hasSuffix(".mpd") { format = .dash }
            else if [".mp4", ".m4v", ".mov", ".webm", ".ts"].contains(where: { path.hasSuffix($0) }) {
                format = .progressive
            } else { format = nil }

            if let format {
                guard policy.detectMediaReferences else { continue }
                // Record cross-domain media references as evidence, but never fetch
                // them. Strip query/fragment so signed credentials are not retained.
                var safe = URLComponents(url: resolved, resolvingAgainstBaseURL: false)
                safe?.query = nil
                safe?.fragment = nil
                if let safeURL = safe?.url, seenMedia.insert(safeURL.absoluteString).inserted {
                    result.media.append(DetectedMediaReference(url: safeURL, format: format))
                }
            } else if policy.permits(resolved), seenLinks.insert(resolved.absoluteString).inserted {
                // Only same-scope, explicitly approved pages enter the crawl queue.
                result.links.append(resolved)
            }
        }
        return result
    }
}
