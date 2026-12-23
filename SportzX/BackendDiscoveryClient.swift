import Foundation

struct BackendJobCreated: Decodable {
    let id: String
    let status: String
}

struct BackendJobSnapshot: Decodable {
    let id: String
    let status: String
    let error: String?
}

struct BackendSiteSuggestion: Decodable, Identifiable {
    let host: String
    let url: String
    var id: String { host }
}

private struct BackendSuggestionRequest: Encodable {
    let category: String
}

struct BackendMediaReference: Decodable, Identifiable {
    let url: String
    let format: String
    var id: String { url }
}

struct BackendDiscoveryFinding: Decodable, Identifiable {
    let id: Int
    let pageUrl: String
    let statusCode: Int?
    let title: String
    let playerHints: [String]
    let mediaReferences: [BackendMediaReference]
    let iframeUrls: [String]
    let requestHosts: [String]
    let inspectedAt: String
    let error: String?
}

private struct BackendJobRequest: Encodable {
    let query: String
    let approvedHosts: [String]
    let limit: Int
}

/// Small API client for the separately hosted Playwright discovery service.
/// Search credentials remain on the backend; only its optional API key is sent
/// by the app to the configured backend endpoint.
struct BackendDiscoveryClient {
    private let baseURL: URL
    private let apiKey: String
    private let session: URLSession

    init(baseURL: String, apiKey: String, session: URLSession = .shared) throws {
        guard let url = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            throw ClientError.invalidBaseURL
        }
        self.baseURL = url
        self.apiKey = apiKey
        self.session = session
    }

    func suggestions(category: String) async throws -> [BackendSiteSuggestion] {
        var request = URLRequest(url: endpoint("suggestions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        addAuthentication(to: &request)
        request.httpBody = try JSONEncoder().encode(BackendSuggestionRequest(category: category))
        return try await send(request, as: [BackendSiteSuggestion].self)
    }

    func createJob(query: String, approvedHosts: Set<String>) async throws -> BackendJobCreated {
        var request = URLRequest(url: endpoint("jobs"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        addAuthentication(to: &request)
        let body = BackendJobRequest(query: query, approvedHosts: approvedHosts.sorted(), limit: 20)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        request.httpBody = try encoder.encode(body)
        return try await send(request, as: BackendJobCreated.self)
    }

    func job(id: String) async throws -> BackendJobSnapshot {
        var request = URLRequest(url: endpoint("jobs").appendingPathComponent(id))
        addAuthentication(to: &request)
        return try await send(request, as: BackendJobSnapshot.self)
    }

    func findings(jobID: String) async throws -> [BackendDiscoveryFinding] {
        var request = URLRequest(url: endpoint("jobs").appendingPathComponent(jobID)
            .appendingPathComponent("findings"))
        addAuthentication(to: &request)
        return try await send(request, as: [BackendDiscoveryFinding].self)
    }

    private func endpoint(_ path: String) -> URL {
        baseURL.appendingPathComponent(path)
    }

    private func addAuthentication(to request: inout URLRequest) {
        if !apiKey.isEmpty { request.setValue(apiKey, forHTTPHeaderField: "X-API-Key") }
    }

    private func send<T: Decodable>(_ request: URLRequest, as type: T.Type) async throws -> T {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClientError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? "Backend request failed."
            throw ClientError.server(http.statusCode, String(message.prefix(500)))
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: data)
    }

    enum ClientError: LocalizedError {
        case invalidBaseURL
        case invalidResponse
        case server(Int, String)

        var errorDescription: String? {
            switch self {
            case .invalidBaseURL: return "Enter a valid backend URL, including http:// or https://."
            case .invalidResponse: return "The backend returned an invalid HTTP response."
            case .server(let code, let message): return "Backend error (HTTP \(code)): \(message)"
            }
        }
    }
}
