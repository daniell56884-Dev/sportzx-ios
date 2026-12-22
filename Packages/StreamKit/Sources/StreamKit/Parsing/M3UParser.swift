import Foundation

/// Parses extended M3U / M3U8 channel playlists (the IPTV `#EXTINF` convention).
///
/// Handles:
///   #EXTM3U
///   #EXTINF:-1 tvg-id="..." tvg-name="..." tvg-logo="..." group-title="...",Display Name
///   #EXTGRP:Group
///   http(s)://host/stream.m3u8
///
/// It does NOT fetch anything — it turns playlist text into channels. Network
/// retrieval is an adapter's job; validation is the validator's job.
public struct M3UParser {
    public init() {}

    public func parse(_ text: String, sourceID: String, baseURL: URL? = nil) -> [DiscoveredChannel] {
        var channels: [DiscoveredChannel] = []
        var pending: PendingEntry? = nil
        var currentGroup: String? = nil

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXTM3U") {
                continue
            } else if line.hasPrefix("#EXTINF:") {
                pending = parseExtInf(String(line.dropFirst("#EXTINF:".count)))
            } else if line.hasPrefix("#EXTGRP:") {
                currentGroup = String(line.dropFirst("#EXTGRP:".count)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("#") {
                continue   // other directives (#EXTVLCOPT, #KODIPROP, comments) ignored
            } else {
                // a URL line closes the current entry
                guard let url = resolve(line, baseURL: baseURL) else { pending = nil; continue }
                let entry = pending ?? PendingEntry(name: fallbackName(url))
                let proto = StreamClassifier.protocol(for: url)
                let group = entry.group ?? currentGroup
                let channel = DiscoveredChannel(
                    id: DiscoveredChannel.makeID(name: entry.name, primaryStream: url),
                    name: entry.name,
                    category: group,
                    group: group,
                    logoURL: entry.logo.flatMap(URL.init(string:)),
                    language: entry.attributes["tvg-language"],
                    country: entry.attributes["tvg-country"],
                    streams: [StreamRef(url: url, proto: proto)],
                    sourceID: sourceID,
                    attributes: entry.attributes)
                channels.append(channel)
                pending = nil
            }
        }
        return channels
    }

    // MARK: - #EXTINF parsing

    private struct PendingEntry {
        var name: String
        var logo: String? = nil
        var group: String? = nil
        var attributes: [String: String] = [:]
    }

    private func parseExtInf(_ s: String) -> PendingEntry {
        // Format: <duration> <attr="v" attr="v" ...>,<Display Name>
        // The display name is everything after the FIRST comma that is not inside quotes.
        let (attrPart, name) = splitNameFromAttributes(s)
        let attrs = parseAttributes(attrPart)
        var entry = PendingEntry(name: name.isEmpty ? (attrs["tvg-name"] ?? "Unknown") : name)
        entry.logo = attrs["tvg-logo"]
        entry.group = attrs["group-title"]
        entry.attributes = attrs
        return entry
    }

    private func splitNameFromAttributes(_ s: String) -> (String, String) {
        var inQuotes = false
        var firstComma: String.Index? = nil
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "\"" { inQuotes.toggle() }
            else if c == "," && !inQuotes { firstComma = i; break }
            i = s.index(after: i)
        }
        guard let comma = firstComma else { return (s, "") }
        let attrs = String(s[..<comma])
        let name = String(s[s.index(after: comma)...]).trimmingCharacters(in: .whitespaces)
        return (attrs, name)
    }

    private func parseAttributes(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        // match key="value" pairs
        let pattern = #"([A-Za-z0-9\-_]+)=\"([^\"]*)\""#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return out }
        let ns = s as NSString
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: m.range(at: 1)).lowercased()
            let val = ns.substring(with: m.range(at: 2))
            out[key] = val
        }
        return out
    }

    private func resolve(_ line: String, baseURL: URL?) -> URL? {
        if let u = URL(string: line), u.scheme != nil { return u }
        if let base = baseURL, let u = URL(string: line, relativeTo: base) { return u.absoluteURL }
        return nil
    }

    private func fallbackName(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }
}

/// Infers a stream's protocol from its URL. Never a guarantee of playability —
/// that requires the validator.
public enum StreamClassifier {
    public static func `protocol`(for url: URL) -> StreamProtocol {
        let path = url.path.lowercased()
        if path.hasSuffix(".m3u8") || path.contains(".m3u8") { return .hls }
        if path.hasSuffix(".mpd") { return .dash }
        if path.hasSuffix(".mp4") || path.hasSuffix(".ts") || path.hasSuffix(".mkv") { return .progressive }
        return .unknown
    }
}
