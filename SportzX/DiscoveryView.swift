import SwiftUI
import StreamKit

/// On-device web discovery. Search and bounded public-page inspection run on
/// the iPhone; the Tavily credential is stored only in iOS Keychain.
struct DiscoveryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var tavilyKey = ""
    @State private var query = ""
    @State private var category = "Sports"
    @State private var inspectedPage: InspectedPage?

    private struct InspectedPage: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private static let categories = [
        "Sports", "News", "Movies", "Series", "Entertainment", "Kids",
        "Music", "Documentary", "Education", "Religious", "Weather"
    ]

    private var effectiveQuery: String {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "official streaming services for \(category.lowercased())" : value
    }

    var body: some View {
        Form {
            Section {
                Label("Runs entirely on this iPhone", systemImage: "iphone")
                    .font(.headline)
                Text("SportzX searches the public web, then checks a limited number of result pages locally. No PC, FastAPI server, Docker, or Playwright host is required.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Search categories") {
                Picker("Category", selection: $category) {
                    ForEach(Self.categories, id: \.self) { Text($0) }
                }
                TextField("Optional topic, e.g. Monday Night Raw", text: $query, axis: .vertical)
                    .lineLimit(1...3)
                Text("Leave the topic blank to search the selected category broadly, or enter a specific event, show, team, league, or channel. Results may include official services, broadcasters, and public provider pages.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Tavily Search") {
                SecureField("Tavily API key", text: $tavilyKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Text("Your key is saved in this device's Keychain and sent directly from the iPhone to Tavily over HTTPS. It is not sent to SportzX servers.")
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    Task { await model.runOnDeviceDiscovery(query: effectiveQuery, apiKey: tavilyKey) }
                } label: {
                    Label(model.webDiscoveryLoading ? "Searching and inspecting…" : "Find sources",
                          systemImage: "magnifyingglass")
                }
                .disabled(model.webDiscoveryLoading || tavilyKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if model.webDiscoveryLoading {
                    ProgressView("Searching the web on this device…")
                }
                if let error = model.webDiscoveryError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }

            if let report = model.webDiscoveryReport {
                Section("Web results · \(report.searchCandidates.count)") {
                    if report.searchCandidates.isEmpty {
                        Text("No results were returned. Try a broader query.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(report.searchCandidates.enumerated()), id: \.element.url) { index, candidate in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .top) {
                                Text(candidate.title.isEmpty ? (candidate.url.host ?? "Web result") : candidate.title)
                                    .font(.subheadline.weight(.semibold))
                                Spacer(minLength: 4)
                                Text("#\(index + 1)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            if !candidate.snippet.isEmpty {
                                Text(candidate.snippet)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Link(destination: candidate.url) {
                                Label(candidate.url.host ?? candidate.url.absoluteString,
                                      systemImage: "safari")
                                    .font(.caption)
                            }
                            Button {
                                inspectedPage = InspectedPage(url: candidate.url)
                            } label: {
                                Label("Inspect page in SportzX", systemImage: "viewfinder")
                                    .font(.caption)
                            }
                            if let finding = report.findings.first(where: { $0.pageURL == candidate.url }) {
                                HStack(spacing: 8) {
                                    if finding.containsVideoElement {
                                        Label("Video element", systemImage: "video")
                                    }
                                    if finding.containsIframe {
                                        Label("Embedded frame", systemImage: "rectangle.on.rectangle")
                                    }
                                    if !finding.playerHints.isEmpty {
                                        Text(finding.playerHints.joined(separator: ", "))
                                    }
                                }
                                .font(.caption2).foregroundStyle(.secondary)
                            } else {
                                Text("Page not inspected (site may block automated access or disallow crawling).")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        .buttonStyle(.borderless)   // otherwise a tap on the row triggers every button in it
                    }
                }

                Section("Inspection summary") {
                    LabeledContent("Public pages inspected", value: "\(report.findings.count)")
                    LabeledContent("Media URLs extracted", value: "None")
                    Text("SportzX identifies public pages and visible player indicators only. It does not extract stream URLs, defeat DRM, bypass subscriptions, or establish that a site is licensed. Open a result to review its provider and access terms.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .brandBackground()
        .navigationTitle("Discover")
        .task {
            if tavilyKey.isEmpty { tavilyKey = DiscoveryKeychain.read() }
            model.restoreOnDeviceDiscoveryReport()
        }
        .sheet(item: $inspectedPage) { WebPageInspectionView(url: $0.url) }
    }
}
