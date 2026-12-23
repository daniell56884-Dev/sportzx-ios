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
    @Published private(set) var siteSuggestions: [BackendSiteSuggestion] = []
    @Published private(set) var backendDiscoveryStatus: String?
    @Published private(set) var backendDiscoveryFindings: [BackendDiscoveryFinding] = []
    @Published private(set) var backendDiscoveryLoading = false
    @Published var backendDiscoveryError: String?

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

    // MARK: Remote browser discovery

    /// Asks the backend to search the web for sites in a category. The results are
    /// only names to review; nothing is inspected until the user approves a site.
    func suggestSites(baseURL: String, apiKey: String, category: String) async {
        backendDiscoveryLoading = true
        backendDiscoveryError = nil
        siteSuggestions = []
        do {
            let client = try BackendDiscoveryClient(baseURL: baseURL, apiKey: apiKey)
            siteSuggestions = try await client.suggestions(category: category)
            if siteSuggestions.isEmpty { backendDiscoveryError = "No sites found for \(category)." }
        } catch {
            backendDiscoveryError = error.localizedDescription
        }
        backendDiscoveryLoading = false
    }

    /// Submits an approved-host job to the separately hosted Playwright service
    /// and polls for persisted findings. The service, not the phone, runs Chromium.
    func runBackendDiscovery(baseURL: String, apiKey: String, query: String,
                             approvedHosts: Set<String>) async {
        guard !approvedHosts.isEmpty else {
            backendDiscoveryError = "Approve at least one exact hostname before starting browser inspection."
            return
        }
        backendDiscoveryLoading = true
        backendDiscoveryError = nil
        backendDiscoveryFindings = []
        backendDiscoveryStatus = "Connecting"
        do {
            let client = try BackendDiscoveryClient(baseURL: baseURL, apiKey: apiKey)
            let created = try await client.createJob(query: query, approvedHosts: approvedHosts)
            backendDiscoveryStatus = created.status
            var completed = false
            for _ in 0..<120 {
                let snapshot = try await client.job(id: created.id)
                backendDiscoveryStatus = snapshot.status
                if snapshot.status == "completed" {
                    backendDiscoveryFindings = try await client.findings(jobID: created.id)
                    completed = true
                    break
                }
                if snapshot.status == "failed" {
                    throw BackendDiscoveryClient.ClientError.server(500, snapshot.error ?? "Discovery job failed.")
                }
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
            if !completed {
                throw BackendDiscoveryClient.ClientError.server(408, "The job is still running. Check the backend job history.")
            }
        } catch {
            backendDiscoveryError = error.localizedDescription
        }
        backendDiscoveryLoading = false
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
