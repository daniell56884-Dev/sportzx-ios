import Foundation

/// A shipped, OPT-IN directory of authorized public sources the user can enable.
/// Nothing here is fetched until the user turns it on — the engine does not
/// silently aggregate anything. Operators are responsible for the legality of the
/// sources they enable; the registry only lists public, documented endpoints.
public struct DiscoveryRegistry: Sendable {
    public struct Entry: Sendable, Identifiable {
        public let id: String
        public let name: String
        public let url: URL
        public let kind: SourceType
        public let note: String
        public let enabledByDefault: Bool
    }

    public let entries: [Entry]
    public init(entries: [Entry]) { self.entries = entries }

    /// Default registry: public, free-to-access directories. All OFF by default.
    public static let `default` = DiscoveryRegistry(entries: [
        Entry(id: "iptv-org-index",
              name: "iptv-org (public free index)",
              url: URL(string: "https://iptv-org.github.io/iptv/index.m3u")!,
              kind: .m3uPlaylist,
              note: "Community index of publicly available free-to-air streams. Verify licensing for your region before enabling.",
              enabledByDefault: false),
    ])

    /// Turn enabled registry entries into Source records (provenance = seedRegistry).
    public func seededSources(enabledIDs: Set<String>) -> [Source] {
        entries.filter { enabledIDs.contains($0.id) }.map {
            Source(name: $0.name, url: $0.url, type: $0.kind,
                   discoveryMethod: .seedRegistry)
        }
    }
}
