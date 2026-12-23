import Foundation
import StreamKit

/// Tavily search runs directly on the iPhone. The key is supplied at runtime
/// from the app's Keychain-backed settings and is never logged or persisted in source.
struct TavilyOnDeviceSearchProvider: WebSearchProvider {
    private let apiKey: String
    private let session: URLSession

    init(apiKey: String, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.session = session
    }

    func search(query: String, limit: Int) async throws -> [SearchCandidate] {
        guard let endpoint = URL(string: "https://api.tavily.com/search") else {
            throw SearchError.invalidResponse
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 20
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "api_key": apiKey,
            "query": query,
            "search_depth": "advanced",
            "topic": "general",
            "max_results": min(max(limit, 1), 20),
            "include_answer": false,
            "include_raw_content": false
        ])
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SearchError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw SearchError.http(http.statusCode) }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [[String: Any]] else {
            throw SearchError.invalidResponse
        }
        return results.compactMap { item in
            guard let raw = item["url"] as? String,
                  let url = URL(string: raw),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil else { return nil }
            return SearchCandidate(url: url,
                                   title: item["title"] as? String ?? "",
                                   snippet: item["content"] as? String ?? "")
        }
    }

    enum SearchError: LocalizedError {
        case invalidResponse
        case http(Int)
        var errorDescription: String? {
            switch self {
            case .invalidResponse: return "Tavily returned an invalid search response."
            case .http(let code): return "Tavily search failed (HTTP \(code)). Check the API key and account."
            }
        }
    }
}
