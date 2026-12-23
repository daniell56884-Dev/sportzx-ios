import Foundation

// MARK: - Core enums

/// Playback transport of a stream reference.
public enum StreamProtocol: String, Codable, Sendable, CaseIterable {
    case hls          // HTTP Live Streaming (.m3u8) — AVPlayer native
    case dash         // MPEG-DASH (.mpd) — needs a licensed third-party player
    case progressive  // direct mp4/ts etc.
    case unknown
}

/// How a source delivers its catalog.
public enum SourceType: String, Codable, Sendable, CaseIterable {
    case m3uPlaylist    // .m3u / .m3u8 playlist of channels
    case jsonApi        // JSON channel-listing API
    case iptvOrg        // iptv-org public index (JSON)
    case xmltvEPG       // XMLTV electronic programme guide
    case providerApi    // a documented licensed-provider API (adapter-specific)
    case userProvided   // a single URL a user pasted
    case unknown
}

/// How a source entered the system (provenance).
public enum DiscoveryMethod: String, Codable, Sendable {
    case seedRegistry   // shipped, opt-in directory
    case userProvided   // user pasted a URL
    case apiDirectory   // enumerated from a configured provider directory
    case manualImport   // imported file
}

/// Availability of a source or stream after verification.
public enum AvailabilityStatus: String, Codable, Sendable {
    case unknown        // never verified
    case available      // last probe succeeded
    case unavailable    // last probe failed (reachability / status)
    case expired        // token/time-limited reference no longer valid
}

// MARK: - Stream & channel

/// A single playable reference for a channel. `verified` is only ever set true by
/// the validator after a real probe — never assumed from the URL existing.
public struct StreamRef: Codable, Hashable, Sendable, Identifiable {
    public var id: String { url.absoluteString }
    public var url: URL
    public var proto: StreamProtocol
    public var verified: Bool
    public var lastVerified: Date?
    public var availability: AvailabilityStatus

    public init(url: URL, proto: StreamProtocol = .unknown, verified: Bool = false,
                lastVerified: Date? = nil, availability: AvailabilityStatus = .unknown) {
        self.url = url; self.proto = proto; self.verified = verified
        self.lastVerified = lastVerified; self.availability = availability
    }
}

/// A channel discovered from a source, with metadata and one or more stream refs.
public struct DiscoveredChannel: Codable, Hashable, Sendable, Identifiable {
    public var id: String                 // stable id (see `makeID`)
    public var name: String
    public var category: String?
    public var group: String?
    public var logoURL: URL?
    public var language: String?
    public var country: String?
    public var streams: [StreamRef]
    public var sourceID: String
    public var attributes: [String: String]

    public init(id: String, name: String, category: String? = nil, group: String? = nil,
                logoURL: URL? = nil, language: String? = nil, country: String? = nil,
                streams: [StreamRef] = [], sourceID: String, attributes: [String: String] = [:]) {
        self.id = id; self.name = name; self.category = category; self.group = group
        self.logoURL = logoURL; self.language = language; self.country = country
        self.streams = streams; self.sourceID = sourceID; self.attributes = attributes
    }

    /// Stable identity used for dedup: the normalized name, so the same channel from
    /// different hosts merges into one entry with several streams. Falls back to the
    /// stream when a name has no letters or digits.
    public static func makeID(name: String, primaryStream: URL?) -> String {
        let n = Normalizer.channelName(name)
        return n.isEmpty ? (primaryStream.map { Normalizer.streamKey($0) } ?? "") : n
    }
}

// MARK: - Source

public struct SourceError: Codable, Hashable, Sendable {
    public var date: Date
    public var message: String
    public init(date: Date = Date(), message: String) { self.date = date; self.message = message }
}

/// A persisted source of channels, with provenance and health.
public struct Source: Codable, Hashable, Sendable, Identifiable {
    public var id: String                  // stable id from normalized URL
    public var name: String
    public var domain: String
    public var url: URL
    public var type: SourceType
    public var discoveryMethod: DiscoveryMethod
    public var protocols: Set<StreamProtocol>
    public var channelCount: Int
    public var lastVerified: Date?
    public var availability: AvailabilityStatus
    public var confidence: Double          // 0...1, raised by successful verifications
    public var errorHistory: [SourceError]
    public var enabled: Bool

    public init(id: String? = nil, name: String, url: URL, type: SourceType,
                discoveryMethod: DiscoveryMethod, protocols: Set<StreamProtocol> = [],
                channelCount: Int = 0, lastVerified: Date? = nil,
                availability: AvailabilityStatus = .unknown, confidence: Double = 0,
                errorHistory: [SourceError] = [], enabled: Bool = true) {
        self.url = url
        self.id = id ?? Normalizer.sourceID(url)
        self.name = name
        self.domain = url.host ?? url.absoluteString
        self.type = type
        self.discoveryMethod = discoveryMethod
        self.protocols = protocols
        self.channelCount = channelCount
        self.lastVerified = lastVerified
        self.availability = availability
        self.confidence = confidence
        self.errorHistory = errorHistory
        self.enabled = enabled
    }
}

// MARK: - Normalization helpers (shared by dedup + identity)

public enum Normalizer {
    /// Lowercase, strip quality tags and punctuation, collapse whitespace.
    public static func channelName(_ raw: String) -> String {
        var s = raw.lowercased()
        // drop common quality/format suffixes so "ESPN HD" == "espn"
        for tag in [" fhd", " uhd", " hd", " sd", " 4k", " 1080p", " 720p", " 480p", " ᴴᴰ"] {
            if s.hasSuffix(tag) { s = String(s.dropLast(tag.count)) }
        }
        let allowed = s.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        s = String(allowed)
        return s.split(whereSeparator: { $0 == " " }).joined(separator: " ")
    }

    /// Splits combined labels such as "Outdoor;Sports", so a channel appears in each.
    public static func categories(_ raw: String?) -> [String] {
        var seen = Set<String>()
        return (raw ?? "").split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "Undefined" && seen.insert($0).inserted }
    }

    /// Host + path (query stripped) lowercased — ignores volatile tokens in the query.
    public static func streamKey(_ url: URL) -> String {
        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased()
        return "\(host)\(path)"
    }

    /// Stable id for a source from its URL (scheme+host+path, query dropped).
    public static func sourceID(_ url: URL) -> String {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        c?.query = nil; c?.fragment = nil
        return (c?.string ?? url.absoluteString).lowercased()
    }
}
