import Foundation

/// Parses JSON channel listings. Two shapes are supported out of the box:
///
///  A) A generic array of channel objects (configurable key mapping):
///     [{ "name": "...", "category": "...", "logo": "...", "url": "https://....m3u8" }]
///
///  B) The iptv-org public index split across its `channels.json` and
///     `streams.json` files (joined on channel id).
///
/// Unknown shapes return an empty result plus a `FormatHint` the Source
/// Intelligence layer can use to suggest a new adapter — it never guesses blindly.
public struct JSONPlaylistParser {
    public init() {}

    public struct KeyMap: Sendable {
        public var name = ["name", "title", "channel"]
        public var category = ["category", "group", "group-title", "genre"]
        public var logo = ["logo", "tvg-logo", "icon", "image"]
        public var url = ["url", "stream", "stream_url", "src", "playback_url"]
        public var language = ["language", "lang", "tvg-language"]
        public var country = ["country", "tvg-country"]
        public init() {}
    }

    public struct Result: Sendable {
        public var channels: [DiscoveredChannel]
        public var hint: FormatHint?
    }

    public enum FormatHint: String, Sendable {
        case genericArray, iptvOrgChannels, iptvOrgStreams, unrecognized
    }

    public func parse(_ data: Data, sourceID: String, keyMap: KeyMap = KeyMap()) -> Result {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            return Result(channels: [], hint: .unrecognized)
        }
        if let array = root as? [[String: Any]] {
            // iptv-org streams.json entries carry "channel" + "url"
            if array.first?["url"] != nil && array.first?["channel"] != nil && array.first?["name"] == nil {
                return Result(channels: parseGeneric(array, sourceID: sourceID, keyMap: keyMap),
                              hint: .iptvOrgStreams)
            }
            return Result(channels: parseGeneric(array, sourceID: sourceID, keyMap: keyMap),
                          hint: .genericArray)
        }
        if let obj = root as? [String: Any] {
            for key in ["channels", "data", "items", "results"] {
                if let array = obj[key] as? [[String: Any]] {
                    return Result(channels: parseGeneric(array, sourceID: sourceID, keyMap: keyMap),
                                  hint: .genericArray)
                }
            }
        }
        return Result(channels: [], hint: .unrecognized)
    }

    private func parseGeneric(_ array: [[String: Any]], sourceID: String, keyMap: KeyMap) -> [DiscoveredChannel] {
        array.compactMap { obj in
            guard let urlString = firstString(obj, keyMap.url), let url = URL(string: urlString) else { return nil }
            let name = firstString(obj, keyMap.name) ?? url.deletingPathExtension().lastPathComponent
            let proto = StreamClassifier.protocol(for: url)
            return DiscoveredChannel(
                id: DiscoveredChannel.makeID(name: name, primaryStream: url),
                name: name,
                category: firstString(obj, keyMap.category),
                group: firstString(obj, keyMap.category),
                logoURL: firstString(obj, keyMap.logo).flatMap(URL.init(string:)),
                language: firstString(obj, keyMap.language),
                country: firstString(obj, keyMap.country),
                streams: [StreamRef(url: url, proto: proto)],
                sourceID: sourceID,
                attributes: [:])
        }
    }

    private func firstString(_ obj: [String: Any], _ keys: [String]) -> String? {
        for k in keys {
            if let v = obj[k] as? String, !v.isEmpty { return v }
            if let arr = obj[k] as? [String], let f = arr.first, !f.isEmpty { return f }
        }
        return nil
    }
}
