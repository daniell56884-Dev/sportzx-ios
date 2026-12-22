import XCTest
@testable import StreamKit

final class M3UParserTests: XCTestCase {
    private func fixture(_ name: String, _ ext: String) throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testParsesExtInfMetadata() throws {
        let channels = M3UParser().parse(try fixture("sample", "m3u"), sourceID: "s1")
        XCTAssertEqual(channels.count, 4, "all 4 #EXTINF entries parsed (dedup is a separate stage)")

        let espn = try XCTUnwrap(channels.first)
        XCTAssertEqual(espn.name, "ESPN HD")
        XCTAssertEqual(espn.category, "Sports")
        XCTAssertEqual(espn.logoURL?.absoluteString, "https://logos.example.com/espn.png")
        XCTAssertEqual(espn.streams.first?.proto, .hls)
        XCTAssertEqual(espn.attributes["tvg-id"], "espn.us")
    }

    func testIgnoresVlcOptAndComments() throws {
        let channels = M3UParser().parse(try fixture("sample", "m3u"), sourceID: "s1")
        // #EXTVLCOPT must not become a channel and must not break the following entry
        XCTAssertTrue(channels.contains { $0.name == "ESPN" })
    }

    func testClassifiesDash() throws {
        let channels = M3UParser().parse(try fixture("sample", "m3u"), sourceID: "s1")
        let cinema = try XCTUnwrap(channels.first { $0.name == "Cinema One" })
        XCTAssertEqual(cinema.streams.first?.proto, .dash)
    }

    func testNameWithCommaInAttributesIsRobust() {
        let text = """
        #EXTM3U
        #EXTINF:-1 tvg-name="A, B" group-title="News",Channel, With Comma
        https://h/x.m3u8
        """
        let channels = M3UParser().parse(text, sourceID: "s")
        XCTAssertEqual(channels.count, 1)
        XCTAssertEqual(channels[0].name, "Channel, With Comma")
        XCTAssertEqual(channels[0].category, "News")
    }
}

final class JSONPlaylistParserTests: XCTestCase {
    func testParsesGenericArrayWithKeyAliases() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample_channels", withExtension: "json", subdirectory: "Fixtures"))
        let data = try Data(contentsOf: url)
        let result = JSONPlaylistParser().parse(data, sourceID: "j1")
        // the third entry has no url and must be dropped
        XCTAssertEqual(result.channels.count, 2)
        XCTAssertEqual(result.hint, .genericArray)
        XCTAssertEqual(result.channels[0].name, "Sky Sports")
        XCTAssertEqual(result.channels[1].name, "Fox Sports")   // "title" alias
        XCTAssertEqual(result.channels[1].category, "Sports")   // "genre" alias
    }

    func testUnrecognizedShapeReturnsHint() {
        let data = Data(#"{"weird": true}"#.utf8)
        let result = JSONPlaylistParser().parse(data, sourceID: "j")
        XCTAssertTrue(result.channels.isEmpty)
        XCTAssertEqual(result.hint, .unrecognized)
    }
}
