import Foundation

/// A source adapter knows how to recognise and fetch one kind of authorized
/// source and turn it into channels. New authorized sources are supported by
/// adding an adapter — the app is not rewritten. Adapters must respect the
/// guardrails in HTTPClient (robots, rate limits) and never bypass auth/DRM.
public protocol SourceAdapter: Sendable {
    /// Stable identifier, e.g. "m3u-url".
    var id: String { get }
    var displayName: String { get }

    /// Confidence 0...1 that this adapter can handle the URL/content. Discovery
    /// picks the highest-scoring adapter; ties fall back to explicit user choice.
    func canHandle(url: URL, probe: HTTPResponse?) -> Double

    /// Fetch and parse the source into channels + a detected source type.
    func load(url: URL, http: HTTPClient) async throws -> AdapterResult
}

public struct AdapterResult: Sendable {
    public var type: SourceType
    public var protocols: Set<StreamProtocol>
    public var channels: [DiscoveredChannel]
    public var formatHint: JSONPlaylistParser.FormatHint?
    public init(type: SourceType, protocols: Set<StreamProtocol>,
                channels: [DiscoveredChannel], formatHint: JSONPlaylistParser.FormatHint? = nil) {
        self.type = type; self.protocols = protocols
        self.channels = channels; self.formatHint = formatHint
    }
}

public enum AdapterError: Error, Sendable { case badStatus(Int), emptyCatalog, unsupported }

// MARK: - M3U / M3U8 playlist adapter

public struct M3UURLAdapter: SourceAdapter {
    public let id = "m3u-url"
    public let displayName = "M3U / M3U8 Playlist"
    public init() {}

    public func canHandle(url: URL, probe: HTTPResponse?) -> Double {
        let path = url.path.lowercased()
        if path.hasSuffix(".m3u") || path.hasSuffix(".m3u8") { return 0.9 }
        if let ct = probe?.header("Content-Type")?.lowercased(),
           ct.contains("mpegurl") || ct.contains("audio/x-mpegurl") { return 0.85 }
        if let body = probe.map({ String(decoding: $0.body, as: UTF8.self) }),
           body.hasPrefix("#EXTM3U") { return 0.8 }
        return 0.1
    }

    public func load(url: URL, http: HTTPClient) async throws -> AdapterResult {
        let resp = try await http.get(url, maxBytes: 8 * 1024 * 1024)   // cap: playlists are text
        guard (200..<300).contains(resp.status) else { throw AdapterError.badStatus(resp.status) }
        let text = String(decoding: resp.body, as: UTF8.self)
        let channels = M3UParser().parse(text, sourceID: Normalizer.sourceID(url), baseURL: url)
        guard !channels.isEmpty else { throw AdapterError.emptyCatalog }
        let protos = Set(channels.flatMap { $0.streams.map(\.proto) })
        return AdapterResult(type: .m3uPlaylist, protocols: protos, channels: channels)
    }
}

// MARK: - Generic JSON API adapter

public struct JSONAPIAdapter: SourceAdapter {
    public let id = "json-api"
    public let displayName = "JSON Channel API"
    private let keyMap: JSONPlaylistParser.KeyMap
    public init(keyMap: JSONPlaylistParser.KeyMap = .init()) { self.keyMap = keyMap }

    public func canHandle(url: URL, probe: HTTPResponse?) -> Double {
        if url.path.lowercased().hasSuffix(".json") { return 0.7 }
        if let ct = probe?.header("Content-Type")?.lowercased(), ct.contains("application/json") { return 0.6 }
        return 0.1
    }

    public func load(url: URL, http: HTTPClient) async throws -> AdapterResult {
        let resp = try await http.get(url, maxBytes: 16 * 1024 * 1024)
        guard (200..<300).contains(resp.status) else { throw AdapterError.badStatus(resp.status) }
        let result = JSONPlaylistParser().parse(resp.body, sourceID: Normalizer.sourceID(url), keyMap: keyMap)
        guard !result.channels.isEmpty else { throw AdapterError.emptyCatalog }
        let protos = Set(result.channels.flatMap { $0.streams.map(\.proto) })
        return AdapterResult(type: .jsonApi, protocols: protos, channels: result.channels,
                             formatHint: result.hint)
    }
}
