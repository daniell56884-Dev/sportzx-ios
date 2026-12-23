import Foundation
import StreamKit

/// The app's view-model. Bridges the StreamKit engine (actors) to SwiftUI on the
/// main actor, and owns favorites / recently-watched (persisted locally).
///
/// Channels come from configured sources. The discovery workspace separately
/// searches and inspects explicitly approved public domains.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var channels: [DiscoveredChannel] = [] {
        didSet { channelsByCategory = Self.groupByCategory(channels) }
    }
    private var channelsByCategory: [String: [DiscoveredChannel]] = [:]
    @Published private(set) var sources: [Source] = []
    @Published private(set) var loading = false
    @Published var lastError: String?
    @Published private(set) var favorites: Set<String>
    @Published private(set) var recent: [String]          // channel ids, most-recent first
    @Published private(set) var webDiscoveryReport: CrawlReport?
    @Published private(set) var webDiscoveryLoading = false
    @Published var webDiscoveryError: String?

    let registry = DiscoveryRegistry.default
    private let engine: StreamEngine
    private let store: SourceStore

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("StreamKit", isDirectory: true)
        let store = SourceStore(directory: dir)
        self.store = store
        self.engine = StreamEngine(store: store)
        self.favorites = Set(UserDefaults.standard.stringArray(forKey: "sportzx.favorites") ?? [])
        self.recent = UserDefaults.standard.stringArray(forKey: "sportzx.recent") ?? []
        if let data = UserDefaults.standard.data(forKey: "sportzx.onDeviceDiscoveryReport") {
            self.webDiscoveryReport = try? JSONDecoder().decode(CrawlReport.self, from: data)
        }
    }

    // MARK: Loading

    func load() async {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "demoChannels") { channels = Self.demoChannels; return }
        #endif
        await reload()
    }

    #if DEBUG
    /// Placeholder channels for simulator screenshots. Never compiled into Release.
    static let demoChannels: [DiscoveredChannel] = (1...24).map { n in
        let url = URL(string: "https://example.com/demo\(n).m3u8")!
        return DiscoveredChannel(id: "demo-\(n)", name: "Demo Channel \(n)",
                                 category: ["Sports", "News", "Movies"][n % 3],
                                 streams: [StreamRef(url: url, proto: .hls)], sourceID: "demo")
    }
    #endif

    private func reload() async {
        channels = await store.allChannels()
        sources = await store.sources
    }

    func refresh() async {
        loading = true; lastError = nil
        _ = await engine.refreshAll()
        await reload()
        loading = false
    }

    // MARK: On-device web discovery

    /// Searches the public web with Tavily, then inspects a bounded number of
    /// result pages on this iPhone. No remote crawler or PC-hosted service is used.
    /// Search results are leads, not proof that a provider is licensed.
    func runOnDeviceDiscovery(query: String, apiKey: String) async {
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanQuery.count >= 2 else {
            webDiscoveryError = "Enter a search topic."
            return
        }
        guard !cleanKey.isEmpty else {
            webDiscoveryError = "Enter your Tavily API key. It will be stored in this iPhone's Keychain."
            return
        }
        webDiscoveryLoading = true
        webDiscoveryError = nil
        webDiscoveryReport = nil
        DiscoveryKeychain.save(cleanKey)
        do {
            let provider = TavilyOnDeviceSearchProvider(apiKey: cleanKey)
            let candidates = try await provider.search(query: cleanQuery, limit: 20)
            let hosts = Set(candidates.compactMap { $0.url.host?.lowercased() })
            let crawler = WebCrawler(http: URLSessionHTTPClient(
                userAgent: "SportzX/1.0 (on-device public-page discovery)",
                minIntervalPerHost: 0.5,
                respectRobots: true
            ))
            let policy = CrawlPolicy(
                allowedHosts: hosts,
                maxPages: 30,
                maxDepth: 1,
                maxPageBytes: 500_000,
                detectMediaReferences: false
            )
            let findings = await crawler.crawl(seeds: candidates.map(\.url), policy: policy)
            let report = CrawlReport(searchCandidates: candidates, findings: findings)
            webDiscoveryReport = report
            if let data = try? JSONEncoder().encode(report) {
                UserDefaults.standard.set(data, forKey: "sportzx.onDeviceDiscoveryReport")
            }
        } catch {
            webDiscoveryError = error.localizedDescription
        }
        webDiscoveryLoading = false
    }

    func restoreOnDeviceDiscoveryReport() {
        guard let data = UserDefaults.standard.data(forKey: "sportzx.onDeviceDiscoveryReport"),
              let report = try? JSONDecoder().decode(CrawlReport.self, from: data) else { return }
        webDiscoveryReport = report
    }

    // MARK: Sources

    func addSource(_ urlString: String) async {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.hasPrefix("http") == true else {
            lastError = "Enter a valid http(s) URL."; return
        }
        loading = true; lastError = nil
        let result = await engine.addUserSource(url)
        if case .failure(let e) = result { lastError = "Could not add source: \(e)" }
        await reload()
        loading = false
    }

    func enableRegistry(_ id: String) async {
        loading = true; lastError = nil
        let result = await engine.enableRegistryEntry(id: id)
        if case .failure(let e) = result { lastError = "Could not enable: \(e)" }
        await reload()
        loading = false
    }

    func removeSource(_ id: String) async {
        await store.remove(sourceID: id)
        await reload()
    }

    func setSourceEnabled(_ enabled: Bool, _ id: String) async {
        await store.setEnabled(enabled, sourceID: id)
        await reload()
    }

    // MARK: Derived

    var categories: [String] { channelsByCategory.keys.sorted() }
    func channels(in category: String) -> [DiscoveredChannel] { channelsByCategory[category] ?? [] }

    private static func groupByCategory(_ channels: [DiscoveredChannel]) -> [String: [DiscoveredChannel]] {
        var groups: [String: [DiscoveredChannel]] = [:]
        for channel in channels {
            for name in Normalizer.categories(channel.category) { groups[name, default: []].append(channel) }
        }
        return groups
    }
    var favoriteChannels: [DiscoveredChannel] { channels.filter { favorites.contains($0.id) } }
    var recentChannels: [DiscoveredChannel] { recent.compactMap { id in channels.first { $0.id == id } } }
    var isEmpty: Bool { channels.isEmpty }

    func search(_ query: String) -> [DiscoveredChannel] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return channels }
        return channels.filter {
            $0.name.lowercased().contains(q) || ($0.category?.lowercased().contains(q) ?? false)
        }
    }

    // MARK: Favorites & history

    func isFavorite(_ channel: DiscoveredChannel) -> Bool { favorites.contains(channel.id) }

    func toggleFavorite(_ channel: DiscoveredChannel) {
        if favorites.contains(channel.id) { favorites.remove(channel.id) }
        else { favorites.insert(channel.id) }
        UserDefaults.standard.set(Array(favorites), forKey: "sportzx.favorites")
    }

    func markWatched(_ channel: DiscoveredChannel) {
        recent.removeAll { $0 == channel.id }
        recent.insert(channel.id, at: 0)
        recent = Array(recent.prefix(20))
        UserDefaults.standard.set(recent, forKey: "sportzx.recent")
    }
}

// MARK: - Display helpers for StreamKit types

extension DiscoveredChannel {
    var primaryStreamURL: URL? { streams.first?.url }

    var availability: AvailabilityStatus { streams.first?.availability ?? .unknown }

    var availabilityLabel: String {
        switch availability {
        case .available: return "Available"
        case .unavailable: return "Offline"
        case .expired: return "Expired"
        case .unknown: return "Not checked"
        }
    }

    var protoLabel: String { (streams.first?.proto ?? .unknown).rawValue.uppercased() }
}
