import XCTest
@testable import StreamKit

/// Deterministic HTTP mock: maps URL string -> canned response.
final class MockHTTPClient: HTTPClient, @unchecked Sendable {
    var responses: [String: HTTPResponse] = [:]
    private(set) var requested: [URL] = []

    func request(_ method: HTTPMethod, url: URL, headers: [String: String], maxBytes: Int?) async throws -> HTTPResponse {
        requested.append(url)
        if let r = responses[url.absoluteString] { return r }
        return HTTPResponse(status: 404, headers: [:], body: Data())
    }
}

final class ValidatorTests: XCTestCase {
    func testValidHLSManifestIsPlayable() async {
        let mock = MockHTTPClient()
        let url = URL(string: "https://cdn.example.com/live/master.m3u8")!
        let manifest = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=800000\nvariant.m3u8\n"
        mock.responses[url.absoluteString] = HTTPResponse(
            status: 200, headers: ["Content-Type": "application/vnd.apple.mpegurl"], body: Data(manifest.utf8))
        let r = await HTTPProbeValidator(http: mock).validate(StreamRef(url: url, proto: .hls))
        XCTAssertTrue(r.playable)
        XCTAssertEqual(r.availability, .available)
    }

    func testNonManifestBodyIsNotPlayable() async {
        let mock = MockHTTPClient()
        let url = URL(string: "https://cdn.example.com/notaplaylist.m3u8")!
        mock.responses[url.absoluteString] = HTTPResponse(status: 200, headers: [:], body: Data("<html>nope</html>".utf8))
        let r = await HTTPProbeValidator(http: mock).validate(StreamRef(url: url, proto: .hls))
        XCTAssertFalse(r.playable, "a 200 with non-manifest body is NOT reported playable")
    }

    func testExpiredReferenceDetected() async {
        let mock = MockHTTPClient()
        let url = URL(string: "https://cdn.example.com/expired.m3u8")!
        mock.responses[url.absoluteString] = HTTPResponse(status: 410, headers: [:], body: Data())
        let r = await HTTPProbeValidator(http: mock).validate(StreamRef(url: url, proto: .hls))
        XCTAssertFalse(r.playable)
        XCTAssertEqual(r.availability, .expired)
    }

    func testUnreachableIsUnavailable() async {
        let mock = MockHTTPClient()
        let url = URL(string: "https://cdn.example.com/missing.m3u8")!   // no canned response -> 404
        let r = await HTTPProbeValidator(http: mock).validate(StreamRef(url: url, proto: .hls))
        XCTAssertFalse(r.playable)
        XCTAssertEqual(r.availability, .unavailable)
    }
}

final class StreamEngineTests: XCTestCase {
    func testAddUserSourceParsesValidatesAndStores() async throws {
        let mock = MockHTTPClient()
        let playlistURL = URL(string: "https://host.example.com/list.m3u8")!
        let streamURL = URL(string: "https://host.example.com/a/master.m3u8")!
        let playlist = """
        #EXTM3U
        #EXTINF:-1 group-title="Sports",Alpha
        \(streamURL.absoluteString)
        """
        mock.responses[playlistURL.absoluteString] = HTTPResponse(
            status: 200, headers: ["Content-Type": "application/vnd.apple.mpegurl"], body: Data(playlist.utf8))
        mock.responses[streamURL.absoluteString] = HTTPResponse(
            status: 200, headers: [:], body: Data("#EXTM3U\n#EXTINF:6,\nseg.ts\n#EXT-X-TARGETDURATION:6".utf8))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = SourceStore(directory: dir)
        let engine = StreamEngine(store: store, http: mock,
                                  adapters: [M3UURLAdapter()],
                                  validator: HTTPProbeValidator(http: mock))

        let result = await engine.addUserSource(playlistURL, name: "Test")
        if case .failure(let e) = result { XCTFail("add failed: \(e)") }

        let channels = await store.allChannels()
        XCTAssertEqual(channels.count, 1)
        XCTAssertEqual(channels.first?.name, "Alpha")
        XCTAssertEqual(channels.first?.streams.first?.verified, true, "stream probed and verified")

        let sources = await store.sources
        XCTAssertEqual(sources.first?.availability, .available)
        XCTAssertGreaterThan(sources.first?.confidence ?? 0, 0)
    }
}
