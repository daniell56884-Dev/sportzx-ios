import XCTest
@testable import StreamKit

final class DeduplicatorTests: XCTestCase {
    private func ch(_ name: String, _ url: String, logo: String? = nil, category: String? = nil) -> DiscoveredChannel {
        let u = URL(string: url)!
        return DiscoveredChannel(
            id: DiscoveredChannel.makeID(name: name, primaryStream: u),
            name: name, category: category, logoURL: logo.flatMap(URL.init(string:)),
            streams: [StreamRef(url: u, proto: .hls)], sourceID: "s")
    }

    func testMergesSameChannelDifferentQualityTag() {
        let input = [
            ch("ESPN HD", "https://cdn.example.com/espn/master.m3u8", logo: "https://l/espn.png"),
            ch("ESPN", "https://cdn.example.com/espn/master.m3u8"),   // same normalized name + stream
        ]
        let out = Deduplicator().merge(input)
        XCTAssertEqual(out.count, 1, "ESPN HD and ESPN with same stream collapse to one")
        XCTAssertEqual(out[0].logoURL?.absoluteString, "https://l/espn.png", "richer metadata kept")
        XCTAssertEqual(out[0].streams.count, 1)
    }

    func testUnionsDistinctStreamsForSameChannel() {
        let input = [
            ch("Sky Sports", "https://a.example.com/sky.m3u8"),
            ch("Sky Sports", "https://b.example.com/sky.m3u8"),   // same name, different stream
        ]
        let out = Deduplicator().merge(input)
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].streams.count, 2, "both distinct streams retained under one channel")
    }

    func testKeepsDistinctChannels() {
        let input = [
            ch("ESPN", "https://cdn.example.com/espn.m3u8"),
            ch("BBC News", "https://cdn.example.com/bbc.m3u8"),
        ]
        XCTAssertEqual(Deduplicator().merge(input).count, 2)
    }

    func testDropsDuplicateStreamRefsWithinOneChannel() {
        var c = ch("ESPN", "https://cdn.example.com/espn.m3u8")
        c.streams.append(StreamRef(url: URL(string: "https://cdn.example.com/espn.m3u8?token=abc")!, proto: .hls))
        // query is ignored by streamKey, so this is a duplicate ref
        let out = Deduplicator().merge([c])
        XCTAssertEqual(out[0].streams.count, 1)
    }

    func testQueryTokensIgnoredForIdentity() {
        let a = ch("ESPN", "https://cdn.example.com/espn/master.m3u8?token=1")
        let b = ch("ESPN", "https://cdn.example.com/espn/master.m3u8?token=2")
        XCTAssertEqual(Deduplicator().merge([a, b]).count, 1)
    }
}

final class SourceStoreTests: XCTestCase {
    func testChannelsFileNameIsStableAcrossLaunches() {
        // Fixed FNV-1a vector: a per-process hash would fail this.
        XCTAssertEqual(SourceStore.channelsFileName("a"), "channels-af63dc4c8601ec8c.json")
    }

    func testChannelsSurviveReload() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = Source(name: "S", url: URL(string: "https://h.example.com/l.m3u")!,
                            type: .m3uPlaylist, discoveryMethod: .userProvided)
        let store = SourceStore(directory: dir)
        await store.upsert(source)
        await store.setChannels([DiscoveredChannel(id: "alpha", name: "Alpha", sourceID: source.id)],
                                sourceID: source.id)
        let reloaded = await SourceStore(directory: dir).allChannels()
        XCTAssertEqual(reloaded.map(\.name), ["Alpha"])
    }
}
