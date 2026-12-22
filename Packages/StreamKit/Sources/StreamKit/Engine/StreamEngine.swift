import Foundation

/// Coordinates discovery → processing → storage → refresh. This is the top-level
/// entry point the iOS app talks to. It is deliberately conservative: it only
/// touches sources it is told about (user-added or opt-in registry entries), it
/// routes each through the best-scoring adapter, validates a bounded sample of
/// streams, and records provenance + health. It never bypasses protections and
/// never marks a stream verified without a successful probe.
public actor StreamEngine {
    public let store: SourceStore
    private let http: HTTPClient
    private let adapters: [SourceAdapter]
    private let validator: StreamValidating
    private let registry: DiscoveryRegistry

    public init(store: SourceStore,
                http: HTTPClient = URLSessionHTTPClient(),
                adapters: [SourceAdapter] = [M3UURLAdapter(), JSONAPIAdapter()],
                validator: StreamValidating? = nil,
                registry: DiscoveryRegistry = .default) {
        self.store = store
        self.http = http
        self.adapters = adapters
        self.validator = validator ?? HTTPProbeValidator(http: http)
        self.registry = registry
    }

    public var availableRegistry: [DiscoveryRegistry.Entry] { registry.entries }

    // MARK: Adding sources

    /// Add a user-provided URL: detect type, fetch, parse, dedupe, store.
    @discardableResult
    public func addUserSource(_ url: URL, name: String? = nil) async -> Result<Source, Error> {
        var source = Source(name: name ?? (url.host ?? url.absoluteString),
                            url: url, type: .userProvided, discoveryMethod: .userProvided)
        await store.upsert(source)
        do {
            try await process(&source)
            return .success(source)
        } catch {
            await store.recordError("\(error)", sourceID: source.id)
            return .failure(error)
        }
    }

    /// Enable an opt-in registry directory and process it.
    @discardableResult
    public func enableRegistryEntry(id: String) async -> Result<Source, Error> {
        guard let entry = registry.entries.first(where: { $0.id == id }) else {
            return .failure(AdapterError.unsupported)
        }
        var source = Source(name: entry.name, url: entry.url, type: entry.kind,
                           discoveryMethod: .seedRegistry)
        await store.upsert(source)
        do { try await process(&source); return .success(source) }
        catch { await store.recordError("\(error)", sourceID: source.id); return .failure(error) }
    }

    // MARK: Processing

    /// Pick an adapter, load channels, dedupe, validate a sample, persist.
    private func process(_ source: inout Source) async throws {
        let probe = try? await http.get(source.url, maxBytes: 64 * 1024)
        guard let adapter = bestAdapter(for: source.url, probe: probe) else {
            throw AdapterError.unsupported
        }
        let result = try await adapter.load(url: source.url, http: http)
        let deduped = Deduplicator().merge(result.channels)
        await store.setChannels(deduped, sourceID: source.id)

        // Validate a bounded sample so one add doesn't hammer a host.
        await validateSample(of: deduped, sourceID: source.id, limit: 10)

        source.type = result.type
        source.protocols = result.protocols
        await store.recordSuccess(sourceID: source.id, channelCount: deduped.count,
                                  protocols: result.protocols)
    }

    /// Probe up to `limit` streams and fold availability back into stored channels.
    private func validateSample(of channels: [DiscoveredChannel], sourceID: String, limit: Int) async {
        var updated = channels
        for i in channels.indices.prefix(limit) {
            guard let ref = channels[i].streams.first else { continue }
            let r = await validator.validate(ref)
            var s = ref
            s.verified = r.playable
            s.availability = r.availability
            s.lastVerified = Date()
            s.proto = r.proto
            updated[i].streams[0] = s
        }
        await store.setChannels(updated, sourceID: sourceID)
    }

    // MARK: Refresh

    /// Re-fetch and re-validate every enabled source. Returns per-source outcomes.
    @discardableResult
    public func refreshAll() async -> [String: Result<Int, Error>] {
        var out: [String: Result<Int, Error>] = [:]
        for var source in await store.sources where source.enabled {
            do {
                try await process(&source)
                out[source.id] = .success(source.channelCount)
            } catch {
                await store.recordError("\(error)", sourceID: source.id)
                out[source.id] = .failure(error)
            }
        }
        return out
    }

    private func bestAdapter(for url: URL, probe: HTTPResponse?) -> SourceAdapter? {
        adapters.map { ($0, $0.canHandle(url: url, probe: probe)) }
            .filter { $0.1 > 0.3 }
            .max { $0.1 < $1.1 }?.0
    }
}
