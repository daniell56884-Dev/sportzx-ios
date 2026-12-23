import SwiftUI
import StreamKit

/// Search-backed discovery workspace. Search results are candidates; the user
/// explicitly approves exact hostnames before the crawler fetches their pages.
struct DiscoveryView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("sportzx.braveSearchAPIKey") private var apiKey = ""
    @AppStorage("sportzx.discoveryBackendURL") private var backendURL = "http://127.0.0.1:8080"
    @AppStorage("sportzx.discoveryBackendAPIKey") private var backendAPIKey = ""
    @State private var query = "public sports streaming websites"
    @State private var approvedHostsText = ""

    private var approvedHosts: Set<String> {
        Set(approvedHostsText
            .split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Brave Search API key", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("The key is stored in this app's local preferences and sent only to Brave Search.")
                        .font(.caption).foregroundStyle(.secondary)
                    TextField("Discovery query", text: $query, axis: .vertical)
                        .lineLimit(1...3)
                    Text("Search discovers candidate pages. No candidate page is fetched until its exact hostname is added to the approval list below.")
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text("Discovery search")
                }

                Section("Approved crawl hostnames") {
                    TextEditor(text: $approvedHostsText)
                        .frame(minHeight: 70)
                        .font(.footnote.monospaced())
                    Text("Enter exact hostnames, one per line. Example: example.org. Subdomains are not implicitly approved.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button {
                        Task {
                            await model.runWebDiscovery(query: query, apiKey: apiKey, approvedHosts: approvedHosts)
                        }
                    } label: {
                        Label(model.discoveryLoading ? "Discovering…" : "Search and crawl approved hosts",
                              systemImage: "magnifyingglass")
                    }
                    .disabled(model.discoveryLoading || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || apiKey.isEmpty)
                }

                Section("Remote browser inspection") {
                    TextField("Backend URL", text: $backendURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("Backend API key (if configured)", text: $backendAPIKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("Runs Chromium and JavaScript inspection on your backend. Configure BRAVE_SEARCH_API_KEY on the backend; the Brave credential is not stored on this device.")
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
                        Label(model.backendDiscoveryLoading ? "Inspecting in backend…" : "Run remote browser inspection",
                              systemImage: "desktopcomputer")
                    }
                    .disabled(model.backendDiscoveryLoading ||
                              query.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 ||
                              approvedHosts.isEmpty)
                    if let status = model.backendDiscoveryStatus {
                        LabeledContent("Backend job status", value: status.capitalized)
                    }
                    if let error = model.backendDiscoveryError {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                    if !model.backendDiscoveryFindings.isEmpty {
                        Text("Browser findings · \(model.backendDiscoveryFindings.count)")
                            .font(.subheadline.weight(.semibold))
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

                if model.discoveryLoading {
                    Section { ProgressView("Inspecting approved pages…") }
                }

                if let error = model.discoveryError {
                    Section("Discovery error") {
                        Text(error).foregroundStyle(.red)
                    }
                }

                if let report = model.discoveryReport {
                    Section("Search candidates · \(report.searchCandidates.count)") {
                        if report.searchCandidates.isEmpty {
                            Text("No candidates returned for this query.").foregroundStyle(.secondary)
                        }
                        ForEach(report.searchCandidates, id: \.self) { candidate in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(candidate.title.isEmpty ? (candidate.url.host ?? candidate.url.absoluteString) : candidate.title)
                                    .font(.subheadline.weight(.semibold))
                                Text(candidate.url.host ?? candidate.url.absoluteString)
                                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                                if !candidate.snippet.isEmpty {
                                    Text(candidate.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                                }
                                if let host = candidate.url.host {
                                    if approvedHosts.contains(host.lowercased()) {
                                        Label("Hostname approved", systemImage: "checkmark.circle.fill")
                                            .font(.caption).foregroundStyle(.green)
                                    } else {
                                        Button("Approve \(host) for crawling") {
                                            var entries = approvedHosts
                                            entries.insert(host.lowercased())
                                            approvedHostsText = entries.sorted().joined(separator: "\n")
                                        }
                                        .font(.caption).buttonStyle(.bordered)
                                    }
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }

                    Section("Crawl findings · \(report.findings.count)") {
                        if report.findings.isEmpty {
                            Text("No pages were crawled. Approve one or more exact hostnames above, then run the search again.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(report.findings, id: \.pageURL) { finding in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(finding.pageURL.absoluteString)
                                    .font(.caption.monospaced()).textSelection(.enabled)
                                HStack {
                                    Label(finding.containsVideoElement ? "Video element" : "No video element",
                                          systemImage: "play.rectangle")
                                    Label(finding.containsIframe ? "Iframe" : "No iframe",
                                          systemImage: "rectangle.on.rectangle")
                                }
                                .font(.caption2).foregroundStyle(.secondary)
                                if !finding.playerHints.isEmpty {
                                    Text("Player hints: " + finding.playerHints.joined(separator: ", "))
                                        .font(.caption)
                                }
                                ForEach(finding.mediaReferences, id: \.self) { media in
                                    Label("\(media.format.rawValue.uppercased()) · \(media.url.host ?? "unknown host")",
                                          systemImage: "film")
                                        .font(.caption).textSelection(.enabled)
                                }
                                Text("Inspected \(finding.inspectedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2).foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 3)
                        }
                    }

                    Section("Scope summary") {
                        LabeledContent("Candidates outside approved scope", value: "\(report.outOfScopeCandidates.count)")
                        LabeledContent("Pages inspected", value: "\(report.findings.count)")
                        Text("Media references are observations only. External delivery hosts are not fetched, and signed query parameters are removed from saved evidence.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .brandBackground()
            .navigationTitle("Discovery")
        }
    }
}
