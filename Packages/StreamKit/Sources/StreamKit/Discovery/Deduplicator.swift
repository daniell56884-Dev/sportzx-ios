import Foundation

/// Merges duplicate channels and drops duplicate stream references.
///
/// Two channels are the same when their normalized identity matches
/// (`DiscoveredChannel.makeID`). When merging, their stream refs are unioned by
/// normalized stream key, and richer metadata (logo/category) is kept.
public struct Deduplicator {
    public init() {}

    public func merge(_ channels: [DiscoveredChannel]) -> [DiscoveredChannel] {
        var order: [String] = []
        var byID: [String: DiscoveredChannel] = [:]

        for ch in channels {
            let key = ch.id
            if var existing = byID[key] {
                existing = mergeChannel(existing, ch)
                byID[key] = existing
            } else {
                byID[key] = dedupeStreams(ch)
                order.append(key)
            }
        }
        return order.compactMap { byID[$0] }
    }

    private func mergeChannel(_ a: DiscoveredChannel, _ b: DiscoveredChannel) -> DiscoveredChannel {
        var out = a
        out.logoURL = a.logoURL ?? b.logoURL
        out.category = a.category ?? b.category
        out.group = a.group ?? b.group
        out.language = a.language ?? b.language
        out.country = a.country ?? b.country
        out.attributes = a.attributes.merging(b.attributes) { x, _ in x }

        var seen = Set(a.streams.map { Normalizer.streamKey($0.url) })
        for s in b.streams where !seen.contains(Normalizer.streamKey(s.url)) {
            out.streams.append(s); seen.insert(Normalizer.streamKey(s.url))
        }
        return out
    }

    private func dedupeStreams(_ ch: DiscoveredChannel) -> DiscoveredChannel {
        var out = ch
        var seen = Set<String>()
        out.streams = ch.streams.filter { seen.insert(Normalizer.streamKey($0.url)).inserted }
        return out
    }
}
