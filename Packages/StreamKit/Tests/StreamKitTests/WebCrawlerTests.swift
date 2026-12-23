import XCTest
@testable import StreamKit

private final class CrawlerMockHTTPClient: HTTPClient, @unchecked Sendable {
    private let responses: [String: HTTPResponse]
    private(set) var requested: [URL] = []

    init(responses: [String: HTTPResponse]) { self.responses = responses }

    func request(_ method: HTTPMethod, url: URL, headers: [String: String], maxBytes: Int?) async throws -> HTTPResponse {
        requested.append(url)
        return responses[url.absoluteString] ?? HTTPResponse(status: 404, headers: [:], body: Data())
    }
}

private struct StaticSearchProvider: WebSearchProvider {
    let candidates: [SearchCandidate]
    func search(query: String, limit: Int) async throws -> [SearchCandidate] {
        Array(candidates.prefix(limit))
    }
}

final class WebCrawlerTests: XCTestCase {
    func testCrawlsOnlyApprovedHostAndFindsMediaAndPlayerHints() async {
        let start = URL(string: "https://allowed.example/index.html")!
        let next = URL(string: "https://allowed.example/sports")!
        let external = URL(string: "https://outside.example/blocked")!
        let html = """
        <html><body>
          <a href="/sports">Sports</a>
          <a href="https://outside.example/blocked">Outside</a>
          <video src="https://cdn.example/live/master.m3u8?token=secret"></video>
          <iframe src="https://player.example/embed/123"></iframe>
          <script src="/assets/video.js"></script>
          <script>window.player = 'video.js';</script>
        </body></html>
        """
        let child = "<html><body><a href='/index.html'>Home</a></body></html>"
        let mock = CrawlerMockHTTPClient(responses: [
            start.absoluteString: HTTPResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data(html.utf8)),
            next.absoluteString: HTTPResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data(child.utf8))
        ])
        let crawler = WebCrawler(http: mock)
        let policy = CrawlPolicy(allowedHosts: ["allowed.example"], maxPages: 10, maxDepth: 2)

        let findings = await crawler.crawl(seeds: [start, external], policy: policy)

        XCTAssertEqual(findings.count, 2)
        XCTAssertEqual(mock.requested.map(\.host).compactMap { $0 }.sorted(), ["allowed.example", "allowed.example"])
        XCTAssertTrue(findings[0].containsVideoElement)
        XCTAssertTrue(findings[0].containsIframe)
        XCTAssertTrue(findings[0].playerHints.contains("video.js"))
        XCTAssertEqual(findings[0].mediaReferences.first?.format, .hls)
        XCTAssertFalse(findings[0].mediaReferences.first?.url.absoluteString.contains("secret") ?? true)
        XCTAssertEqual(findings[0].sameScopeLinks, [next])
    }

    func testSearchResultsOutsideApprovedHostsAreNotFetched() async throws {
        let approved = SearchCandidate(url: URL(string: "https://approved.example/page")!, title: "Approved")
        let outside = SearchCandidate(url: URL(string: "https://outside.example/page")!, title: "Outside")
        let html = "<html><body>Nothing to follow</body></html>"
        let mock = CrawlerMockHTTPClient(responses: [
            approved.url.absoluteString: HTTPResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data(html.utf8))
        ])
        let search = StaticSearchProvider(candidates: [approved, outside])
        let crawler = WebCrawler(http: mock, searchProvider: search)

        let report = try await crawler.discover(
            query: "public test stream directory",
            policy: CrawlPolicy(allowedHosts: ["approved.example"])
        )

        XCTAssertEqual(report.searchCandidates.count, 2)
        XCTAssertEqual(report.outOfScopeCandidates.map(\.url), [outside.url])
        XCTAssertEqual(report.findings.count, 1)
        XCTAssertEqual(mock.requested.map(\.host).compactMap { $0 }, ["approved.example"])
    }

    func testPolicyRejectsNonHTTPAndUnapprovedSubdomains() {
        let policy = CrawlPolicy(allowedHosts: ["example.com"])
        XCTAssertTrue(policy.permits(URL(string: "https://example.com/a")!))
        XCTAssertFalse(policy.permits(URL(string: "https://sub.example.com/a")!))
        XCTAssertFalse(policy.permits(URL(string: "file:///etc/passwd")!))
    }
}
