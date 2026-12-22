import Foundation

/// Persists sources and their channels to disk (JSON) with provenance and health.
/// Deduplicates sources by stable id and channels by identity. This is the
/// "Source Management Backend": name, domain, type, discovery method, channels,
/// protocols, last verification, availability, confidence, error history.
public actor SourceStore {
    private let directory: URL
    private let dedup = Deduplicator()
    private(set) public var sources: [Source] = []
    private(set) public var channelsBySource: [String: [DiscoveredChannel]] = [:]

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
    }

    // MARK: Sources

    public func upsert(_ source: Source) {
        if let i = sources.firstIndex(where: { $0.id == source.id }) {
            sources[i] = source
        } else {
            sources.append(source)
        }
        persistSources()
    }

    public func remove(sourceID: String) {
        sources.removeAll { $0.id == sourceID }
        channelsBySource[sourceID] = nil
        persistSources()
        persistChannels(sourceID: sourceID, channels: nil)
    }

    public func setEnabled(_ enabled: Bool, sourceID: String) {
        guard let i = sources.firstIndex(where: { $0.id == sourceID }) else { return }
        sources[i].enabled = enabled
        persistSources()
    }

    public func recordError(_ message: String, sourceID: String) {
        guard let i = sources.firstIndex(where: { $0.id == sourceID }) else { return }
        sources[i].errorHistory.append(SourceError(message: message))
        sources[i].errorHistory = Array(sources[i].errorHistory.suffix(20))
        sources[i].availability = .unavailable
        sources[i].confidence = max(0, sources[i].confidence - 0.2)
        persistSources()
    }

    public func recordSuccess(sourceID: String, channelCount: Int, protocols: Set<StreamProtocol>) {
        guard let i = sources.firstIndex(where: { $0.id == sourceID }) else { return }
        sources[i].lastVerified = Date()
        sources[i].availability = .available
        sources[i].channelCount = channelCount
        sources[i].protocols.formUnion(protocols)
        sources[i].confidence = min(1, sources[i].confidence + 0.25)
        persistSources()
    }

    // MARK: Channels

    /// Stores channels for a source, de-duplicated within the source.
    public func setChannels(_ channels: [DiscoveredChannel], sourceID: String) {
        let merged = dedup.merge(channels)
        channelsBySource[sourceID] = merged
        persistChannels(sourceID: sourceID, channels: merged)
    }

    /// All channels across enabled sources, de-duplicated globally.
    public func allChannels() -> [DiscoveredChannel] {
        let enabled = Set(sources.filter(\.enabled).map(\.id))
        let flat = channelsBySource.filter { enabled.contains($0.key) }.values.flatMap { $0 }
        return dedup.merge(flat)
    }

    // MARK: Persistence

    private var sourcesFile: URL { directory.appendingPathComponent("sources.json") }
    private func channelsFile(_ id: String) -> URL {
        directory.appendingPathComponent(Self.channelsFileName(id))
    }

    /// FNV-1a. `hashValue` can't be used here: Swift reseeds it on every launch, so
    /// saved channels would never be found again.
    static func channelsFileName(_ id: String) -> String {
        let hash = id.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        return "channels-\(String(hash, radix: 16)).json"
    }

    private func persistSources() {
        if let data = try? JSONEncoder().encode(sources) { try? data.write(to: sourcesFile) }
    }
    private func persistChannels(sourceID: String, channels: [DiscoveredChannel]?) {
        let f = channelsFile(sourceID)
        if let channels, let data = try? JSONEncoder().encode(channels) { try? data.write(to: f) }
        else { try? FileManager.default.removeItem(at: f) }
    }

    private func load() {
        if let data = try? Data(contentsOf: sourcesFile),
           let s = try? JSONDecoder().decode([Source].self, from: data) {
            sources = s
            for src in s {
                if let data = try? Data(contentsOf: channelsFile(src.id)),
                   let ch = try? JSONDecoder().decode([DiscoveredChannel].self, from: data) {
                    channelsBySource[src.id] = ch
                }
            }
        }
    }
}
