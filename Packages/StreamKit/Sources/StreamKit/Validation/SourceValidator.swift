import Foundation

public struct ValidationResult: Sendable {
    public var playable: Bool
    public var proto: StreamProtocol
    public var availability: AvailabilityStatus
    public var reason: String
    public init(playable: Bool, proto: StreamProtocol, availability: AvailabilityStatus, reason: String) {
        self.playable = playable; self.proto = proto; self.availability = availability; self.reason = reason
    }
}

public protocol StreamValidating: Sendable {
    func validate(_ ref: StreamRef) async -> ValidationResult
}

/// Verifies a stream reference WITHOUT downloading or redistributing media.
///
/// - HLS: fetches only a small slice of the manifest and checks it begins with
///   `#EXTM3U` and declares variants/segments. No media segments are downloaded.
/// - DASH: fetches a slice and checks for an `<MPD` root element.
/// - progressive/unknown: a HEAD request; a 2xx with a video content-type counts
///   as reachable (not proof of decodability).
///
/// A reachable URL is NEVER reported as "playable" on its own — the content must
/// look like a manifest/stream of the claimed type.
public struct HTTPProbeValidator: StreamValidating {
    private let http: HTTPClient
    private let manifestByteCap: Int

    public init(http: HTTPClient, manifestByteCap: Int = 64 * 1024) {
        self.http = http; self.manifestByteCap = manifestByteCap
    }

    public func validate(_ ref: StreamRef) async -> ValidationResult {
        let proto = ref.proto == .unknown ? StreamClassifier.protocol(for: ref.url) : ref.proto
        do {
            switch proto {
            case .hls:   return try await validateHLS(ref.url)
            case .dash:  return try await validateDASH(ref.url)
            default:     return try await validateProgressive(ref.url)
            }
        } catch HTTPError.blockedByRobots {
            return ValidationResult(playable: false, proto: proto, availability: .unknown,
                                    reason: "Skipped: disallowed by robots.txt")
        } catch {
            return ValidationResult(playable: false, proto: proto, availability: .unavailable,
                                    reason: "Probe failed: \(error)")
        }
    }

    private func validateHLS(_ url: URL) async throws -> ValidationResult {
        let resp = try await http.get(url, maxBytes: manifestByteCap)
        guard (200..<300).contains(resp.status) else {
            return .init(playable: false, proto: .hls,
                         availability: resp.status == 410 ? .expired : .unavailable,
                         reason: "HTTP \(resp.status)")
        }
        let text = String(decoding: resp.body, as: UTF8.self)
        let ok = text.contains("#EXTM3U") &&
                 (text.contains("#EXT-X-STREAM-INF") || text.contains("#EXTINF") || text.contains("#EXT-X-TARGETDURATION"))
        return .init(playable: ok, proto: .hls, availability: ok ? .available : .unavailable,
                     reason: ok ? "Valid HLS manifest" : "Response is not an HLS manifest")
    }

    private func validateDASH(_ url: URL) async throws -> ValidationResult {
        let resp = try await http.get(url, maxBytes: manifestByteCap)
        guard (200..<300).contains(resp.status) else {
            return .init(playable: false, proto: .dash,
                         availability: resp.status == 410 ? .expired : .unavailable,
                         reason: "HTTP \(resp.status)")
        }
        let text = String(decoding: resp.body, as: UTF8.self)
        let ok = text.contains("<MPD") && text.contains("urn:mpeg:dash")
        return .init(playable: ok, proto: .dash, availability: ok ? .available : .unavailable,
                     reason: ok ? "Valid DASH manifest (needs a DASH-capable player)" : "Response is not a DASH manifest")
    }

    private func validateProgressive(_ url: URL) async throws -> ValidationResult {
        let resp = try await http.head(url)
        let reachable = (200..<400).contains(resp.status)
        let ct = resp.header("Content-Type")?.lowercased() ?? ""
        let looksVideo = ct.hasPrefix("video/") || ct.contains("mp2t") || ct.contains("octet-stream")
        return .init(playable: reachable && looksVideo,
                     proto: .progressive,
                     availability: reachable ? .available : (resp.status == 410 ? .expired : .unavailable),
                     reason: "HTTP \(resp.status), content-type \(ct.isEmpty ? "unknown" : ct)")
    }
}
