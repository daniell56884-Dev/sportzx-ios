import SwiftUI
import StreamKit

/// Tavily-backed search and remote browser inspection workspace.
/// The Tavily credential stays on the backend; the app sends only its backend
/// authentication key and the exact hostnames approved by the operator.
struct DiscoveryView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("sportzx.discoveryBackendURL") private var backendURL = "http://127.0.0.1:8080"
    @AppStorage("sportzx.discoveryBackendAPIKey") private var backendAPIKey = ""
    @State private var query = "public sports streaming websites"
    @State private var approvedHostsText = ""
    @State private var category = "Sports"

    private static let categories = ["Sports", "News", "Movies", "Series", "Entertainment", "Kids",
                                     "Music", "Documentary", "Education", "Religious", "Weather"]

    private var approvedHosts: Set<String> {
        Set(approvedHostsText
            .split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty })
    }

    var body: some View {
        Form {
            Section("Suggest sites by category") {
                Picker("Category", selection: $category) {
                    ForEach(Self.categories, id: \.self) { Text($0) }
                }
                Button("Search the web for \(category) sites") {
                    Task { await model.suggestSites(baseURL: backendURL, apiKey: backendAPIKey, category: category) }
                }
                .disabled(model.backendDiscoveryLoading)
                ForEach(model.siteSuggestions) { site in
                    Toggle(isOn: approval(of: site.host)) {
                        Text(site.host).font(.footnote.monospaced())
                    }
                    .tint(Theme.brand)
                }
                Text("Suggestions are unreviewed search results. Turn on only sites you know are allowed to show these streams.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Tavily search") {
                TextField("Discovery query", text: $query, axis: .vertical)
                    .lineLimit(1...3)
                Text("Search runs on your backend using its TAVILY_API_KEY. Your Tavily credential is never placed in the iOS app.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Approved crawl hostnames") {
                TextEditor(text: $approvedHostsText)
                    .frame(minHeight: 80)
                    .font(.footnote.monospaced())
                Text("Enter exact hostnames, one per line. Example: example.org. Subdomains are not implicitly approved. Only matching search results are inspected.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Discovery backend") {
                TextField("Backend URL", text: $backendURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                SecureField("Backend API key (if configured)", text: $backendAPIKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Text("The backend runs Chromium and JavaScript inspection. Configure TAVILY_API_KEY and DISCOVERY_API_KEY in the backend environment. The backend API key is separate from your Tavily key.")
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    Task {
                        await model.runBackendDiscovery(
                            baseURL: backendURL,
                            apiKey: backendAPIKey,
                            query: query,
                            approvedHosts: approvedHosts
                        )
                    }
                } label: {
                    Label(model.backendDiscoveryLoading ? "Searching and inspecting…" : "Search with Tavily and inspect approved hosts",
                          systemImage: "magnifyingglass")
                }
                .disabled(model.backendDiscoveryLoading ||
                          query.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 ||
                          approvedHosts.isEmpty)
                if let status = model.backendDiscoveryStatus {
                    LabeledContent("Job status", value: status.capitalized)
                }
                if let error = model.backendDiscoveryError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }

            if !model.backendDiscoveryFindings.isEmpty {
                Section("Inspection findings · \(model.backendDiscoveryFindings.count)") {
                    ForEach(model.backendDiscoveryFindings) { finding in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(finding.title.isEmpty ? finding.pageUrl : finding.title)
                                .font(.subheadline.weight(.semibold))
                            Text(finding.pageUrl)
                                .font(.caption.monospaced()).textSelection(.enabled)
                            if let status = finding.statusCode {
                                Text("HTTP \(status)").font(.caption2).foregroundStyle(.secondary)
                            }
                            if !finding.playerHints.isEmpty {
                                Text("Player hints: " + finding.playerHints.joined(separator: ", "))
                                    .font(.caption)
                            }
                            ForEach(finding.mediaReferences) { media in
                                Label("\(media.format.uppercased()) · \(URL(string: media.url)?.host ?? "unknown host")",
                                      systemImage: "film")
                                    .font(.caption).textSelection(.enabled)
                            }
                            if !finding.iframeUrls.isEmpty {
                                Text("\(finding.iframeUrls.count) embedded frame(s)")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            if let error = finding.error {
                                Text(error).font(.caption).foregroundStyle(.orange)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .brandBackground()
        .navigationTitle("Discover")
    }

    /// Adds or removes a suggested host in the approved list below.
    private func approval(of host: String) -> Binding<Bool> {
        Binding(
            get: { approvedHosts.contains(host) },
            set: { approve in
                var hosts = approvedHosts
                if approve { hosts.insert(host) } else { hosts.remove(host) }
                approvedHostsText = hosts.sorted().joined(separator: "\n")
            })
    }
}
